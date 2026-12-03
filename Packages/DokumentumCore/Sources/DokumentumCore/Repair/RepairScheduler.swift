import Foundation
import SwiftData

/// Something that runs the repair once; `RepairRunner` in the app, a stub in tests.
///
/// The dedupe's gate is part of the requirement, and **no protocol extension gives it a default**: in 3b's first
/// attempt a default sent every run of the app to `.never` without anyone seeing it (pklnx/dokumentum-legacy#380). Every runner and every stub
/// takes the gate the scheduler built.
public protocol RepairRunning: Sendable {
    func run(hasCompletedImport: Bool, dedupe: DedupeGate) async -> RepairReport?
}

/// Decides when the repair runs (plan of pklnx/dokumentum-legacy#2, part 3, "Triggers"):
/// - once at launch, after the container opened (`start()`);
/// - after each debounced store change (`StoreChangeObserver`); the repair's own save is one too, and the run
///   it triggers plans nothing and saves nothing (I7);
/// - at the end of every CloudKit import **of its own store** (`CloudImportEvent.storeIdentifier`), which
///   restarts the debounce, as the predecessor's `TagCycleRepair` did. A successful one is recorded in
///   `hasCompletedImport`, which the revive rule needs (pass 5), and its start in `lastImportStart`, which the
///   dedupe's gate needs (pklnx/dokumentum-legacy#363), by the trash purge's rule (`TrashPurgeScheduler`): the latest start of a successful
///   import, dropped when it lies after the clock. An import of another store is ignored, so another container in the
///   process (the Debug `DebugSchemaInitializer`) never sets the flag or the start.
///
/// **The dedupe's gate** (pass 6; plan rev 4 on #38, 1.1): each run gets a `DedupeGate` from the launch's
/// `DedupeLaunch` and `lastImportStart`, built **before** the run starts and so before it reads the store. An import
/// that ends while the run reads releases nothing in that run; its end queues the next run, which has it.
///
/// At most one run at a time: a request during a run queues exactly one more run, however many arrive.
@MainActor
public final class RepairScheduler {
    private let runner: any RepairRunning
    private let observer: StoreChangeObserver
    private let importEvents: AsyncStream<CloudImportEvent>
    private var subscriptions: [Task<Void, Never>] = []
    private var running: Task<Void, Never>?

    /// This store's identifier (`ArchiveStore.storeIdentifier(of:)`); imports of another store are ignored.
    /// `nil` (none could be read) ignores every import, as for the trash purge's gate.
    public let storeIdentifier: String?

    /// Whether a CloudKit import of this store completed successfully in this app session.
    public private(set) var hasCompletedImport = false
    /// The dedupe's settings of this launch (pklnx/dokumentum-legacy#363).
    public let dedupe: DedupeLaunch
    /// The start of the latest successful import of this store in this app session: the dedupe gate's input. Kept as
    /// `TrashPurgeScheduler.lastImportStart` is: the latest start, never an earlier one, and dropped before a run when it
    /// lies after the clock (recorded while the clock ran fast).
    public private(set) var lastImportStart: Date?
    /// The gate the last run got. For tests and the Sync lab.
    public private(set) var lastGate: DedupeGate?
    /// Whether a request arrived during the run that is going on, so one more run follows it.
    public private(set) var isQueued = false
    /// How many runs ended. For tests.
    public private(set) var completedRuns = 0
    /// The report of the last run that ended (`nil` before the first, or when it failed). The Sync lab shows its
    /// counts.
    public private(set) var lastReport: RepairReport?
    /// Called on the main actor after each run, with its report (`nil` if it failed). For tests, which wait for
    /// it instead of polling.
    public var didFinishRun: (@MainActor (RepairReport?) -> Void)?
    /// Called on the main actor after each import event was handled (counted or ignored). For tests.
    public var didHandleImport: (@MainActor (CloudImportEvent) -> Void)?

    private let now: @Sendable () -> Date

