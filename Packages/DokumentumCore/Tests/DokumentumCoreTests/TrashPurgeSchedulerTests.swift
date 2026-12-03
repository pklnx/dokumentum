import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

/// When the purge runs (pklnx/dokumentum-legacy#16, part 1b; plan §2): at launch, after store changes, at the end of its own store's
/// imports, on activation and at one wake timer, one run at a time; the mode of choice × opened store (B1); the gate
/// counts only its own store's successful imports (N2); on a CloudKit store the wake alone purges nothing (N8).
/// Injected clock, sleep and import events: an `NSPersistentCloudKitContainer.Event` cannot be constructed.
@MainActor
struct TrashPurgeSchedulerTests {
    static let ownStore = "OWN-STORE"

    /// A purger that records its runs and returns the given reports; with a gate, each run waits there.
    final class StubPurger: TrashPurging {
        let started = TestSignal()
        let gate: Checkpoint?
        private let runs = Mutex<[(TrashPurgeMode, Date?)]>([])
        private let reports: Mutex<[TrashPurgeReport]>

        /// The runs (counted from 1) that fail and return `nil`.
        let failing: Set<Int>

        init(reports: [TrashPurgeReport] = [], gate: Checkpoint? = nil, failing: Set<Int> = []) {
            self.reports = Mutex(reports)
            self.gate = gate
            self.failing = failing
        }

        var lastImportStarts: [Date?] { runs.withLock { $0.map(\.1) } }

        func run(mode: TrashPurgeMode, lastImportStart: Date?) async -> TrashPurgeReport? {
            let run = runs.withLock { runs in
                runs.append((mode, lastImportStart))
                return runs.count
            }
            started.fire()
            if let gate { await gate.pass() }
            if failing.contains(run) { return nil }
            return reports.withLock { $0.isEmpty ? TrashPurgeReport() : $0.removeFirst() }
        }
    }

    /// The durations the wake timer asked to sleep.
    final class SleepLog: Sendable {
        let durations = Mutex<[Duration]>([])
    }

    struct Setup {
        let scheduler: TrashPurgeScheduler
        let runs: TestSignal
        let imports: TestSignal
        let wake: ManualDebounce
        let changes: AsyncStream<Void>.Continuation
        let events: AsyncStream<CloudImportEvent>.Continuation
    }

    func makeScheduler(
        purger: any TrashPurging, mode: TrashPurgeMode = .noGate, storeIdentifier: String? = ownStore,
        clock: TestClock = TestClock(purgeDue), sleeps: SleepLog? = nil
    ) -> Setup {
        let (changes, changeInput) = AsyncStream<Void>.makeStream()
        let (events, eventInput) = AsyncStream<CloudImportEvent>.makeStream()
        let wake = ManualDebounce()
        let wakeSleep = wake.sleep
        let scheduler = TrashPurgeScheduler(
            purger: purger, mode: mode, storeIdentifier: storeIdentifier, changes: changes, importEvents: events,
            sleep: { duration in
                sleeps?.durations.withLock { $0.append(duration) }
                try await wakeSleep(duration)
            }, now: clock.function)
        let runs = TestSignal()
        let imports = TestSignal()
        scheduler.didFinishRun = { _ in runs.fire() }
        scheduler.didHandleImport = { _ in imports.fire() }
        return Setup(
            scheduler: scheduler, runs: runs, imports: imports, wake: wake, changes: changeInput, events: eventInput)
    }

    // MARK: Triggers

    @Test func itRunsOnceAtLaunch() async {
        let purger = StubPurger()
        let setup = makeScheduler(purger: purger)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        #expect(purger.started.count == 1, "a second start() does not run again")
        #expect(setup.scheduler.completedRuns == 1)
    }

    @Test func aStoreChangeAndAnActivationEachRunIt() async {
        let purger = StubPurger()
        let setup = makeScheduler(purger: purger)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        setup.changes.yield()
        await setup.runs.wait(for: 2)
        setup.scheduler.sceneBecameActive()
        await setup.runs.wait(for: 3)
        #expect(purger.started.count == 3)
    }

