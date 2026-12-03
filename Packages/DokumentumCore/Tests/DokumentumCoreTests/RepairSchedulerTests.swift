import CoreData
import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

/// When the repair runs: at launch, after debounced store changes, at the end of a CloudKit import of its own
/// store (injected: an `NSPersistentCloudKitContainer.Event` cannot be constructed), and never two runs at
/// once. Imports of another store are ignored, and without a store identifier all of them are.
@MainActor
struct RepairSchedulerTests {
    /// A runner that records its runs and, with a gate, holds each run at the gate until the test releases it.
    final class StubRunner: RepairRunning {
        let started = TestSignal()
        let finished = TestSignal()
        let gate: Checkpoint?
        private let importFlags = Mutex<[Bool]>([])
        private let gates = Mutex<[DedupeGate]>([])

        init(gate: Checkpoint? = nil) { self.gate = gate }

        var hasCompletedImportPerRun: [Bool] { importFlags.withLock { $0 } }
        /// The dedupe gate of each run, in order.
        var dedupeGates: [DedupeGate] { gates.withLock { $0 } }

        func run(hasCompletedImport: Bool, dedupe: DedupeGate) async -> RepairReport? {
            gates.withLock { $0.append(dedupe) }
            let number = importFlags.withLock {
                $0.append(hasCompletedImport)
                return $0.count
            }
            started.fire()
            if let gate { await gate.pass() }
            finished.fire()
            // Each run's report carries its number, so a test can tell which one the scheduler kept.
            var report = RepairReport()
            report.counts.tombstones = number
            return report
        }
    }

    static let ownStore = "store-A"

    private struct Setup {
        let scheduler: RepairScheduler
        /// Fires when the scheduler has finished a run (after the runner returned).
        let runs: TestSignal
        /// Fires when the scheduler has handled an import event, counted or ignored.
        let handled: TestSignal
        let debounce: ManualDebounce
        let center: NotificationCenter
        let container: ModelContainer
        let observer: StoreChangeObserver
        let imports: AsyncStream<CloudImportEvent>.Continuation
    }

    private func makeScheduler(
        runner: any RepairRunning, container: ModelContainer? = nil, storeIdentifier: String? = ownStore,
        dedupe: DedupeLaunch = .none, now: @escaping @Sendable () -> Date = { Date() }
    ) throws -> Setup {
        let container = try container ?? TestSupport.makeContainer()
        let center = NotificationCenter()
        let debounce = ManualDebounce()
        let observer = StoreChangeObserver(container: container, center: center, sleep: debounce.sleep)
        let (events, imports) = AsyncStream<CloudImportEvent>.makeStream()
        let scheduler = RepairScheduler(
            runner: runner, observer: observer, storeIdentifier: storeIdentifier, importEvents: events, dedupe: dedupe,
            now: now)
        let runs = TestSignal()
        scheduler.didFinishRun = { _ in runs.fire() }
        let handled = TestSignal()
        scheduler.didHandleImport = { _ in handled.fire() }
        return Setup(
            scheduler: scheduler, runs: runs, handled: handled, debounce: debounce, center: center,
            container: container, observer: observer, imports: imports)
    }

    @Test func itRunsOnceAtLaunch() async throws {
        let runner = StubRunner()
        let setup = try makeScheduler(runner: runner)
        defer { setup.scheduler.stop() }

        setup.scheduler.start()
        setup.scheduler.start()
        #expect(setup.scheduler.lastReport == nil)
        await setup.runs.wait(for: 1)
        #expect(setup.scheduler.completedRuns == 1)
        #expect(runner.started.count == 1, "a second start() does not run again")
        #expect(runner.hasCompletedImportPerRun == [false])
        // The Sync lab shows the last report's counts (pklnx/dokumentum-legacy#31, part 2).
        #expect(setup.scheduler.lastReport?.counts.tombstones == 1)
    }

