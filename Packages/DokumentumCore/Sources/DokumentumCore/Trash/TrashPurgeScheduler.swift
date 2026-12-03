import DokumentumKit
import Foundation
import SwiftData

extension TrashPurgeMode {
    /// The purge mode of a launch (pklnx/dokumentum-legacy#16, part 1b; plan §2, B1 and N4), from the launch's choice and the store that
    /// opened **together**; `nil` means no scheduler at all:
    ///
    /// | Launch | Mode |
    /// |---|---|
    /// | a test run, an in-memory store (any choice or opened store in memory), every `-UITest*` launch (`-UITestLocalStore` on disk included) | `nil`: no purge |
    /// | choice `.local`, opened `local` or `local fallback` | `.noGate` |
    /// | choice `.cloudKit`, opened `CloudKit` | `.importGate` |
    /// | choice `.cloudKit`, opened `local` or `local fallback` (the synced file without the mirroring) | `.never` |
    ///
    /// The `-UITest` check holds in every build: a Release build ignores those arguments otherwise, and a launch with
    /// one only loses its purge.
    public static func decide(
        choice: StoreChoice, opened: ArchiveStore.OpenedStore, arguments: [String], isRunningTests: Bool
    ) -> TrashPurgeMode? {
        if isRunningTests || arguments.contains(where: { $0.hasPrefix(uiTestArgumentPrefix) }) { return nil }
        switch (choice, opened) {
        case (.inMemory, _), (_, .inMemory), (_, .sampleData):
            return nil
        case (.local, .local), (.local, .localFallback):
            return .noGate
        case (.cloudKit, .cloudKit):
            return .importGate
        case (.cloudKit, .local), (.cloudKit, .localFallback), (.local, .cloudKit):
            return .never
        }
    }

    /// Every UI test launch argument starts with it.
    public static let uiTestArgumentPrefix = "-UITest"
}

/// Decides when the trash purge runs (pklnx/dokumentum-legacy#16, part 1b; plan §2), modelled on `RepairScheduler` and `ProcessingScheduler`:
/// - at launch (`start()`);
/// - after each debounced store change (`StoreChangeObserver`): a move to the trash, a restore, another device's
///   changes. The purge's own save is one too; the run it triggers finds nothing due and saves nothing;
/// - at the end of every CloudKit import **of its own store** (`CloudImportEvent.storeIdentifier`); a successful one
///   records its start, which the gate needs (`lastImportStart`). Imports of another store are ignored, so another
///   container in the process (the Debug `DebugSchemaInitializer`) never opens the gate;
/// - when a scene becomes active (`sceneBecameActive()`);
/// - one wake timer at the next purge time (`TrashPurgeReport.nextWake`; the sleep and the clock are injected). On a
///   CloudKit store the wake cannot purge, as the gate needs a later import: it only updates the sightings and the
///   next wake, and the purge follows the next import's end (N8).
///
/// At most one run at a time: a request during a run queues exactly one more run, however many arrive. No iOS
/// background task: when the app does not run, nothing needs purging. Created only when `TrashPurgeMode.decide`
/// returns a mode.
@MainActor
public final class TrashPurgeScheduler {
    /// Waits until the next purge time; `Task.sleep` in the app.
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    public let mode: TrashPurgeMode
    /// This store's identifier (`ArchiveStore.storeIdentifier(of:)`); `nil` keeps the gate shut.
    public let storeIdentifier: String?
    private let purger: any TrashPurging
    private let changes: AsyncStream<Void>
    private let importEvents: AsyncStream<CloudImportEvent>
    private let sleep: Sleep
    private let now: @Sendable () -> Date
    private var subscriptions: [Task<Void, Never>] = []
    private var running: Task<Void, Never>?
    private var wakeTimer: Task<Void, Never>?
    /// Set by `stop()`: no run starts, no queued run follows, and the run in flight arms no wake (review B, item 1).
    private var stopped = false