    /// The end of an import of its own store runs it; a successful one records its start, a failed one does not.
    /// An import of another store is ignored. Counter-proofs: ignore `succeeded` (the failed start is recorded), ignore
    /// `storeIdentifier` (the other store's start is recorded).
    @Test func onlyItsOwnStoresImportsCountAndOnlySuccessfulOnesOpenTheGate() async {
        let purger = StubPurger()
        let setup = makeScheduler(purger: purger, mode: .importGate)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        let early = purgeStart.addingTimeInterval(3_600)
        let late = purgeStart.addingTimeInterval(7_200)

        setup.events.yield(CloudImportEvent(succeeded: true, started: late, storeIdentifier: "OTHER-STORE"))
        await setup.imports.wait(for: 1)
        #expect(setup.scheduler.lastImportStart == nil, "another store's import never opens the gate")
        setup.events.yield(CloudImportEvent(succeeded: false, started: late, storeIdentifier: Self.ownStore))
        await setup.imports.wait(for: 2)
        await setup.runs.wait(for: 2)
        #expect(setup.scheduler.lastImportStart == nil, "a failed import opens nothing")
        setup.events.yield(CloudImportEvent(succeeded: true, started: early, storeIdentifier: Self.ownStore))
        await setup.imports.wait(for: 3)
        await setup.runs.wait(for: 3)
        #expect(setup.scheduler.lastImportStart == early)
        #expect(purger.lastImportStarts == [nil, nil, early])
        #expect(purger.started.count == 3, "the other store's import ran nothing")
    }

    /// An import recorded while the clock ran fast, the clock corrected since: the next run drops its start, so the gate
    /// waits for a fresh import (review A item 1, delta review). Counter-proof: keep the start, and the run gets it.
    @Test func anImportStartAheadOfTheClockIsDropped() async {
        let clock = TestClock(purgeDue)
        let purger = StubPurger()
        let setup = makeScheduler(purger: purger, mode: .importGate, clock: clock)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        let fast = purgeDue.addingTimeInterval(10 * purgeDay)
        setup.events.yield(CloudImportEvent(succeeded: true, started: fast, storeIdentifier: Self.ownStore))
        await setup.runs.wait(for: 2)
        #expect(purger.lastImportStarts == [nil, nil], "the run at the corrected clock got no import start")
        #expect(setup.scheduler.lastImportStart == nil)

        let real = purgeDue.addingTimeInterval(-60)
        setup.events.yield(CloudImportEvent(succeeded: true, started: real, storeIdentifier: Self.ownStore))
        await setup.runs.wait(for: 3)
        #expect(purger.lastImportStarts == [nil, nil, real], "a fresh import counts")
    }

    /// Without its own store identifier (it could not be read), no import counts: the gate stays shut.
    @Test func withoutAStoreIdentifierNoImportCounts() async {
        let purger = StubPurger()
        let setup = makeScheduler(purger: purger, mode: .importGate, storeIdentifier: nil)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        setup.events.yield(CloudImportEvent(succeeded: true, started: purgeDue, storeIdentifier: ""))
        await setup.imports.wait(for: 1)
        #expect(setup.scheduler.lastImportStart == nil)
    }

    /// Requests during a run queue exactly one more run, however many arrive.
    @Test func overlappingRequestsQueueOneMoreRun() async {
        let gate = Checkpoint()
        defer { gate.release() }
        let purger = StubPurger(gate: gate)
        let setup = makeScheduler(purger: purger)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await gate.reached()
        for _ in 0..<5 { setup.scheduler.requestRun() }
        #expect(setup.scheduler.isQueued)
        #expect(purger.started.count == 1)
        gate.release()
        await setup.runs.wait(for: 2)
        #expect(purger.started.count == 2)
        #expect(!setup.scheduler.isQueued)
    }

    /// One wake timer at the next purge time; it runs again when it ends, and `stop()` ends it.
    @Test func theWakeTimerRunsAtTheNextPurgeTimeAndStopEndsIt() async {
        let clock = TestClock(purgeDue)
        var waiting = TrashPurgeReport()
        waiting.nextWake = purgeDue.addingTimeInterval(5 * 3_600)
        let purger = StubPurger(reports: [waiting])
        let sleeps = SleepLog()
        let setup = makeScheduler(purger: purger, clock: clock, sleeps: sleeps)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        #expect(setup.scheduler.scheduledWake == waiting.nextWake)
        await setup.wake.waitForStarts(1)
        #expect(sleeps.durations.withLock { $0 } == [.seconds(5 * 3_600)])
        setup.wake.fire()
        await setup.runs.wait(for: 2)
        #expect(setup.scheduler.scheduledWake == nil, "the second run waits for nothing")

        var again = TrashPurgeReport()
        again.nextWake = purgeDue.addingTimeInterval(3_600)
        let second = StubPurger(reports: [again])
        let stopped = makeScheduler(purger: second, clock: clock)
        stopped.scheduler.start()
        await stopped.runs.wait(for: 1)
        await stopped.wake.waitForStarts(1)
        stopped.scheduler.stop()
        #expect(stopped.scheduler.scheduledWake == nil)
        // The cancel ends the timer's sleep at once (its cancellation handler runs in `stop()`), so nothing is left
        // to fire. Counter-proof: `stop()` without the timer's cancel, and the sleep is still waiting.
        #expect(!stopped.wake.isWaiting, "stop() ended the wake")
        stopped.wake.fire()
        #expect(second.started.count == 1, "a stopped scheduler's wake runs nothing")
    }

