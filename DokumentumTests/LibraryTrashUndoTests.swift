import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// The undo notice after a move to the trash and "N days left" (pklnx/dokumentum-legacy#16, part 2; plan §3 and §4; Q3, Q4; N5), on the sample
/// store in memory. The notice's timer and the announcement's wait for the pop are `ManualDebounce`s: a test ends them
/// with a signal, never with time.
@MainActor
struct LibraryTrashUndoTests {
    private typealias Fixtures = FixtureCatalog

    /// What the notice announced, in order.
    private final class Announcements {
        var texts: [String] = []
    }

    /// What `LibraryTrash` logged at error level.
    private final class Errors {
        var failures: [LibraryTrash.Failure] = []
    }

    private struct Library {
        let model: LibraryModel
        let trash: LibraryTrash
        let container: ModelContainer
        let timer: ManualDebounce
        let pop: ManualDebounce
        let announcements: Announcements
        let errors: Errors
    }

    /// A test's "today", which the model reads through its closure.
    private final class Clock {
        var day: DeadlineDay
        init(_ day: DeadlineDay) { self.day = day }
    }

    private static let utc = TimeZone(identifier: "UTC")!

    /// The sample library with a notice time of 8 s (or none) that sleeps on `timer`, and an announcement that waits for
    /// the pop on `pop`. Both sleep with `sleepOnCallersActor`, so the timer's task and the announcement's start
    /// their sleep on the main actor and return from it without a thread of the cooperative pool, and `ended()`
    /// cannot run out while they wait for one (pklnx/dokumentum-legacy#288).
    private func makeLibrary(
        duration: Duration? = TrashUndoNoticeTiming.standardDuration, clock: Clock? = nil
    ) throws -> Library {
        let container = try makeInMemoryContainer()
        try FixtureSeeder.write(into: container.mainContext, instanceIDs: .fixed)
        let model =
            if let clock {
                LibraryModel(
                    source: StoreLibrarySource(container: container), today: { clock.day }, timeZone: { Self.utc })
            } else {
                LibraryModel(source: StoreLibrarySource(container: container))
            }
        let timer = ManualDebounce()
        let pop = ManualDebounce()
        let announcements = Announcements()
        let timing = TrashUndoNoticeTiming(
            duration: duration, sleep: { @MainActor _ in try await timer.sleepOnCallersActor() },
            afterPop: { @MainActor in try await pop.sleepOnCallersActor() },
            announce: { announcements.texts.append($0) })
        let errors = Errors()
        let trash = LibraryTrash(
            model: model, timing: timing, logError: { failure, _ in errors.failures.append(failure) })
        return Library(
            model: model, trash: trash, container: container, timer: timer, pop: pop, announcements: announcements,
            errors: errors)
    }

    private func ids(_ documents: [LibraryDocument]) -> [UUID] { documents.map(\.instanceID) }

    /// Waits until `task` ended, with a deadline: a task that never ends (a timer nobody cancelled) fails the test
    /// instead of hanging the suite, and is cancelled then. The wait needs no thread of the cooperative pool
    /// (`TestSupport.waitForEnd(of:)`).
    private func ended(
        _ task: Task<Void, Never>, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await TestSupport.waitForEnd(of: task, "the task did not end", sourceLocation: sourceLocation)
    }

    // MARK: Move and Undo

    @Test func aMoveShowsTheNoticeAndUndoRestoresTheDocument() throws {
        let library = try makeLibrary()
        let electricity = Fixtures.documentID(1)
        #expect(library.trash.undoNotice == nil)

        library.trash.moveToTrash(electricity)

        let notice = try #require(library.trash.undoNotice)
        #expect(notice.instanceID == electricity)
        #expect(notice.title == "Electricity bill October")
        #expect(notice.message.contains("Electricity bill October"))
        #expect(!ids(library.model.documents).contains(electricity))

        library.trash.undo()

        #expect(library.trash.undoNotice == nil)
        #expect(ids(library.model.documents).contains(electricity), "not back in the Inbox")
        #expect(library.model.selection == .inbox, "the selection changed")
        #expect(library.model.counts.count(for: .trash) == 0)
    }

