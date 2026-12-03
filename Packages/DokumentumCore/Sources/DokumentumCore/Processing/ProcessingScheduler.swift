import DokumentumKit
import Foundation
import SwiftData

/// Decides when the processing queue runs (plan of pklnx/dokumentum-legacy#4, part 5):
/// - at launch (`start()`);
/// - after each import: a save of the app's container that inserts a `Document` (`documentInsertions`), whichever
///   context saved it (the importer of any window, the share queue);
/// - on `scenePhase == .active` (`ProcessingLifecycle` calls `resume()`);
/// - after each debounced store change (`StoreChangeObserver`, pklnx/dokumentum-legacy#56): edits, a restore from the trash, a text record
///   that arrived, another device's changes. The queue's own saves are store changes too; the run they trigger
///   finds nothing to write, so the chain ends there;
/// - at the next expiry of another device's claim or the end of a backoff that a run waited for, while the app runs
///   (`ProcessingReport.nextWake`; the sleep is injected, so tests end it with `ManualDebounce`);
/// - on each change of the classifier's availability (`DocumentClassifying.availabilityChanges()`, #1 T17): a model
///   that becomes ready classifies the documents that waited for it, one that becomes unavailable finishes them;
/// - on `resume()`.
///
/// At most one run at a time: a request during a run queues exactly one more run, however many arrive (pklnx/dokumentum-legacy#56's
/// `RepairScheduler`). Only for stores on disk (`StoreChoice.isOnDisk`): the app's in-memory stores of tests and
/// UI tests never start one.
///
/// **Pause and resume (pklnx/dokumentum-legacy#97 point 4).** `pause()` interrupts the run that is going on (`ProcessingRunning.interruptNow`,
/// which gives the attempt back synchronously) and cancels it, and no run starts until `resume()`, which starts one.
/// The app pauses when the scene goes to the background on iOS and when the Mac app quits, and resumes on
/// `scenePhase == .active` (`ProcessingLifecycle`).
///
/// **The hold (pklnx/dokumentum-legacy#31, T14; the Sync lab's "Hold processing on this device", Debug builds).** A flag of its own, apart
/// from the pause: a run starts only when neither is set. `hold()` interrupts a running run as `pause()` does;
/// `releaseHold()` clears only the hold and `resume()` only the pause, so a scene activation or a background task
/// (which call `resume()`) never ends a hold, and a background pause during a hold is neither lost nor kept too long.
/// The hold writes nothing and lives in memory: it ends with the process.
///
/// **App Nap (pklnx/dokumentum-legacy#130).** Each drain (a run and the runs queued during it) holds one activity (`ProcessingActivityHolding`,
/// `SystemProcessingActivity` on the Mac), from its start until it ends, also when `pause()` ended it. The wake timer
/// between runs holds none.
@MainActor
public final class ProcessingScheduler {
    /// Waits until a claim expires or a backoff ends; `Task.sleep` in the app.
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    private let runner: any ProcessingRunning
    private let observer: StoreChangeObserver
    private let insertions: AsyncStream<Void>
    private let availabilityChanges: AsyncStream<ClassifierAvailability>?
    private let sleep: Sleep
    private let now: @Sendable () -> Date
    private let activity: any ProcessingActivityHolding
    private var subscriptions: [Task<Void, Never>] = []
    private var running: Task<Void, Never>?
    private var wakeTimer: Task<Void, Never>?

    /// Whether a request arrived during the run that is going on, so one more run follows it.
    public private(set) var isQueued = false
    /// Whether `pause()` holds the runs until `resume()`.
    public private(set) var isPaused = false
    /// Whether `hold()` holds the runs until `releaseHold()` (the Sync lab, pklnx/dokumentum-legacy#31 T14). Apart from `isPaused`.
    public private(set) var isHeld = false
    /// The report of the last run that ended, if any (the Sync lab shows it).
    public private(set) var lastReport: ProcessingReport?
    /// Whether a run is going on. For tests.
    public var isRunning: Bool { running != nil }
    /// How many runs ended. For tests.
    public private(set) var completedRuns = 0
    /// The claim expiry or backoff end the scheduler waits for, if any. For tests.
    public private(set) var scheduledWake: Date?
    /// Called on the main actor after each run, with its report. For tests, which wait for it instead of polling.
    public var didFinishRun: (@MainActor (ProcessingReport) -> Void)?
    /// Called on the main actor at each `requestRun()`, whatever its trigger. For tests, which wait for a trigger
    /// to be handled instead of polling.
    public var didRequestRun: (@MainActor () -> Void)?
    /// Called on the main actor when the runs end and none follows: no run queued, not paused and not held (a run
    /// ended by `pause()` or `hold()` is not drained). The app's background tasks (`BackgroundProcessing`, plan of pklnx/dokumentum-legacy#6, part 5) complete
    /// on it; a timer for the next claim expiry or backoff end may still be set.
    public var didDrain: (@MainActor () -> Void)?