    /// - Parameters:
    ///   - dedupe: the launch's dedupe settings; no default, so no caller gets `.never` without saying so.
    ///   - now: the clock that drops an import start ahead of it.
    public init(
        runner: any RepairRunning,
        observer: StoreChangeObserver,
        storeIdentifier: String?,
        importEvents: AsyncStream<CloudImportEvent>,
        dedupe: DedupeLaunch,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.runner = runner
        self.observer = observer
        self.storeIdentifier = storeIdentifier
        self.importEvents = importEvents
        self.dedupe = dedupe
        self.now = now
    }

    /// The app's scheduler for `container`, started: the repair in the background, the debounced store
    /// changes, and the CloudKit import events. The store identifier is read here, after the container
    /// opened; without one no import counts, so the revive rule waits. Only for stores on disk; test stores
    /// never start one, except in tests that do so on purpose.
    ///
    /// - Parameters:
    ///   - observer: the app's shared store observer, which the library follows too; the end of a CloudKit import
    ///     restarts its debounce, so the library reads what the import brought. A new one by default.
    ///   - dedupe: the launch's dedupe settings (`DedupeLaunch`, from `TrashPurgeMode.decide`).
    ///   - sightingsSuite: the defaults suite of the dedupe's sightings; `nil` is the standard defaults. A launch whose
    ///     `dedupe` keeps no sightings writes none.
    public static func start(
        for container: ModelContainer, observer: StoreChangeObserver? = nil, dedupe: DedupeLaunch,
        sightingsSuite: String? = nil
    ) -> RepairScheduler {
        let identifier = ArchiveStore.storeIdentifier(of: container)
        if identifier == nil {
            Log.repair.notice("Repair: no store identifier; no import counts, the revive rule waits")
        }
        let sightings =
            dedupe.keepsSightings ? DedupeSightings(defaultsSuite: sightingsSuite, storeIdentifier: identifier) : nil
        let scheduler = RepairScheduler(
            runner: RepairRunner(modelContainer: container, sightings: sightings),
            observer: observer ?? StoreChangeObserver(container: container),
            storeIdentifier: identifier,
            importEvents: CloudImportEvents.stream(),
            dedupe: dedupe)
        scheduler.start()
        return scheduler
    }

    /// Follows the triggers and starts the launch run. A second call does nothing.
    public func start() {
        guard subscriptions.isEmpty else { return }
        let changes = observer.changes()
        let events = importEvents
        subscriptions.append(
            Task { [weak self] in
                for await _ in changes { self?.requestRun() }
            })
        subscriptions.append(
            Task { [weak self] in
                for await event in events { self?.importEnded(event) }
            })
        requestRun()
    }

    /// Stops following the triggers; a run that is going on finishes.
    public func stop() {
        for subscription in subscriptions { subscription.cancel() }
        subscriptions = []
        observer.stop()
    }

    /// Runs the repair now, or once more after the run that is going on.
    public func requestRun() {
        guard running == nil else {
            isQueued = true
            return
        }
        running = Task { [weak self] in await self?.drain() }
    }

    private func importEnded(_ event: CloudImportEvent) {
        defer { didHandleImport?(event) }
        guard let storeIdentifier, event.storeIdentifier == storeIdentifier else { return }
        if event.succeeded {
            hasCompletedImport = true
            lastImportStart = max(lastImportStart ?? event.started, event.started)
        }
        observer.signal()
    }

    private func drain() async {
        repeat {
            isQueued = false
            // An import start later than the clock was recorded while it ran fast: it is dropped, and the gate waits
            // for a fresh import (the purge's rule).
            if let start = lastImportStart, start > now() { lastImportStart = nil }
            // The gate is built here, before the run reads the store: an import that ends during the read is handled
            // on the main actor meanwhile and reaches only the next run (plan rev 4, 1.1).
            let gate = dedupe.gate(lastImportStart: lastImportStart)
            lastGate = gate
            // Off the main actor: a model actor's default executor runs a job on the thread that enqueues it, so
            // a call from here would run the whole repair on the main thread (measured on pklnx/dokumentum-legacy#56).
            let (runner, flag) = (runner, hasCompletedImport)
            let report = await Task.detached { await runner.run(hasCompletedImport: flag, dedupe: gate) }.value
            completedRuns += 1
            lastReport = report
            didFinishRun?(report)
        } while isQueued
        running = nil
    }
}