    /// Q4: one notice, for the latest move; Undo restores only that document.
    @Test func aSecondMoveReplacesTheNoticeAndUndoRestoresOnlyTheSecond() throws {
        let library = try makeLibrary()
        let first = Fixtures.documentID(1)
        let second = Fixtures.documentID(2)
        library.trash.moveToTrash(first)
        let firstNotice = try #require(library.trash.undoNotice)

        library.trash.moveToTrash(second)

        let notice = try #require(library.trash.undoNotice)
        #expect(notice.instanceID == second)
        #expect(notice.id != firstNotice.id)
        library.trash.undo()
        #expect(ids(library.model.documents).contains(second))
        #expect(!ids(library.model.documents).contains(first), "the first move was undone too")
        #expect(library.model.counts.count(for: .trash) == 1)
    }

    /// A move that moved nothing (the document is gone) shows no notice.
    @Test func aMoveOfAGoneDocumentShowsNoNotice() throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(UUID())
        #expect(library.trash.undoNotice == nil)
        #expect(library.timer.started == 0)
    }

    // MARK: The timer

    @Test func theTimerEndsTheNotice() async throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        await library.timer.waitForStarts(1)
        let timer = try #require(library.trash.undoNoticeTimer)
        #expect(library.trash.undoNotice != nil)

        library.timer.fire()
        await ended(timer)

        #expect(library.trash.undoNotice == nil)
        #expect(library.model.counts.count(for: .trash) == 1, "the timer undid the move")
    }

    /// The notice's timer starts its sleep on the main actor, not on the cooperative pool (pklnx/dokumentum-legacy#288).
    @Test func theTimerStartsItsSleepOnTheMainActor() async throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        await library.timer.waitForStarts(1)
        let timer = try #require(library.trash.undoNoticeTimer)

        #expect(library.timer.lastSleepRegisteredOnMainThread == true, "the timer's sleep left the main actor")

        library.timer.fire()
        await ended(timer)
        #expect(library.trash.undoNotice == nil)
    }

    /// With every thread of the cooperative pool blocked, the timer still ends the notice and `ended()` sees it: on
    /// the loaded CI runner the timer's task waited for a pool thread while the net of `ended()` ran out (pklnx/dokumentum-legacy#288).
    @Test(.enabled(if: TestSupport.detectsCooperativePool))
    func theTimerEndsTheNoticeWhileThePoolIsFull() async throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        await library.timer.waitForStarts(1)
        let timer = try #require(library.trash.undoNoticeTimer)

        let pool = TestSupport.FullPool(priority: Task.currentPriority)
        defer { pool.release() }
        var seen = false
        let waiting = Task {
            await ended(timer)
            seen = true
        }
        library.timer.fire()
        let endedInTime = await TestSupport.waitOffPool { seen }
        let wasFull = pool.isFull
        pool.release()

        #expect(endedInTime, "the timer's task or the wait for its end needed a thread of the full pool")
        #expect(library.trash.undoNotice == nil)
        if !wasFull { Issue.record("the pool was not full, so this run proved nothing", severity: .warning) }
        await waiting.value
    }

    /// A new move starts a new timer; the first one's end leaves the second notice alone.
    @Test func theFirstMovesTimerDoesNotEndTheSecondNotice() async throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        await library.timer.waitForStarts(1)
        let firstTimer = try #require(library.trash.undoNoticeTimer)
        library.trash.moveToTrash(Fixtures.documentID(2))
        await ended(firstTimer)
        await library.timer.waitForStarts(2)

        #expect(library.trash.undoNotice?.instanceID == Fixtures.documentID(2))
        let secondTimer = try #require(library.trash.undoNoticeTimer)
        library.timer.fire()
        await ended(secondTimer)
        #expect(library.trash.undoNotice == nil)
    }

    /// N5: while the notice has the focus or the pointer is over it, no timer runs; when both end, the full time starts
    /// again.
    @Test func theTimerPausesOnFocusOrHoverAndResumesAfter() async throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        await library.timer.waitForStarts(1)
        let running = try #require(library.trash.undoNoticeTimer)

        library.trash.setUndoNoticeHold(.focus, true)
        await ended(running)
        #expect(library.trash.undoNoticeTimer == nil, "a timer runs while the notice has the focus")
        #expect(!library.timer.isWaiting)
        library.trash.setUndoNoticeHold(.hover, true)
        library.trash.setUndoNoticeHold(.focus, false)
        #expect(library.trash.undoNoticeTimer == nil, "a timer runs while the pointer is over the notice")
        #expect(library.trash.undoNotice != nil)
        #expect(library.timer.started == 1)

        library.trash.setUndoNoticeHold(.hover, false)

        await library.timer.waitForStarts(2)
        let resumed = try #require(library.trash.undoNoticeTimer)
        library.timer.fire()
        await ended(resumed)
        #expect(library.trash.undoNotice == nil)
    }

    /// Q3: with VoiceOver or Switch Control on, the notice stays until closed.
    @Test func withVoiceOverOrSwitchControlNoTimerRuns() throws {
        let library = try makeLibrary()
        library.trash.setUndoNoticeHold(.assistiveTechnology, true)

        library.trash.moveToTrash(Fixtures.documentID(1))
        library.trash.setUndoNoticeHold(.hover, true)
        library.trash.setUndoNoticeHold(.hover, false)

        #expect(library.trash.undoNoticeTimer == nil)
        #expect(library.timer.started == 0)
        #expect(library.trash.undoNotice != nil)
        library.trash.closeUndoNotice()
        #expect(library.trash.undoNotice == nil)
    }

    /// A `-UITest*` launch without `-UITestUndoNoticeSeconds`: no time, the notice stays until closed.
    @Test func withoutATimeTheNoticeStays() throws {
        let library = try makeLibrary(duration: nil)
        library.trash.moveToTrash(Fixtures.documentID(1))
        #expect(library.trash.undoNoticeTimer == nil)
        #expect(library.timer.started == 0)
        #expect(library.trash.undoNotice != nil)
    }

    @Test func theLaunchTimeIsEightSecondsAndUITestLaunchesKeepTheNotice() {
        #expect(TrashUndoNoticeTiming.standardDuration == .seconds(8))
        #expect(TrashUndoNoticeTiming.launchDuration(arguments: ["app"], isRunningTests: false) == .seconds(8))
        #expect(TrashUndoNoticeTiming.launchDuration(arguments: ["app"], isRunningTests: true) == nil)
        #expect(
            TrashUndoNoticeTiming.launchDuration(arguments: ["app", "-UITestSeed", "YES"], isRunningTests: false) == nil
        )
        #expect(
            TrashUndoNoticeTiming.launchDuration(
                arguments: ["app", "-UITestLocalStore", "a"], isRunningTests: false) == nil)
        #expect(
            TrashUndoNoticeTiming.launchDuration(
                arguments: ["app", "-UITestSeed", "YES", "-UITestUndoNoticeSeconds", "3"], isRunningTests: false)
                == .seconds(3))
        #expect(
            TrashUndoNoticeTiming.launchDuration(
                arguments: ["app", "-UITestUndoNoticeSeconds", "0"], isRunningTests: false) == nil)
        #expect(
            TrashUndoNoticeTiming.launchDuration(
                arguments: ["app", "-UITestUndoNoticeSeconds", "x"], isRunningTests: false) == nil)
    }

    // MARK: How the notice ends

    @Test func theCloseButtonAndEscEndTheNotice() throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        library.trash.setUndoNoticeHold(.focus, true)

        library.trash.closeUndoNotice()

        #expect(library.trash.undoNotice == nil)
        #expect(library.trash.undoNoticeTimer == nil)
        #expect(!library.trash.undoNoticeHolds.contains(.focus), "the closed bar's focus still holds the next notice")
        #expect(library.model.counts.count(for: .trash) == 1, "closing undid the move")
        library.trash.undo()
        #expect(library.model.counts.count(for: .trash) == 1, "Undo after closing restored")
    }

    /// The notice ends in `LibraryTrash`, not only in the list view: on the way back to its list it stays gone, and its
    /// timer stopped (review of pklnx/dokumentum-legacy#241, finding 1).
    @Test func anotherSelectionEndsTheNotice() async throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        await library.timer.waitForStarts(1)
        let timer = try #require(library.trash.undoNoticeTimer)

        library.model.selection = .all

        #expect(library.trash.undoNotice == nil)
        await ended(timer)
        library.model.selection = .inbox
        #expect(library.trash.undoNotice == nil, "the notice came back with its list")
        #expect(library.trash.undoNoticeTimer == nil, "the ended notice's timer still runs")
        #expect(!library.timer.isWaiting)
        library.trash.undo()
        #expect(library.model.counts.count(for: .trash) == 1, "Undo restored after the selection changed")
    }

    /// A move that replaces the notice keeps a focus or hover hold that is still on: the bar stays on screen, so its
    /// hover and focus do not change (review of pklnx/dokumentum-legacy#241, finding 2).
    @Test func aReplacingMoveKeepsAnActiveHold() async throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        await library.timer.waitForStarts(1)
        library.trash.setUndoNoticeHold(.hover, true)
        library.trash.setUndoNoticeHold(.focus, true)

        library.trash.moveToTrash(Fixtures.documentID(2))

        #expect(library.trash.undoNotice?.instanceID == Fixtures.documentID(2))
        #expect(library.trash.undoNoticeHolds == [.hover, .focus], "the replacing move dropped the holds")
        #expect(library.trash.undoNoticeTimer == nil, "a timer runs under the pointer")
        #expect(library.timer.started == 1)
        library.trash.setUndoNoticeHold(.focus, false)
        library.trash.setUndoNoticeHold(.hover, false)
        await library.timer.waitForStarts(2)
        let timer = try #require(library.trash.undoNoticeTimer)
        library.timer.fire()
        await ended(timer)
        #expect(library.trash.undoNotice == nil)
    }

    /// A focus or hover hold left over while no notice was on screen does not hold the next notice: there was no bar
    /// to hold it (delta review of pklnx/dokumentum-legacy#241). VoiceOver's hold stays.
    @Test func aStaleHoldDoesNotHoldANewNotice() async throws {
        let library = try makeLibrary()
        library.trash.setUndoNoticeHold(.hover, true)
        library.trash.setUndoNoticeHold(.focus, true)
        #expect(library.trash.undoNotice == nil)

        library.trash.moveToTrash(Fixtures.documentID(1))

        #expect(library.trash.undoNoticeHolds.isEmpty, "a stale hold holds the new notice")
        await library.timer.waitForStarts(1)
        let timer = try #require(library.trash.undoNoticeTimer)
        library.timer.fire()
        await ended(timer)
        #expect(library.trash.undoNotice == nil)

        library.trash.setUndoNoticeHold(.assistiveTechnology, true)
        library.trash.moveToTrash(Fixtures.documentID(2))
        #expect(library.trash.undoNoticeHolds == [.assistiveTechnology])
        #expect(library.trash.undoNoticeTimer == nil)
    }

    /// A hold that begins after the sleep returned, before the timer's job ran, keeps the notice (review of pklnx/dokumentum-legacy#241,
    /// finding 3). The test holds the main actor between the two, so the order is fixed.
    @Test func aHoldAfterTheSleepEndedKeepsTheNotice() async throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        await library.timer.waitForStarts(1)
        let timer = try #require(library.trash.undoNoticeTimer)

        library.timer.fire()
        library.trash.setUndoNoticeHold(.hover, true)
        await ended(timer)

        #expect(library.trash.undoNotice != nil, "the notice ended under the pointer")
    }

    @Test func emptyTrashEndsTheNotice() throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        library.model.selection = .trash
        library.trash.moveToTrash(Fixtures.documentID(4))
        #expect(library.trash.undoNotice != nil)

        library.trash.requestEmptyTrash()
        library.trash.confirmEmptyTrash()

        #expect(library.trash.undoNotice == nil)
        #expect(library.model.counts.count(for: .trash) == 0)
    }

    // MARK: Undo when the document changed meanwhile

    /// Gone meanwhile (Empty Trash on the other device, the purge): Undo restores nothing and ends the notice.
    @Test func undoOfADocumentThatIsGoneDoesNothing() throws {
        let library = try makeLibrary()
        let electricity = Fixtures.documentID(1)
        library.trash.moveToTrash(electricity)
        let other = DocumentTrash(context: ModelContext(library.container))
        #expect(try other.emptyTrash(confirmed: [electricity]) == [electricity])

        library.trash.undo()

        #expect(library.trash.undoNotice == nil)
        #expect(!library.model.snapshot.documents.contains { $0.instanceID == electricity })
        #expect(library.model.counts.count(for: .all) == 8)
        #expect(library.errors.failures.isEmpty, "logged at error level: \(library.errors.failures)")
    }

    /// Restored meanwhile on the other device: Undo changes nothing more.
    @Test func undoOfADocumentRestoredElsewhereKeepsIt() throws {
        let library = try makeLibrary()
        let electricity = Fixtures.documentID(1)
        library.trash.moveToTrash(electricity)
        let other = DocumentTrash(context: ModelContext(library.container))
        #expect(try other.restore([electricity]) == [electricity])

        library.trash.undo()

        #expect(library.trash.undoNotice == nil)
        #expect(ids(library.model.documents).contains(electricity))
        #expect(library.model.counts.count(for: .trash) == 0)
        #expect(library.errors.failures.isEmpty, "logged at error level: \(library.errors.failures)")
    }

    /// Cannot happen within 8 seconds, but handled: a document past its expiry (a `deletedAt` a month back, as another
    /// device with a wrong clock could write) is not restored, the library is read again and the notice ends.
    @Test func undoOfAnExpiredDocumentIsRefused() throws {
        let clock = Clock(try #require(DeadlineDay.today(in: Self.utc, now: Date())))
        let library = try makeLibrary(clock: clock)
        let electricity = Fixtures.documentID(1)
        library.trash.moveToTrash(electricity)
        #expect(library.trash.undoNotice != nil)

        clock.day = try #require(clock.day.adding(days: 400))
        library.trash.undo()

        #expect(library.trash.undoNotice == nil)
        #expect(!ids(library.model.documents).contains(electricity), "an expired document was restored")
        let stored = try ModelContext(library.container).fetch(FetchDescriptor<Document>())
        #expect(stored.first { $0.instanceID == electricity }?.deletedAt != nil)
        #expect(library.errors.failures.isEmpty, "logged at error level: \(library.errors.failures)")
    }

    // MARK: The announcement

    /// A move from the list: announced at once, with the title.
    @Test func aMoveFromTheListIsAnnouncedAtOnce() async throws {
        let library = try makeLibrary()
        library.trash.moveToTrash(Fixtures.documentID(1))
        let notice = try #require(library.trash.undoNotice)
        #expect(!notice.closedDetail)

        let announcement = try #require(library.trash.undoNoticeAnnouncement)
        await ended(announcement)

        #expect(library.announcements.texts == [notice.announcement])
        #expect(notice.announcement.contains("Electricity bill October"))
        #expect(library.pop.started == 0)
    }

    /// A move of the open document (the iPhone's detail menu, ⌘⌫): the announcement waits for the pop (N5).
    @Test func aMoveOfTheOpenDocumentIsAnnouncedAfterThePop() async throws {
        let library = try makeLibrary()
        let electricity = Fixtures.documentID(1)
        library.model.selectedDocumentID = electricity
        library.trash.moveToTrash(electricity)
        let notice = try #require(library.trash.undoNotice)
        #expect(notice.closedDetail)
        #expect(library.model.selectedDocumentID == nil)

        await library.pop.waitForStarts(1)
        #expect(library.announcements.texts.isEmpty, "announced before the pop ended")
        let announcement = try #require(library.trash.undoNoticeAnnouncement)
        library.pop.fire()
        await ended(announcement)

        #expect(library.announcements.texts == [notice.announcement])
    }

    /// The announcement's wait for the pop starts on the main actor, like the timer's sleep (pklnx/dokumentum-legacy#288).
    @Test func theAnnouncementStartsItsWaitForThePopOnTheMainActor() async throws {
        let library = try makeLibrary()
        let electricity = Fixtures.documentID(1)
        library.model.selectedDocumentID = electricity
        library.trash.moveToTrash(electricity)
        let notice = try #require(library.trash.undoNotice)
        await library.pop.waitForStarts(1)
        let announcement = try #require(library.trash.undoNoticeAnnouncement)

        #expect(library.pop.lastSleepRegisteredOnMainThread == true, "the wait for the pop left the main actor")

        library.pop.fire()
        await ended(announcement)
        #expect(library.announcements.texts == [notice.announcement])
    }

    /// A notice that ended before the pop is not announced.
    @Test func aNoticeClosedBeforeThePopIsNotAnnounced() async throws {
        let library = try makeLibrary()
        let electricity = Fixtures.documentID(1)
        library.model.selectedDocumentID = electricity
        library.trash.moveToTrash(electricity)
        await library.pop.waitForStarts(1)
        let announcement = try #require(library.trash.undoNoticeAnnouncement)

        library.trash.closeUndoNotice()
        await ended(announcement)

        #expect(library.announcements.texts.isEmpty)
    }

    // MARK: Motion and days left

    @Test func reduceMotionDropsTheSlide() {
        #expect(TrashUndoNoticeMotion(reduceMotion: true) == .fade)
        #expect(TrashUndoNoticeMotion(reduceMotion: false) == .slide)
    }

    /// "N days left" on the library's day: 30 right after the move, 1 on the last day, `nil` outside the trash.
    @Test func daysLeftCountsDownOnTheLibrarysDay() throws {
        let clock = Clock(DeadlineDay(year: 2026, month: 11, day: 15)!)
        let library = try makeLibrary(clock: clock)
        let container = library.container
        let documents = try container.mainContext.fetch(FetchDescriptor<Document>())
        let electricity = try #require(documents.first { $0.instanceID == Fixtures.documentID(1) })
        electricity.deletedAt = Date(timeIntervalSince1970: 1_794_700_800)  // 2026-11-15 00:00 UTC
        let statement = try #require(documents.first { $0.instanceID == Fixtures.documentID(4) })
        statement.deletedAt = Date(timeIntervalSince1970: 1_794_700_800 + 400 * 86_400)  // a clock ahead
        try container.mainContext.save()
        library.model.reload()
        let row = { (id: UUID) in try #require(library.model.snapshot.documents.first { $0.instanceID == id }) }

        #expect(library.model.daysLeft(of: try row(Fixtures.documentID(1))) == 30)
        #expect(
            library.model.daysLeft(of: try row(Fixtures.documentID(4))) == 30, "a future deletedAt is not clamped to 30"
        )
        #expect(library.model.daysLeft(of: try row(Fixtures.documentID(2))) == nil, "a live document has days left")

        clock.day = try #require(clock.day.adding(days: 29))
        library.model.dayMayHaveChanged()

        #expect(library.model.daysLeft(of: try row(Fixtures.documentID(1))) == 1)
    }
}