    /// The start of the latest successful import of this store in this app session: the gate's input.
    public private(set) var lastImportStart: Date?
    /// Whether a request arrived during the run that is going on, so one more run follows it.
    public private(set) var isQueued = false
    /// Whether a run is going on. For tests.
    public var isRunning: Bool { running != nil }
    /// How many runs ended. For tests.
    public private(set) var completedRuns = 0
    /// The purge time the wake timer waits for, if any. For tests and the Sync lab.
    public private(set) var scheduledWake: Date?
    /// The report of the last run that ended (`nil` before the first, or when it failed), as `RepairScheduler`'s. The
    /// Sync lab shows its counts (pklnx/dokumentum-legacy#31, part 2; case T-D), so it never takes over `didFinishRun`.
    public private(set) var lastReport: TrashPurgeReport?
    /// Called on the main actor after each run, with its report (`nil` if it failed). For tests.
    public var didFinishRun: (@MainActor (TrashPurgeReport?) -> Void)?
    /// Called on the main actor after each import event was handled (counted or ignored). For tests.
    public var didHandleImport: (@MainActor (CloudImportEvent) -> Void)?

    public init(
        purger: any TrashPurging, mode: TrashPurgeMode, storeIdentifier: String?, changes: AsyncStream<Void>,
        importEvents: AsyncStream<CloudImportEvent>, sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.purger = purger
        self.mode = mode
        self.storeIdentifier = storeIdentifier
        self.changes = changes
        self.importEvents = importEvents
        self.sleep = sleep
        self.now = now
    }

    /// The app's scheduler for `container` in `mode`, started. The store identifier is read here, after the
    /// container opened.
    /// - Parameters:
    ///   - changes: the app's debounced store changes (`StoreChangeObserver.changes()`).
    ///   - retention: `TrashRetention.standard`; Debug builds can pass `-TrashRetentionMinutes`.
    ///   - sightings: this device's sightings, in the standard defaults.
    public static func start(
        for container: ModelContainer, mode: TrashPurgeMode, changes: AsyncStream<Void>,
        retention: TrashRetention = .standard, sightings: TrashSightings = TrashSightings()
    ) -> TrashPurgeScheduler {
        let identifier = ArchiveStore.storeIdentifier(of: container)
        if mode == .importGate, identifier == nil {
            Log.store.error("Trash purge: no store identifier; the import gate stays shut")
        }
        let scheduler = TrashPurgeScheduler(
            purger: TrashPurger(container: container, sightings: sightings, retention: retention), mode: mode,
            storeIdentifier: identifier,
            changes: changes, importEvents: CloudImportEvents.stream())
        scheduler.start()
        return scheduler
    }

    /// Follows the triggers and starts the launch run. A second call does nothing.
    public func start() {
        guard subscriptions.isEmpty else { return }
        let changes = changes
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

    /// Stops following the triggers and the timer, for good: a run that is going on finishes, but it arms no wake, no
    /// queued run follows it, and no later request starts one.
    public func stop() {
        stopped = true
        isQueued = false
        for subscription in subscriptions { subscription.cancel() }
        subscriptions = []
        wakeTimer?.cancel()
        wakeTimer = nil
        scheduledWake = nil
    }

    /// A scene became active.
    public func sceneBecameActive() {
        requestRun()
    }

    /// Runs the purge now, or once more after the run that is going on.
    public func requestRun() {
        guard !stopped else { return }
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
            lastImportStart = max(lastImportStart ?? event.started, event.started)
        }
        requestRun()
    }

    private func drain() async {
        repeat {
            isQueued = false
            // An import start later than the clock was recorded while it ran fast: it is dropped, and the gate waits
            // for a fresh import (review A item 1, delta review).
            if let start = lastImportStart, start > now() { lastImportStart = nil }
            // Off the main actor, as the repair: the purge is an actor of its own.
            let (purger, mode, lastImportStart) = (purger, mode, lastImportStart)
            let report = await Task.detached { await purger.run(mode: mode, lastImportStart: lastImportStart) }.value
            completedRuns += 1
            lastReport = report
            // A failed run keeps the wake it had (review B, item 3).
            if let report { scheduleWake(report.nextWake) }
            didFinishRun?(report)
        } while isQueued && !stopped
        running = nil
    }

    /// One timer for the earliest purge time ahead; each run replaces it.
    private func scheduleWake(_ wake: Date?) {
        wakeTimer?.cancel()
        wakeTimer = nil
        guard !stopped else { return }
        scheduledWake = wake
        guard let wake else { return }
        let delay = max(0, wake.timeIntervalSince(now()))
        let sleep = sleep
        wakeTimer = Task { [weak self] in
            do {
                try await sleep(.seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.scheduledWake = nil
            self?.requestRun()
        }
    }
}
