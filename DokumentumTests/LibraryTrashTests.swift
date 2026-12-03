import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

#if os(macOS)
    import AppKit
#endif

/// The window's trash actions on the sample store (plan of pklnx/dokumentum-legacy#3, part 4): what the list, the counts and the
/// selection do after a move, a restore and Empty Trash, and that Empty Trash deletes only what its
/// confirmation counted. In-memory stores only.
@MainActor
struct LibraryTrashTests {
    private typealias Fixtures = FixtureCatalog

    /// The sample library in a store, as a `-UITestSeed` launch has it.
    private func makeLibrary() throws -> (model: LibraryModel, trash: LibraryTrash, container: ModelContainer) {
        let container = try makeInMemoryContainer()
        try FixtureSeeder.write(into: container.mainContext, instanceIDs: .fixed)
        let model = LibraryModel(source: StoreLibrarySource(container: container))
        return (model, LibraryTrash(model: model), container)
    }

    private func ids(_ documents: [LibraryDocument]) -> [UUID] { documents.map(\.instanceID) }

    @Test func movingTheOpenDocumentRemovesItFromTheListAndDeselectsIt() throws {
        let (model, trash, _) = try makeLibrary()
        let electricity = Fixtures.documentID(1)
        model.selectedDocumentID = electricity
        #expect(trash.openDocument?.instanceID == electricity)
        #expect(model.counts.count(for: .trash) == 0)

        trash.moveToTrash(electricity)

        #expect(!ids(model.documents).contains(electricity), "still in the Inbox")
        #expect(model.selectedDocumentID == nil, "the open document stays selected")
        #expect(trash.openDocument == nil)
        #expect(model.counts.count(for: .inbox) == 4)
        #expect(model.counts.count(for: .all) == 8)
        #expect(model.counts.count(for: .trash) == 1)
        #expect(
            model.counts.count(for: .tag(Fixtures.tax.instanceID)) == 2, "the trashed document still counts for Tax")
        model.selection = .trash
        #expect(ids(model.documents) == [electricity])
        #expect(model.documents.first?.deletedAt != nil)
    }

    @Test func restoringBringsTheDocumentBackWithItsInboxStateAndMetadata() throws {
        let (model, trash, _) = try makeLibrary()
        let before = try #require(model.snapshot.documents.first { $0.instanceID == Fixtures.documentID(3) })
        #expect(before.isInbox == false)
        trash.moveToTrash(before.instanceID)
        model.selection = .trash
        model.selectedDocumentID = before.instanceID
        #expect(trash.openDocument?.isTrashed == true)

        trash.restore(before.instanceID)

        #expect(model.documents.isEmpty, "still in the trash")
        #expect(model.selectedDocumentID == nil, "the restored document stays open in the trash")
        let after = try #require(model.snapshot.documents.first { $0.instanceID == before.instanceID })
        #expect(after == before, "every listed value is as it was, the inbox state included")
        model.selection = .tag(Fixtures.tax.instanceID)
        #expect(ids(model.documents).contains(before.instanceID))
        #expect(model.counts.count(for: .trash) == 0)
    }

    @Test func emptyTrashDeletesWhatTheConfirmationCountedAndNothingElse() throws {
        let (model, trash, container) = try makeLibrary()
        let first = Fixtures.documentID(1)
        let second = Fixtures.documentID(4)
        let later = Fixtures.documentID(7)
        trash.moveToTrash(first)
        trash.moveToTrash(second)

        trash.requestEmptyTrash()
        #expect(trash.isConfirmingEmptyTrash)
        #expect(trash.pendingEmptyTrash == [first, second])
        // Trashed while the confirmation is open: not part of what it counted.
        trash.moveToTrash(later)
        trash.confirmEmptyTrash()

        #expect(!trash.isConfirmingEmptyTrash)
        #expect(model.counts.count(for: .trash) == 1)
        #expect(model.counts.count(for: .all) == 6)
        model.selection = .trash
        #expect(ids(model.documents) == [later])
        let stored = try ModelContext(container).fetch(FetchDescriptor<Document>()).map(\.instanceID)
        #expect(Set(stored) == Set((1...9).map(Fixtures.documentID)).subtracting([first, second]))
        #expect(
            try ModelContext(container).fetchCount(FetchDescriptor<DocumentFile>()) == 6,
            "8 samples have a file; 2 of them are gone")
    }

    // MARK: Retention (pklnx/dokumentum-legacy#16, part 1a)

    /// A test's "today", which the model reads through its closure.
    private final class Clock {
        var day: DeadlineDay
        init(_ day: DeadlineDay) { self.day = day }
    }

    private static let utc = TimeZone(identifier: "UTC")!
    /// When the samples below were moved to the trash, and its day in UTC.
    private static let trashedAt = Date(timeIntervalSince1970: 1_793_000_000)
    private static var trashedDay: DeadlineDay { DeadlineDay.today(in: utc, now: trashedAt)! }

    /// The sample library with the electricity bill (tagged Tax) trashed at `trashedAt` and the account statement
    /// trashed 10 days later; the model reads `clock`'s day in UTC.
    private func makeTrashedLibrary(on clock: Clock) throws -> (
        model: LibraryModel, trash: LibraryTrash, container: ModelContainer
    ) {
        let container = try makeInMemoryContainer()
        try FixtureSeeder.write(into: container.mainContext, instanceIDs: .fixed)
        let documents = try container.mainContext.fetch(FetchDescriptor<Document>())
        for document in documents {
            if document.instanceID == Fixtures.documentID(1) { document.deletedAt = Self.trashedAt }
            if document.instanceID == Fixtures.documentID(4) {
                document.deletedAt = Self.trashedAt.addingTimeInterval(10 * 86_400)
            }
        }
        try container.mainContext.save()
        let model = LibraryModel(
            source: StoreLibrarySource(container: container), today: { clock.day }, timeZone: { Self.utc })
        return (model, LibraryTrash(model: model), container)
    }

    /// From day 30 on, the electricity bill has left the Trash: not listed, not counted, not in Empty Trash's
    /// confirmation and not found by a chip in the Trash (its tag Tax). It stays in the store until the purge.
    @Test func anExpiredDocumentLeavesTheTrashButStaysInTheStore() throws {
        let clock = Clock(Self.trashedDay.adding(days: 29)!)
        let (model, trash, container) = try makeTrashedLibrary(on: clock)
        let electricity = Fixtures.documentID(1)
        let statement = Fixtures.documentID(4)
        model.selection = .trash
        #expect(Set(ids(model.documents)) == [electricity, statement], "the last day: still listed")
        #expect(model.counts.count(for: .trash) == 2)
        model.search.tokens = [.tag(Fixtures.tax.instanceID)]
        #expect(ids(model.documents) == [electricity])

        clock.day = Self.trashedDay.adding(days: 30)!
        model.reload()

        #expect(ids(model.documents).isEmpty, "a chip in the Trash does not find it")
        model.search.tokens = []
        #expect(ids(model.documents) == [statement])
        #expect(model.counts.count(for: .trash) == 1)
        #expect(model.counts.count(for: .all) == 7)
        #expect(!model.snapshot.documents.contains { $0.instanceID == electricity })
        trash.requestEmptyTrash()
        #expect(trash.pendingEmptyTrash == [statement])
        trash.isConfirmingEmptyTrash = false
        let stored = try ModelContext(container).fetch(FetchDescriptor<Document>())
        #expect(stored.first { $0.instanceID == electricity }?.deletedAt == Self.trashedAt, "nothing is deleted")
    }

    /// At the day change, a listed trashed document that reaches its expiry leaves the Trash, and its open detail
    /// with it (N3).
    @Test func onTheDayChangeAnExpiredDocumentLeavesTheList() throws {
        let clock = Clock(Self.trashedDay.adding(days: 29)!)
        let (model, _, _) = try makeTrashedLibrary(on: clock)
        let electricity = Fixtures.documentID(1)
        model.selection = .trash
        model.selectedDocumentID = electricity
        #expect(ids(model.documents).contains(electricity))

        clock.day = Self.trashedDay.adding(days: 30)!
        model.dayMayHaveChanged()

        #expect(!ids(model.documents).contains(electricity))
        #expect(model.selectedDocumentID == nil, "the detail closes")
        #expect(model.counts.count(for: .trash) == 1)
        #expect(model.today == clock.day)
    }

    /// A document that expired while shown (the day changed, the notification has not come yet): Restore is refused,
    /// the library is read again, and the row leaves, with no alert. It stays in the trash in the store.
    @Test func aRefusedRestoreReloadsAndTheRowLeaves() throws {
        let clock = Clock(Self.trashedDay.adding(days: 29)!)
        let (model, trash, container) = try makeTrashedLibrary(on: clock)
        let electricity = Fixtures.documentID(1)
        model.selection = .trash
        model.selectedDocumentID = electricity
        #expect(trash.openDocument?.instanceID == electricity)

        clock.day = Self.trashedDay.adding(days: 30)!
        trash.restore(electricity)

        #expect(!ids(model.documents).contains(electricity))
        #expect(model.selectedDocumentID == nil)
        #expect(trash.openDocument == nil)
        model.selection = .inbox
        #expect(!ids(model.documents).contains(electricity), "not restored")
        let stored = try ModelContext(container).fetch(FetchDescriptor<Document>())
        #expect(stored.first { $0.instanceID == electricity }?.deletedAt == Self.trashedAt)
    }

    /// The tokens of the copy tests below: `token(1)` is smaller than `token(2)`.
    private static func token(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!
    }

    /// The electricity bill's live row and a second copy of it that is trashed at `trashedAt`. With `copyIsThePick` the
    /// copy is modified **later** (and has the larger token), so it is the pick and hides the live row; without, it is
    /// modified earlier (and has the smaller token) and the live row is the pick.
    private func addTrashedCopy(of electricity: UUID, copyIsThePick: Bool, to container: ModelContainer) throws {
        let context = container.mainContext
        let live = try #require(
            try context.fetch(FetchDescriptor<Document>()).first { $0.instanceID == electricity })
        live.tiebreaker = Self.token(copyIsThePick ? 1 : 2)
        let copy = Document(title: "Trashed copy", createdAt: Self.trashedAt.addingTimeInterval(-365 * 86_400))
        copy.instanceID = electricity
        copy.deletedAt = Self.trashedAt
        copy.tiebreaker = Self.token(copyIsThePick ? 2 : 1)
        copy.modifiedAt = live.modifiedAt.addingTimeInterval(copyIsThePick ? 86_400 : -86_400)
        context.insert(copy)
        try context.save()
    }

    /// Copies sharing an `instanceID` (pklnx/dokumentum-legacy#205, pklnx/dokumentum-legacy#344): an expired, trashed copy of the electricity bill that is **not the
    /// pick** does not hide the live document, which is the pick (modified last). On day 30 the id is in All Documents,
    /// not in the Trash, and in the snapshot once (review A, N1). The list collapses by the pick, so with the trashed copy
    /// as the pick it is the other case, `aTrashedPickHidesTheLiveCopy…`.
    @Test func anExpiredCopyThatIsNotThePickDoesNotHideTheLivePick() throws {
        let container = try makeInMemoryContainer()
        try FixtureSeeder.write(into: container.mainContext, instanceIDs: .fixed)
        let electricity = Fixtures.documentID(1)
        try addTrashedCopy(of: electricity, copyIsThePick: false, to: container)
        let clock = Clock(Self.trashedDay.adding(days: 29)!)
        let model = LibraryModel(
            source: StoreLibrarySource(container: container), today: { clock.day }, timeZone: { Self.utc })
        model.selection = .trash
        #expect(ids(model.documents).isEmpty, "the live pick is shown, not the trashed copy")
        model.selection = .all
        #expect(ids(model.documents).contains(electricity))

        clock.day = Self.trashedDay.adding(days: 30)!
        model.reload()

        model.selection = .trash
        #expect(ids(model.documents).isEmpty)
        model.selection = .all
        #expect(ids(model.documents).contains(electricity))
        #expect(model.snapshot.documents.filter { $0.instanceID == electricity }.count == 1)
    }

    /// Mixed trash, the list side (pklnx/dokumentum-legacy#344; maintainer decision 2 of 2026-11-21): a trashed copy that is the pick hides the
    /// live copy, which has the **smaller token and an earlier `modifiedAt`** (otherwise a pick that ignores `modifiedAt`
    /// passes). The list shows the document in the Trash only. After its expiry day it is shown nowhere: `reload` drops
    /// the expired row after the collapse. The purge deletes the pick, and the document is back, live, in All
    /// Documents. *Counter-proof:* the pick ignoring `modifiedAt` shows the live copy from the start.
    @Test func aTrashedPickHidesTheLiveCopyIsShownNowhereAfterItsExpiryAndComesBackWithThePurge() throws {
        let container = try makeInMemoryContainer()
        try FixtureSeeder.write(into: container.mainContext, instanceIDs: .fixed)
        let electricity = Fixtures.documentID(1)
        try addTrashedCopy(of: electricity, copyIsThePick: true, to: container)
        let clock = Clock(Self.trashedDay.adding(days: 29)!)
        let model = LibraryModel(
            source: StoreLibrarySource(container: container), today: { clock.day }, timeZone: { Self.utc })
        model.selection = .trash
        #expect(ids(model.documents) == [electricity], "the Trash shows the trashed pick")
        #expect(model.documents.first?.title == "Trashed copy")
        model.selection = .all
        #expect(!ids(model.documents).contains(electricity), "the live copy is hidden")

        clock.day = Self.trashedDay.adding(days: 30)!
        model.reload()
        model.selection = .trash
        #expect(ids(model.documents).isEmpty)
        model.selection = .all
        #expect(!ids(model.documents).contains(electricity), "between expiry and purge it is shown nowhere")

        let suite = TestDefaultsSuite(topic: "TrashSightings")
        defer { suite.remove() }
        let sightings = TrashSightings(defaultsSuite: suite.name)
        sightings.replace(with: [TrashSighting.Key(instanceID: electricity, deletedAt: Self.trashedAt): Self.trashedAt])
        let report = try TrashPurge.perform(
            in: container, now: Self.trashedAt.addingTimeInterval(40 * 86_400), mode: .noGate, lastImportStart: nil,
            retention: .standard, sightings: sightings)
        #expect(report.deleted == 1)

        model.reload()
        #expect(ids(model.documents).contains(electricity), "the document is back, live")
        #expect(model.snapshot.documents.first { $0.instanceID == electricity }?.isTrashed == false)
        #expect(model.snapshot.documents.first { $0.instanceID == electricity }?.title != "Trashed copy")
    }

    /// The same with **Empty Trash** in place of the purge, on a trashed pick that has not expired: the live copy is back
    /// in the library at once. *Counter-proof:* the pick ignoring `modifiedAt`.
    @Test func aTrashedPickHidesTheLiveCopyUntilEmptyTrashDeletesIt() throws {
        let container = try makeInMemoryContainer()
        try FixtureSeeder.write(into: container.mainContext, instanceIDs: .fixed)
        let electricity = Fixtures.documentID(1)
        try addTrashedCopy(of: electricity, copyIsThePick: true, to: container)
        let clock = Clock(Self.trashedDay.adding(days: 5)!)
        let model = LibraryModel(
            source: StoreLibrarySource(container: container), today: { clock.day }, timeZone: { Self.utc })
        let trash = LibraryTrash(model: model)
        model.selection = .trash
        #expect(ids(model.documents) == [electricity])

        trash.requestEmptyTrash()
        #expect(trash.pendingEmptyTrash == [electricity])
        trash.confirmEmptyTrash()

        model.selection = .all
        #expect(ids(model.documents).contains(electricity), "the live copy is back at once")
        let stored = try ModelContext(container).fetch(FetchDescriptor<Document>()).filter {
            $0.instanceID == electricity
        }
        #expect(stored.map(\.title) != [] && !stored.contains { $0.title == "Trashed copy" })
    }

    /// One day before its expiry, Restore works as before.
    @Test func onTheLastDayRestoreStillWorks() throws {
        let clock = Clock(Self.trashedDay.adding(days: 29)!)
        let (model, trash, _) = try makeTrashedLibrary(on: clock)
        let electricity = Fixtures.documentID(1)
        trash.restore(electricity)
        model.selection = .inbox
        #expect(ids(model.documents).contains(electricity))
        #expect(model.counts.count(for: .trash) == 1)
    }

    @Test func cancellingTheConfirmationDeletesNothing() throws {
        let (model, trash, container) = try makeLibrary()
        trash.moveToTrash(Fixtures.documentID(1))
        trash.requestEmptyTrash()
        #expect(trash.isConfirmingEmptyTrash)

        trash.isConfirmingEmptyTrash = false
        trash.confirmEmptyTrash()

        #expect(trash.pendingEmptyTrash == nil)
        #expect(model.counts.count(for: .trash) == 1)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<Document>()) == 9)
    }

    @Test func anEmptyTrashAsksNothing() throws {
        let (_, trash, _) = try makeLibrary()
        trash.requestEmptyTrash()
        #expect(!trash.isConfirmingEmptyTrash)
        #expect(trash.trashCount == 0)
    }

    @Test func aSourceThatCannotWriteOffersNoTrash() {
        let model = LibraryModel(source: FixtureLibrarySource())
        let trash = LibraryTrash(model: model)
        #expect(!trash.isAvailable)
        trash.moveToTrash(Fixtures.documentID(1))
        trash.requestEmptyTrash()
        #expect(!trash.isConfirmingEmptyTrash)
        #expect(model.counts.count(for: .inbox) == 5)
    }

    /// A full swipe trashes only on the iPhone; on the Mac the swipe reveals the button, which a click trashes (#15).
    @Test func aFullSwipeTrashesOnlyOnTheIPhone() {
        #if os(macOS)
            #expect(!TrashRowActions.allowsFullSwipe)
        #else
            #expect(TrashRowActions.allowsFullSwipe)
        #endif
    }

    #if os(macOS)
        // MARK: ⌘⌫ in a text field

        private func keyDown() throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                    context: nil, characters: "\u{8}", charactersIgnoringModifiers: "\u{8}", isARepeat: false,
                    keyCode: 51))
        }

        private func mouseDown() throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }

        @Test func commandDeleteFromTheKeyboardGoesToTheEditedText() throws {
            let textView = NSTextView()
            textView.isEditable = true
            #expect(CommandDeleteRouting.editingTextView(firstResponder: textView, event: try keyDown()) === textView)
        }

        @Test func commandDeleteTrashesWhenNoTextIsEdited() throws {
            let readOnly = NSTextView()
            readOnly.isEditable = false
            #expect(CommandDeleteRouting.editingTextView(firstResponder: readOnly, event: try keyDown()) == nil)
            #expect(CommandDeleteRouting.editingTextView(firstResponder: NSView(), event: try keyDown()) == nil)
            #expect(CommandDeleteRouting.editingTextView(firstResponder: nil, event: try keyDown()) == nil)
            // A click on the menu item is a request to trash, also while a text field has the focus.
            let textView = NSTextView()
            textView.isEditable = true
            #expect(CommandDeleteRouting.editingTextView(firstResponder: textView, event: try mouseDown()) == nil)
            #expect(CommandDeleteRouting.editingTextView(firstResponder: textView, event: nil) == nil)
        }

        @Test func theHandedBackKeyDeletesToTheStartOfTheLine() {
            let textView = NSTextView()
            textView.isEditable = true
            textView.string = "Electricity bill October"
            textView.setSelectedRange(NSRange(location: 16, length: 0))

            CommandDeleteRouting.deleteToBeginningOfLine(in: textView)

            #expect(textView.string == " October")
        }
    #endif
}