    /// Requests during a run queue exactly one more run, however many arrive.
    @Test func overlappingRequestsQueueOneMoreRun() async throws {
        let gate = Checkpoint()
        defer { gate.release() }
        let runner = StubRunner(gate: gate)
        let setup = try makeScheduler(runner: runner)
        defer { setup.scheduler.stop() }

        let queuedAtEnd = Mutex<[Bool]>([])
        let scheduler = setup.scheduler
        scheduler.didFinishRun = { _ in
            queuedAtEnd.withLock { $0.append(scheduler.isQueued) }
            setup.runs.fire()
        }

        scheduler.start()
        await gate.reached()
        for _ in 0..<5 { scheduler.requestRun() }
        #expect(runner.started.count == 1, "no second run while the first is going on")
        gate.release()
        await setup.runs.wait(for: 2)
        #expect(runner.started.count == 2)
        #expect(queuedAtEnd.withLock { $0 } == [true, false], "five requests queued one run, and only one")
        #expect(scheduler.lastReport?.counts.tombstones == 2, "the last report is the second run's")
    }

    /// The end of an import restarts the debounce; when it is over, a run follows. A successful import is
    /// recorded for the revive rule.
    @Test func anImportEndTriggersARun() async throws {
        let runner = StubRunner()
        let setup = try makeScheduler(runner: runner)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await runner.finished.wait(for: 1)

        setup.imports.yield(CloudImportEvent(succeeded: false, storeIdentifier: Self.ownStore))
        await setup.debounce.waitForStarts(1)
        #expect(!setup.scheduler.hasCompletedImport, "a failed import is no completed import")
        setup.imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: Self.ownStore))
        await setup.debounce.waitForStarts(2)
        #expect(runner.started.count == 1, "still in the quiet period")
        setup.debounce.fire()
        await runner.finished.wait(for: 2)
        #expect(setup.scheduler.hasCompletedImport)
        #expect(runner.hasCompletedImportPerRun == [false, true])
    }

    /// The end of an import of another store is ignored: no flag for the revive rule, no signal to the shared
    /// observer, no run; this store's import still counts. Counter-proofs: remove the identifier guard (the
    /// other store's import counts), or place it after the flag is set (only the signal is filtered).
    @Test func onlyItsOwnStoresImportsCountAndOnlyTheySignalTheObserver() async throws {
        let runner = StubRunner()
        let setup = try makeScheduler(runner: runner)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)

        setup.imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: "store-B"))
        await setup.handled.wait(for: 1)
        #expect(!setup.scheduler.hasCompletedImport, "another store's import is no completed import of this store")
        #expect(setup.observer.receivedSignals == 0, "another store's import restarted the debounce")
        #expect(setup.debounce.started == 0, "another store's import began a debounce")
        #expect(runner.started.count == 1, "another store's import ran something")

        setup.imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: Self.ownStore))
        await setup.handled.wait(for: 2)
        await setup.debounce.waitForStarts(1)
        #expect(setup.scheduler.hasCompletedImport, "this store's import still counts")
        setup.debounce.fire()
        await runner.finished.wait(for: 2)
        #expect(runner.hasCompletedImportPerRun == [false, true])
    }

    /// Without a store identifier (none could be read) no import counts: the launch run still happens, the
    /// revive rule waits. Counter-proof: treat a missing identifier as accept-all, and this import counts.
    @Test func withoutAStoreIdentifierNoImportCounts() async throws {
        let runner = StubRunner()
        let setup = try makeScheduler(runner: runner, storeIdentifier: nil)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        #expect(runner.started.count == 1, "the launch run still happens")

        setup.imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: Self.ownStore))
        await setup.handled.wait(for: 1)
        #expect(!setup.scheduler.hasCompletedImport, "without an identifier no import counts")
        #expect(setup.observer.receivedSignals == 0, "without an identifier no import signals the observer")
        #expect(setup.debounce.started == 0)
        #expect(runner.started.count == 1, "no run follows")
    }

    @Test func aStoreChangeTriggersARunAfterTheDebounce() async throws {
        let runner = StubRunner()
        let setup = try makeScheduler(runner: runner)
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await runner.finished.wait(for: 1)

        setup.center.post(name: ModelContext.didSave, object: setup.container.mainContext)
        await setup.debounce.waitForStarts(1)
        #expect(runner.started.count == 1)
        setup.debounce.fire()
        await runner.finished.wait(for: 2)
    }

    /// `stop()` ends the scheduler's subscriptions: the import stream is let go, and a store change no longer
    /// reaches the observer.
    @Test func stopEndsTheSubscriptions() async throws {
        let runner = StubRunner()
        let container = try TestSupport.makeContainer()
        let center = NotificationCenter()
        let debounce = ManualDebounce()
        let observer = StoreChangeObserver(container: container, center: center, sleep: debounce.sleep)
        let (events, imports) = AsyncStream<CloudImportEvent>.makeStream()
        let released = TestSignal()
        imports.onTermination = { _ in released.fire() }
        let scheduler = RepairScheduler(
            runner: runner, observer: observer, storeIdentifier: Self.ownStore, importEvents: events, dedupe: .none)
        let runs = TestSignal()
        scheduler.didFinishRun = { _ in runs.fire() }
        scheduler.start()
        await runs.wait(for: 1)

        scheduler.stop()
        await released.wait(for: 1, "the import stream was not let go")
        center.post(name: ModelContext.didSave, object: container.mainContext)
        // The observer's handler hops to the main actor; let the jobs it queued run.
        for _ in 0..<3 { await Task { @MainActor in }.value }
        #expect(observer.receivedSignals == 0, "a store change after stop() still reached the observer")
    }

    /// With the real runner on a store: the launch run repairs off the main thread, its own save is a store
    /// change, and the run that follows plans nothing and saves nothing, so the chain of runs ends there.
    @Test func theRepairsOwnSaveEndsAfterOneMoreRun() async throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        // The seed's own remote change notification is awaited first, so it cannot arrive during the runs.
        let storeURL = try #require(store.container.configurations.first?.url)
        let seeded = TestSignal()
        let token = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange, object: nil, queue: nil
        ) {
            notification in
            if StoreChangeObserver.isSameStore(
                notification.userInfo?[StoreChangeObserver.storeURLKey] as? URL, storeURL)
            {
                seeded.fire()
            }
        }
        try store.seed(RepairSnapshot(metadata: [tag(1, "A", parent: 2), tag(2, "B", parent: 1)]))
        await seeded.wait(for: 1)
        NotificationCenter.default.removeObserver(token)
        let debounce = ManualDebounce()
        let observer = StoreChangeObserver(container: store.container, sleep: debounce.sleep)
        let (events, _) = AsyncStream<CloudImportEvent>.makeStream()
        let onMainThread = Mutex<[Bool]>([])
        let runner = RepairRunner(
            modelContainer: store.container,
            clock: {
                onMainThread.withLock { $0.append(pthread_main_np() != 0) }
                return repairTime
            }, sightings: nil)
        let scheduler = RepairScheduler(
            runner: runner, observer: observer, storeIdentifier: Self.ownStore, importEvents: events, dedupe: .none)
        defer { scheduler.stop() }
        let runs = TestSignal()
        let saves = Mutex<[Int]>([])
        scheduler.didFinishRun = { report in
            saves.withLock { $0.append(report?.saves ?? -1) }
            runs.fire()
        }

        scheduler.start()
        await runs.wait(for: 1)
        // The run's one save is seen twice: `didSave` and the store's remote change notification.
        await debounce.waitForStarts(2, "the repair's save was not seen")
        #expect(try store.full().record(1)?.parentInstanceID == nil)
        debounce.fire()
        await runs.wait(for: 2)
        #expect(saves.withLock { $0 } == [1, 0], "the second run did not save")
        #expect(observer.receivedSignals == 2, "nothing signalled after the second run")
        #expect(!debounce.isWaiting, "no further run is pending")
        #expect(onMainThread.withLock { $0 } == [false, false], "the repair ran on the main thread")
    }

    // MARK: The dedupe's gate (pklnx/dokumentum-legacy#363)

    nonisolated static let importBase = Date(timeIntervalSinceReferenceDate: 800_000_000)
    nonisolated static let cloudKitLaunch = DedupeLaunch(
        decided: .importGate, settle: 600, cloudKitAllowed: true, holdsRelink: false)

    /// Sends a successful import of this store that started at `start`, and waits for the run its end triggers.
    private func importEnds(at start: Date, _ setup: Setup, succeeded: Bool = true, store: String = ownStore) async {
        let handled = setup.handled.count
        setup.imports.yield(CloudImportEvent(succeeded: succeeded, started: start, storeIdentifier: store))
        await setup.handled.wait(for: handled + 1)
    }

    /// Every run gets the gate of the launch with the latest start of a successful import of its own store, by the
    /// purge's rule: a later start replaces an earlier one, an earlier one that ends later does not move it back, and a
    /// failed import or one of another store counts for nothing. *Counter-proofs:* keeping the first start fails the
    /// second run; taking each start as it comes fails the third.
    @Test func theGateCarriesTheLatestImportStartOfItsOwnStore() async throws {
        let runner = StubRunner()
        let setup = try makeScheduler(
            runner: runner, dedupe: Self.cloudKitLaunch, now: { Self.importBase.addingTimeInterval(86_400) })
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)
        #expect(runner.dedupeGates == [Self.cloudKitLaunch.gate(lastImportStart: nil)])

        let (early, late, between) = (
            Self.importBase, Self.importBase.addingTimeInterval(600), Self.importBase.addingTimeInterval(300)
        )
        for (number, start) in [early, late, between].enumerated() {
            await importEnds(at: start, setup)
            await setup.debounce.waitForStarts(number + 1)
            setup.debounce.fire()
            await setup.runs.wait(for: number + 2)
        }
        await importEnds(at: Self.importBase.addingTimeInterval(900), setup, succeeded: false)
        await importEnds(at: Self.importBase.addingTimeInterval(900), setup, store: "store-B")
        #expect(setup.scheduler.lastImportStart == late, "a failed import or another store's moved the start")
        #expect(runner.dedupeGates.map(\.lastImportStart) == [nil, early, late, late])
        #expect(runner.dedupeGates.allSatisfy { $0.mode == .importGate && $0.settle == 600 && $0.cloudKitAllowed })
        #expect(setup.scheduler.lastGate == Self.cloudKitLaunch.gate(lastImportStart: late))
    }

    /// An import start later than the clock (recorded while it ran fast) is dropped before the next run, which gets no
    /// start; a fresh import counts again. *Counter-proof:* without the reset the second run gets the start ahead of the
    /// clock.
    @Test func anImportStartAheadOfTheClockIsDropped() async throws {
        let clock = Mutex(Self.importBase)
        let runner = StubRunner()
        let setup = try makeScheduler(
            runner: runner, dedupe: Self.cloudKitLaunch, now: { clock.withLock { $0 } })
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await setup.runs.wait(for: 1)

        await importEnds(at: Self.importBase.addingTimeInterval(3_600), setup)
        await setup.debounce.waitForStarts(1)
        setup.debounce.fire()
        await setup.runs.wait(for: 2)
        #expect(runner.dedupeGates.map(\.lastImportStart) == [nil, nil], "a start ahead of the clock reached the gate")
        #expect(setup.scheduler.lastImportStart == nil)

        let real = Self.importBase.addingTimeInterval(-60)
        await importEnds(at: real, setup)
        await setup.debounce.waitForStarts(2)
        setup.debounce.fire()
        await setup.runs.wait(for: 3)
        #expect(runner.dedupeGates.map(\.lastImportStart) == [nil, nil, real], "a fresh import counts")
    }

    /// The order within a run (plan rev 4 on #38, 1.1): the gate is built before the run reads the store. An import
    /// that ends while the run is under way (held at the stub's checkpoint, where the real runner reads) does not reach
    /// that run's gate; its end queues the next run, in the same drain, which has it. *Counter-proof:* building the gate
    /// once per drain gives the queued run no start. That the running run's gate cannot change is the hand-over's type:
    /// `RepairRunning` takes the gate as a value.
    @Test func anImportThatEndsDuringTheReadDoesNotReleaseInThatRun() async throws {
        let checkpoint = Checkpoint()
        defer { checkpoint.release() }
        let runner = StubRunner(gate: checkpoint)
        let setup = try makeScheduler(
            runner: runner, dedupe: Self.cloudKitLaunch, now: { Self.importBase.addingTimeInterval(86_400) })
        defer { setup.scheduler.stop() }
        setup.scheduler.start()
        await checkpoint.reached()

        await importEnds(at: Self.importBase, setup)
        #expect(setup.scheduler.lastImportStart == Self.importBase)
        await setup.debounce.waitForStarts(1)
        setup.debounce.fire()
        // The request reaches the scheduler through the observer's stream; `isQueued` has no signal of its own.
        #expect(try await TestSupport.waitUntil("the import's end queued no run") { setup.scheduler.isQueued })
        checkpoint.release()
        await setup.runs.wait(for: 2)
        #expect(runner.dedupeGates.map(\.lastImportStart) == [nil, Self.importBase])
    }

    /// With the real runner and a local store's launch (`.noGate`): the run that dedupes saves once, its save is a
    /// store change, and the one run that follows applies nothing and saves nothing (I7), so the chain ends there.
    /// *Counter-proof:* applying only a group's first delete per run (not all or none) makes the second run save too.
    @Test func aRunThatDedupesTriggersExactlyOneMoreRunWhichSavesNothing() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        let storeURL = try #require(store.container.configurations.first?.url)
        let seeded = TestSignal()
        let token = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange, object: nil, queue: nil
        ) { notification in
            if StoreChangeObserver.isSameStore(
                notification.userInfo?[StoreChangeObserver.storeURLKey] as? URL, storeURL)
            {
                seeded.fire()
            }
        }
        try store.insert(
            [DedupeSpec("K", token: 1), DedupeSpec("L1", token: 2), DedupeSpec("L2", token: 3)], inOneSave: true)
        await seeded.wait(for: 1)
        NotificationCenter.default.removeObserver(token)
        let debounce = ManualDebounce()
        let observer = StoreChangeObserver(container: store.container, sleep: debounce.sleep)
        let (events, _) = AsyncStream<CloudImportEvent>.makeStream()
        let scheduler = RepairScheduler(
            runner: RepairRunner(modelContainer: store.container, clock: { dedupeTime }, sightings: nil),
            observer: observer,
            storeIdentifier: Self.ownStore, importEvents: events,
            dedupe: DedupeLaunch(
                decided: .noGate, settle: DedupeGate.standardSettle, cloudKitAllowed: false, holdsRelink: false))
        defer { scheduler.stop() }
        let runs = TestSignal()
        let results = Mutex<[(saves: Int, deleted: Int)]>([])
        scheduler.didFinishRun = { report in
            results.withLock { $0.append((report?.saves ?? -1, report?.dedupe.applied.count ?? -1)) }
            runs.fire()
        }

        scheduler.start()
        await runs.wait(for: 1)
        await debounce.waitForStarts(2, "the dedupe's save was not seen")
        #expect(try store.keys().count == 1)
        debounce.fire()
        await runs.wait(for: 2)
        #expect(results.withLock { $0.map(\.saves) } == [1, 0], "the second run saved")
        #expect(results.withLock { $0.map(\.deleted) } == [2, 0])
        #expect(observer.receivedSignals == 2, "something signalled after the second run")
        #expect(!debounce.isWaiting, "a further run is pending")
    }

    /// The app's factory reads its own store's identifier from the container, as the purge's does; the value
    /// itself is `StoreIdentifierTests`' subject. The launch run is awaited before `stop()`, which does not
    /// stop a run in flight.
    @Test func theFactoryReadsItsOwnStoresIdentifier() async throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        let scheduler = RepairScheduler.start(for: store.container, dedupe: .none)
        // Set before the first await: the drain task runs on the main actor, which this test holds until it
        // suspends, so the launch run cannot end unseen.
        let runs = TestSignal()
        scheduler.didFinishRun = { _ in runs.fire() }
        await runs.wait(for: 1)
        scheduler.stop()
        #expect(scheduler.storeIdentifier == ArchiveStore.storeIdentifier(of: store.container))
        #expect(scheduler.storeIdentifier != nil)
    }

    /// T5 (pklnx/dokumentum-legacy#416): the app's path hands the hold to the runner. A Release launch of a CloudKit choice whose store opened
    /// locally, through the factory, gives its run a gate with `holdsRelink`. *Counter-proof:* `DedupeLaunch.gate`
    /// dropping the field fails it.
    @Test func theFactoryHandsTheHoldOfACloudKitChoiceOpenedLocallyToTheRun() async throws {
        let store = try TemporaryStore()
        let suite = TestDefaultsSuite(topic: "DedupeSightings")
        defer {
            store.remove()
            suite.remove()
        }
        let launch = DedupeLaunch.release(
            choice: .cloudKit, opened: .local, arguments: ["Dokumentum"], isRunningTests: false)
        let scheduler = RepairScheduler.start(for: store.container, dedupe: launch, sightingsSuite: suite.name)
        // Set before the first await, as in `theFactoryReadsItsOwnStoresIdentifier`.
        let runs = TestSignal()
        scheduler.didFinishRun = { _ in runs.fire() }
        await runs.wait(for: 1)
        scheduler.stop()
        #expect(scheduler.lastGate?.holdsRelink == true)
        #expect(scheduler.lastGate?.mode == .never)
    }

    /// The app's path of the dedupe's sightings (pklnx/dokumentum-legacy#363, N1 of the reviews of pklnx/dokumentum-legacy#384), through the factory and the real
    /// runner on a store on disk: a launch with a mode (a CloudKit launch with the switch off, as every Release build
    /// today) stores the planned group's sighting under the store's own identifier (`ArchiveStore.storeIdentifier(of:)`);
    /// `DedupeLaunch.none` plans the same group and stores nothing. *Counter-proofs:* `start` handing the runner no
    /// sightings, and `RepairRunner.run` passing `nil`, fail the launch with a mode; building the sightings when
    /// `keepsSightings` is false fails `.none`.
    @Test(arguments: [true, false])
    func theFactoryKeepsSightingsOnlyForALaunchWithAMode(withMode: Bool) async throws {
        let store = try DedupeStoreFixture()
        let suite = TestDefaultsSuite(topic: "DedupeSightings")
        defer {
            store.remove()
            suite.remove()
        }
        let id = UUID()
        try store.insert([DedupeSpec("K", token: 1), DedupeSpec("L", token: 2)], id: id)
        let identifier = try #require(ArchiveStore.storeIdentifier(of: store.container))
        let launch =
            withMode
            ? DedupeLaunch(
                decided: .importGate, settle: DedupeGate.standardSettle, cloudKitAllowed: false, holdsRelink: false)
            : .none

        let scheduler = RepairScheduler.start(for: store.container, dedupe: launch, sightingsSuite: suite.name)
        // Set before the first await, as in `theFactoryReadsItsOwnStoresIdentifier`.
        let runs = TestSignal()
        scheduler.didFinishRun = { _ in runs.fire() }
        await runs.wait(for: 1)
        scheduler.stop()

        let report = try #require(scheduler.lastReport)
        #expect(report.dedupe.ran, "pass 6 did not plan, so the sightings say nothing")
        #expect(report.dedupe.counts.settling == 1)
        #expect(report.dedupe.applied.isEmpty)
        let stored = DedupeSightings(defaultsSuite: suite.name, storeIdentifier: identifier)
        if withMode {
            #expect(stored.stored.storeIdentifier == identifier)
            #expect(Set(stored.all.keys) == [id], "the launch's run stored no sighting of its store")
        } else {
            #expect(
                UserDefaults(suiteName: suite.name)?.object(forKey: DedupeSightings.defaultsKey) == nil,
                "a launch with no mode wrote sightings")
        }
    }
}

/// The import filter: only an import that has ended counts (review B of pklnx/dokumentum-legacy#56).
struct CloudImportEventsTests {
    @Test func onlyAnEndedImportCounts() {
        let now = Date()
        #expect(
            CloudImportEvents.importEnd(type: .import, endDate: now, succeeded: true)
                == CloudImportEvent(succeeded: true))
        #expect(
            CloudImportEvents.importEnd(type: .import, endDate: now, succeeded: false)
                == CloudImportEvent(succeeded: false))
        #expect(CloudImportEvents.importEnd(type: .import, endDate: nil, succeeded: false) == nil, "still running")
        #expect(CloudImportEvents.importEnd(type: .export, endDate: now, succeeded: true) == nil)
        #expect(CloudImportEvents.importEnd(type: .setup, endDate: now, succeeded: true) == nil)
    }

    @Test func aNotificationWithoutAnEventIsIgnored() {
        let notification = Notification(name: NSPersistentCloudKitContainer.eventChangedNotification)
        #expect(CloudImportEvents.importEnd(of: notification) == nil)
    }
}