    /// `stop()` during a run stops the scheduler for good (review B, item 1): the run finishes, but it arms no wake,
    /// the request queued during it does not run, and a later request starts nothing. Counter-proofs: drop the
    /// `stopped` check in `scheduleWake` (a wake is armed), or in the loop and `stop()`'s clearing of `isQueued` (a
    /// second run follows).
    @Test func stopDuringARunStopsForGood() async {
        let gate = Checkpoint()
        defer { gate.release() }
        var waiting = TrashPurgeReport()
        waiting.nextWake = purgeDue.addingTimeInterval(3_600)
        let purger = StubPurger(reports: [waiting, waiting], gate: gate)
        let setup = makeScheduler(purger: purger)
        setup.scheduler.start()
        await gate.reached()
        setup.scheduler.requestRun()
        #expect(setup.scheduler.isQueued)
        setup.scheduler.stop()
        #expect(!setup.scheduler.isQueued)
        gate.release()
        await setup.runs.wait(for: 1)
        // The drain runs on the main actor from `didFinishRun` to its end or its next run's start, so its state is
        // settled when this test resumes.
        #expect(!setup.scheduler.isRunning, "no queued run followed")
        #expect(setup.scheduler.scheduledWake == nil, "the run in flight armed no wake")
        #expect(setup.wake.started == 0)
        setup.scheduler.requestRun()
        setup.scheduler.sceneBecameActive()
        #expect(!setup.scheduler.isRunning, "a later request starts nothing")
        #expect(purger.started.count == 1)
        #expect(setup.scheduler.completedRuns == 1)
    }

    /// A failed run keeps the wake the run before it set (review B, item 3). Counter-proof: schedule `nil` on a failed
    /// run, and the wake is gone.
    @Test func aFailedRunKeepsTheWake() async {
        var waiting = TrashPurgeReport()
        waiting.nextWake = purgeDue.addingTimeInterval(3_600)
        let purger = StubPurger(reports: [waiting], failing: [2])
        let setup = makeScheduler(purger: purger)
        defer { setup.scheduler.stop() }
        #expect(setup.scheduler.lastReport == nil)
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        #expect(setup.scheduler.scheduledWake == waiting.nextWake)
        // The Sync lab shows the last run's report (pklnx/dokumentum-legacy#31, part 2): the first run's, then none for the failed one.
        #expect(setup.scheduler.lastReport == waiting)
        setup.scheduler.sceneBecameActive()
        await setup.runs.wait(for: 2)
        #expect(setup.scheduler.scheduledWake == waiting.nextWake, "the failed second run kept it")
        #expect(setup.scheduler.lastReport == nil, "a failed run leaves no report")
        #expect(setup.wake.isWaiting)
    }

    // MARK: With the real purger

    /// A store with one document trashed and first seen at `purgeStart`, the real purger at `clock`.
    func purgingSetup(
        _ store: PurgeStore, mode: TrashPurgeMode, clock: TestClock
    ) throws -> (Setup, PersistentIdentifier) {
        let id = try store.insert(deletedAt: purgeStart)
        try store.see(at: purgeStart)
        let purger = TrashPurger(container: store.container, sightings: store.sightings, now: clock.function)
        return (makeScheduler(purger: purger, mode: mode, clock: clock), id)
    }