    /// - Parameter availabilityChanges: the classifier's availability changes (#1, T17); each requests a run.
    public init(
        runner: any ProcessingRunning, observer: StoreChangeObserver, insertions: AsyncStream<Void>,
        availabilityChanges: AsyncStream<ClassifierAvailability>? = nil,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }, now: @escaping @Sendable () -> Date = { Date() },
        activity: any ProcessingActivityHolding = NoProcessingActivity()
    ) {
        self.runner = runner
        self.observer = observer
        self.insertions = insertions
        self.availabilityChanges = availabilityChanges
        self.sleep = sleep
        self.now = now
        self.activity = activity
    }

    /// The app's scheduler for a store on disk, started.
    /// - Parameters:
    ///   - observer: the app's shared store observer (the repair and the library follow it too).
    ///   - deviceID: this device's `processingDeviceID`.
    ///   - takeoverInterval: 6 hours; Debug builds can pass `-ProcessingTakeoverSeconds` (M4).
    ///   - classifier: the classification step's model (#1): the on-device model (`FoundationModelsClassifier`).
    ///     The queue records the cut-off of P9 when it is created here, at launch, before the launch imports
    ///     anything (review A N-c of pklnx/dokumentum-legacy#146).
    public static func start(
        for container: ModelContainer, observer: StoreChangeObserver, deviceID: String,
        takeoverInterval: TimeInterval? = nil, classifier: any DocumentClassifying
    ) -> ProcessingScheduler {
        let failures = ProcessingFailures()
        // The text stage with Vision (pklnx/dokumentum-legacy#6, part 2), this device's one-time re-queue of step 3's documents, and the
        // classification step (#1).
        let queue = ProcessingQueue(
            container: container, deviceID: deviceID, failures: failures,
            stage: DocumentStage(recognizer: VisionTextRecognizer()),
            requeue: ProcessingRequeue(defaultsSuite: failures.defaultsSuite), classifier: classifier,
            takeoverInterval: takeoverInterval ?? ProcessingClaimRules.takeoverInterval)
        #if os(macOS)
            // App Nap would slow a run down while the window is hidden (pklnx/dokumentum-legacy#130).
            let activity: any ProcessingActivityHolding = SystemProcessingActivity()
        #else
            let activity: any ProcessingActivityHolding = NoProcessingActivity()
        #endif
        let scheduler = ProcessingScheduler(
            runner: queue, observer: observer, insertions: documentInsertions(of: container),
            availabilityChanges: classifier.availabilityChanges(), activity: activity)
        scheduler.start()
        return scheduler
    }

    /// Follows the triggers and starts the launch run. A second call does nothing.
    public func start() {
        guard subscriptions.isEmpty else { return }
        let changes = observer.changes()
        let insertions = insertions
        subscriptions.append(
            Task { [weak self] in
                for await _ in changes { self?.requestRun() }
            })
        subscriptions.append(
            Task { [weak self] in
                for await _ in insertions { self?.requestRun() }
            })
        if let availabilityChanges {
            subscriptions.append(
                Task { [weak self] in
                    for await _ in availabilityChanges { self?.requestRun() }
                })
        }
        requestRun()
    }

    /// Stops following the triggers and the timer; a run that is going on finishes.
    public func stop() {
        for subscription in subscriptions { subscription.cancel() }
        subscriptions = []
        wakeTimer?.cancel()
        wakeTimer = nil
        scheduledWake = nil
    }

    /// Runs the queue now, or once more after the run that is going on. Nothing while paused or held: `resume()`
    /// and `releaseHold()` run, once neither is set.
    public func requestRun() {
        didRequestRun?()
        guard !isPaused, !isHeld else { return }
        guard running == nil else {
            isQueued = true
            return
        }
        running = Task { [weak self] in await self?.drain() }
    }

    /// A known interruption: gives the running attempt back at once (synchronously, before the app is suspended or
    /// ends), cancels the run, and holds every run until `resume()`.
    public func pause() {
        isPaused = true
        isQueued = false
        // The run first: a stage the run is about to start then sees the cancellation, and one already started is
        // interrupted (review B1 of pklnx/dokumentum-legacy#120).
        running?.cancel()
        runner.interruptNow()
    }

    /// Holds processing on this device (pklnx/dokumentum-legacy#31, T14): interrupts the running run as `pause()` does (the attempt is given
    /// back) and starts no run until `releaseHold()`, whatever `resume()` says. Writes nothing.
    public func hold() {
        isHeld = true
        isQueued = false
        running?.cancel()
        runner.interruptNow()
    }

    /// Ends the hold and runs the queue, unless `pause()` still holds it (then `resume()` runs).
    public func releaseHold() {
        isHeld = false
        requestRun()
    }

    /// "Try again" (pklnx/dokumentum-legacy#6, P2) through the runner (`ProcessingQueue.retry(_:)`), then a run, which processes the document
    /// at once. `.failed` when the runner cannot retry (a test's stub).
    public func retry(_ instanceID: UUID) async -> ProcessingRetryOutcome {
        guard let retrying = runner as? any ProcessingRetrying else { return .failed }
        let outcome = await retrying.retry(instanceID)
        if outcome == .queued { requestRun() }
        return outcome
    }

    /// Ends a pause and starts a run. Without a pause, it requests a run like any trigger. It never ends a hold: a
    /// held scheduler stays held, and runs after `releaseHold()`.
    public func resume() {
        isPaused = false
        requestRun()
    }

    private func drain() async {
        // One activity per drain (pklnx/dokumentum-legacy#130); the `defer` ends it on every way out, also after `pause()`.
        activity.begin()
        defer { activity.end() }
        repeat {
            isQueued = false
            // The queue is an actor of its own: the run leaves the main actor.
            let report = await runner.run()
            completedRuns += 1
            lastReport = report
            scheduleWake(report.nextWake)
            didFinishRun?(report)
        } while isQueued && !Task.isCancelled
        running = nil
        // A `resume()` while a paused run was ending queued this one.
        if isQueued {
            requestRun()
        } else if !isPaused, !isHeld {
            didDrain?()
        }
    }

    /// One timer for the earliest claim expiry or backoff end the last run waited for; each run replaces it.
    private func scheduleWake(_ wake: Date?) {
        wakeTimer?.cancel()
        wakeTimer = nil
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

    /// One element for every save of `container` that inserts a `Document`: an import, from any context. Updates
    /// (the queue's own writes, edits) yield nothing here; the debounced store change covers them.
    public nonisolated static func documentInsertions(
        of container: ModelContainer, center: NotificationCenter = .default
    ) -> AsyncStream<Void> {
        let observed = ObjectIdentifier(container)
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let token = center.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { notification in
            guard let context = notification.object as? ModelContext, ObjectIdentifier(context.container) == observed,
                insertsDocument(notification.userInfo)
            else { return }
            continuation.yield()
        }
        let registration = ObserverToken(token)
        continuation.onTermination = { _ in center.removeObserver(registration.token) }
        return stream
    }

    /// Whether a `ModelContext.didSave` notification's `userInfo` names an inserted `Document`.
    nonisolated static func insertsDocument(_ userInfo: [AnyHashable: Any]?) -> Bool {
        let key = ModelContext.NotificationKey.insertedIdentifiers.rawValue
        let inserted = userInfo?[key] as? [PersistentIdentifier] ?? []
        return inserted.contains { $0.entityName == Schema.entityName(for: Document.self) }
    }
}

/// The app's "Try again" goes through the scheduler, so a run follows the write.
extension ProcessingScheduler: ProcessingRetrying {}

/// Holds a notification observer for the stream's termination handler.
private final class ObserverToken: @unchecked Sendable {
    // Written once, in `init`, and only read afterwards.
    let token: any NSObjectProtocol

    init(_ token: any NSObjectProtocol) {
        self.token = token
    }
}