    /// B1: the modes the launch gets for a CloudKit choice opened locally plan nothing, at launch, after a late import
    /// of its own store and at the wake; a local choice purges at launch, with no gate. Counter-proof: decide by
    /// `opened` alone (`TrashPurgeModeTests`), and these launches purge.
    @Test(arguments: [ArchiveStore.OpenedStore.local, .localFallback])
    func aCloudKitChoiceOpenedLocallyNeverPurges(opened: ArchiveStore.OpenedStore) async throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let mode = try #require(
            TrashPurgeMode.decide(choice: .cloudKit, opened: opened, arguments: [], isRunningTests: false))
        let clock = TestClock(purgeDue)
        let (setup, id) = try purgingSetup(store, mode: mode, clock: clock)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        setup.events.yield(CloudImportEvent(succeeded: true, started: purgeDue, storeIdentifier: Self.ownStore))
        await setup.runs.wait(for: 2)
        setup.scheduler.sceneBecameActive()
        await setup.runs.wait(for: 3)
        #expect(setup.scheduler.scheduledWake == nil)
        #expect(try store.documents()[id]?.trashed == true, "\(mode)")
    }

    @Test(arguments: [ArchiveStore.OpenedStore.local, .localFallback])
    func aLocalChoicePurgesAtLaunchWithNoGate(opened: ArchiveStore.OpenedStore) async throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let mode = try #require(
            TrashPurgeMode.decide(choice: .local, opened: opened, arguments: [], isRunningTests: false))
        let (setup, id) = try purgingSetup(store, mode: mode, clock: TestClock(purgeDue))
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        #expect(try store.documents()[id] == nil)
    }

    /// The gate with the real purger: a failed import and another store's import never purge; an import of its own
    /// store that started an hour after the purge time does.
    @Test func onACloudKitStoreOnlyItsOwnLateSuccessfulImportPurges() async throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let (setup, id) = try purgingSetup(store, mode: .importGate, clock: TestClock(purgeDue))
        defer { setup.scheduler.stop() }
        let late = purgeStart.addingTimeInterval(37 * purgeDay + 3_600)
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        #expect(try store.documents()[id] != nil, "no import yet")

        setup.events.yield(CloudImportEvent(succeeded: false, started: late, storeIdentifier: Self.ownStore))
        await setup.runs.wait(for: 2)
        setup.events.yield(CloudImportEvent(succeeded: true, started: late, storeIdentifier: "OTHER-STORE"))
        await setup.imports.wait(for: 2)
        setup.scheduler.sceneBecameActive()
        await setup.runs.wait(for: 3)
        #expect(try store.documents()[id] != nil, "a failed import and another store's never purge")

        setup.events.yield(CloudImportEvent(succeeded: true, started: late, storeIdentifier: Self.ownStore))
        await setup.runs.wait(for: 4)
        #expect(try store.documents()[id] == nil)
    }

    /// N8: on a CloudKit store the wake at the purge time purges nothing, as no import started after it; the next
    /// import's end does.
    @Test func onACloudKitStoreTheWakePurgesNothingAndTheNextImportDoes() async throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let purgeTime = purgeStart.addingTimeInterval(37 * purgeDay)
        let clock = TestClock(purgeStart.addingTimeInterval(36 * purgeDay))
        let (setup, id) = try purgingSetup(store, mode: .importGate, clock: clock)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        #expect(setup.scheduler.scheduledWake == purgeTime)
        // An import before the purge time: the gate stays shut for this document.
        setup.events.yield(
            CloudImportEvent(succeeded: true, started: clock.now, storeIdentifier: Self.ownStore))
        await setup.runs.wait(for: 2)

        await setup.wake.waitForStarts(2)
        clock.advance(by: purgeTime.timeIntervalSince(clock.now) + 60)
        setup.wake.fire()
        await setup.runs.wait(for: 3)
        #expect(try store.documents()[id] != nil, "the wake alone purges nothing")
        #expect(setup.scheduler.scheduledWake == nil)

        clock.advance(by: 2 * 3_600)
        setup.events.yield(
            CloudImportEvent(
                succeeded: true, started: purgeTime.addingTimeInterval(3_600), storeIdentifier: Self.ownStore))
        await setup.runs.wait(for: 4)
        #expect(try store.documents()[id] == nil)
    }

    /// On a local store the wake purges.
    @Test func onALocalStoreTheWakePurges() async throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let purgeTime = purgeStart.addingTimeInterval(37 * purgeDay)
        let clock = TestClock(purgeStart.addingTimeInterval(36 * purgeDay))
        let (setup, id) = try purgingSetup(store, mode: .noGate, clock: clock)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        #expect(setup.scheduler.scheduledWake == purgeTime)
        await setup.wake.waitForStarts(1)
        clock.advance(by: purgeDay)
        setup.wake.fire()
        await setup.runs.wait(for: 2)
        #expect(try store.documents()[id] == nil)
    }

    /// The app's factory reads its own store's identifier from the container, the one `StoreIdentifierTests` checks.
    @Test func theFactoryReadsItsOwnStoresIdentifier() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let (changes, _) = AsyncStream<Void>.makeStream()
        let scheduler = TrashPurgeScheduler.start(
            for: store.container, mode: .never, changes: changes, sightings: store.sightings)
        defer { scheduler.stop() }
        #expect(scheduler.storeIdentifier == ArchiveStore.storeIdentifier(of: store.container))
        #expect(scheduler.storeIdentifier != nil)
    }
}
