import Dispatch
import Foundation
import Synchronization
import Testing

// The tools a test waits with (docs/development/testing.md, "Waiting in tests"). Tests never wait
// for time: they wait for a signal, and a scaled timeout is only the safety net that ends a test
// whose signal never comes. `scripts/check-test-waits.py` flags every `Task.sleep`, `Task.yield()`
// and fixed delay in the tests; the few that are allowed carry an `allow-wait:` comment.
//
// Why not the clock: under parallel tests on a busy runner, every `Task.sleep` needs a thread of
// the cooperative pool to wake up. When text recognition and PDF rendering fill the pool, every
// sleep in the process stalls, for a minute and more on the predecessor's iOS CI runner. A wait
// that compares the clock with a deadline then sees the deadline passed when it wakes up, while
// the work it waits for has not had its turn yet (the flaky store-change tests of
// the predecessor app). The waits here count rounds instead: a stall costs one
// round, not the whole budget.

extension TestSupport {
    /// The safety net of every wait: returns after `timeout` (scaled) worth of `interval` rounds,
    /// or when the task is cancelled. It counts rounds, not the clock, so a process-wide stall
    /// uses up one round, not the budget.
    ///
    /// Every round also takes a turn on `actor`, the waiter's actor: the work a waiter on the
    /// main actor waits for usually needs the main actor too. While that actor is blocked or busy,
    /// the net stands still with it instead of running out.
    public static func safetyNet(
        _ timeout: Duration, interval: Duration = .milliseconds(50),
        on actor: (any Actor)? = nil
    ) async {
        for _ in 0..<rounds(timeout, interval: interval) {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: interval)  // allow-wait: the safety net itself
            if let actor { await takeTurn(on: actor) }
        }
    }

    /// Returns once `actor` ran this (empty) job: after the jobs queued before it.
    private static func takeTurn(on actor: isolated any Actor) async {}

    /// How many rounds of `interval` make `timeout`, scaled.
    public static func rounds(_ timeout: Duration, interval: Duration) -> Int {
        max(1, Int((scaled(timeout) / interval).rounded(.up)))
    }

    /// Checks `condition` until it holds; records an issue and returns `false` when it still does
    /// not hold after `timeout` (scaled, counted in rounds like `safetyNet`). Only for state that
    /// has no signal to wait for; prefer `TestSignal`, `Checkpoint` or `ManualDebounce`.
    ///
    /// It runs on the caller's actor (`isolation`), so a `@MainActor` test can check main-actor state, such as
    /// a hosted view's.
    @discardableResult
    public static func waitUntil(
        _ comment: Comment? = nil, timeout: Duration = .seconds(30),
        interval: Duration = .milliseconds(20),
        isolation: isolated (any Actor)? = #isolation,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () throws -> Bool
    ) async throws -> Bool {
        for _ in 0..<rounds(timeout, interval: interval) {
            if try condition() { return true }
            try await Task.sleep(for: interval)  // allow-wait: the one poll, for state without a signal
        }
        if try condition() { return true }
        Issue.record(comment ?? "Condition not reached within \(scaled(timeout))", sourceLocation: sourceLocation)
        return false
    }

    /// `waitUntil` for a condition that is checked asynchronously (an actor's state).
    @discardableResult
    public static func waitUntil(
        _ comment: Comment? = nil, timeout: Duration = .seconds(30),
        interval: Duration = .milliseconds(20),
        sourceLocation: SourceLocation = #_sourceLocation,
        asynchronously condition: () async throws -> Bool
    ) async throws -> Bool {
        for _ in 0..<rounds(timeout, interval: interval) {
            if try await condition() { return true }
            try await Task.sleep(for: interval)  // allow-wait: the one poll, for state without a signal
        }
        if try await condition() { return true }
        Issue.record(comment ?? "Condition not reached within \(scaled(timeout))", sourceLocation: sourceLocation)
        return false
    }

    /// Runs `body` on a thread of its own, outside the cooperative pool, and returns its result once
    /// it ended; the caller suspends meanwhile. For work that blocks its thread: a synchronous hook at
    /// `Checkpoint.passBlocking()`, a wait for a lock or for the main thread.
    ///
    /// Why (pklnx/dokumentum-legacy#164): the cooperative pool runs every task of the test process and is only as wide as
    /// the CPU count, 3 threads on the CI runners. A thread blocked there until the test does
    /// something is gone for all tasks, including the test's own, every safety net and every time
    /// limit. Three such threads froze the whole `DokumentumCoreTests` process in parallel mode.
    public static func onOwnThread<T: Sendable, E: Error>(
        _ body: @escaping @Sendable () throws(E) -> T
    ) async throws(E) -> T {
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, E>, Never>) in
            Thread {
                do throws(E) {
                    continuation.resume(returning: .success(try body()))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }.start()
        }
        return try result.get()
    }

    /// An executor with a thread of its own, outside the cooperative pool and outside libdispatch's
    /// worker threads: it runs its jobs one after another on that thread. The thread and the executor
    /// live as long as the test process, so make one per test, not one per job. Two uses, both for code that blocks its thread at `Checkpoint.passBlocking()`:
    /// - as a task's executor preference (`Task(executorPreference:)`), for code under test that runs
    ///   its nonisolated work in a task of its own (`SearchIndexer.Hooks.executor`);
    /// - as an actor's executor (`unownedExecutor`), for an actor a test blocks (`BusyActor`).
    ///
    /// Why a thread and not a dispatch queue: on the 3-CPU runners, tasks blocked on the pool kept
    /// even a `DispatchQueue.global()` timer from running (pklnx/dokumentum-legacy#164).
    public final class OwnThreadExecutor: SerialExecutor, TaskExecutor {
        private final class Jobs: @unchecked Sendable {
            // Guarded by `condition`.
            var waiting: [UnownedJob] = []
            let condition = NSCondition()
        }

        private let jobs = Jobs()

        public init(name: String = "OwnThreadExecutor") {
            let jobs = self.jobs
            // The thread keeps the executor alive, so it never runs a job for an executor that is gone.
            let thread = Thread { [self] in
                while true {
                    jobs.condition.lock()
                    while jobs.waiting.isEmpty { jobs.condition.wait() }
                    let job = jobs.waiting.removeFirst()
                    jobs.condition.unlock()
                    job.runSynchronously(
                        isolatedTo: self.asUnownedSerialExecutor(), taskExecutor: self.asUnownedTaskExecutor())
                }
            }
            thread.name = name
            thread.start()
        }

        public func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            jobs.condition.lock()
            jobs.waiting.append(job)
            jobs.condition.signal()
            jobs.condition.unlock()
        }
    }

    /// The executor of every wait that must not need the cooperative pool (`ManualDebounce.sleepOnCallersActor`,
    /// `waitForEnd(of:)`), as a task executor preference: one thread for the whole test process.
    ///
    /// Why (pklnx/dokumentum-legacy#288): a task that suspends at a continuation, at `task.value` or at `Task.yield()` is resumed on the
    /// global executor first, that is on a thread of the cooperative pool, and only from there hops back to its
    /// actor; this holds for a task of the main actor too. While the pool is full, such a task stands still however
    /// free its actor is. With a task executor preference the resumed task goes to that executor instead, and from
    /// there to its actor. Measured with every pool thread blocked (`FullPoolTests`).
    public static let offPool = OwnThreadExecutor(name: "TestSupport.offPool")

    /// Waits until `task` ended, without needing a thread of the cooperative pool when the caller is on the main
    /// actor (or another actor off the pool): for a task whose end a full pool must not delay (`offPool`). Records an
    /// issue (`comment`), cancels the task and returns `false` when it has not ended within `timeout` (scaled, see
    /// `safetyNet`), so a task that never ends fails the test instead of hanging it. A task that ignores its
    /// cancellation still hangs it.
    ///
    /// The net itself sleeps on the pool: while the pool is full, it stands still and does not run out.
    @discardableResult
    public static func waitForEnd<Success, Failure>(
        of task: Task<Success, Failure>, timeout: Duration = .seconds(30), _ comment: Comment? = nil,
        isolation: isolated (any Actor)? = #isolation,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        await withTaskExecutorPreference(offPool, isolation: isolation) {
            let done = TestSignal()
            // A task of the executor itself: it starts and resumes there, never on the pool.
            let watcher = Task(executorPreference: offPool) {
                _ = await task.result
                done.fire()
            }
            let ended = await done.wait(
                timeout: timeout, comment ?? "The task did not end", isolation: isolation,
                sourceLocation: sourceLocation)
            if !ended { task.cancel() }
            await watcher.value
            return ended
        }
    }

    /// Checks `condition` once per turn until it holds, for at most `turns` turns; `false` when it still does not
    /// hold then. A turn is a hop to an actor on a thread of its own and back to the caller's actor, so a caller
    /// on the main actor needs neither the cooperative pool nor the clock, and the jobs queued on its actor run in
    /// between. Only for a test that blocks the pool (`FullPool`), where every other wait and its safety net stand
    /// still; everywhere else wait with a signal.
    public static func waitOffPool(
        turns: Int = 1000, isolation: isolated (any Actor)? = #isolation, _ condition: () -> Bool
    ) async -> Bool {
        for _ in 0..<turns {
            if condition() { return true }
            await turnTaker.turn()
        }
        return condition()
    }

    private actor TurnTaker {
        private let executor = OwnThreadExecutor(name: "TestSupport.TurnTaker")

        nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

        func turn() {}
    }

    private static let turnTaker = TurnTaker()

    /// Blocks every thread of the cooperative pool (at one priority) until `release()`: for a test that shows that
    /// something needs no pool thread. The one exception to "tests never block a thread of the pool" (pklnx/dokumentum-legacy#164): while
    /// it holds, every task of the test process that needs the pool stands still, the safety nets included. So keep
    /// it short, release in a `defer`, and wait only with `waitOffPool` meanwhile.
    ///
    /// `init` blocks the calling thread until the pool is full: it starts blocking tasks one by one, and the pool
    /// is full when one does not start within a second. A start is a signal, a missing start is not: on a loaded
    /// machine a free pool thread can need longer (pklnx/dokumentum-legacy#288: on a runner busy with other tests the first task did not
    /// start within the second, and `blockers` was 0). So while fewer blockers arrived than the machine has CPUs
    /// (the pool is as wide as that, normally), `init` waits for the next start up to the generous net
    /// (`TestSupport.scaled`); only after that a second without a start counts as full. A pool narrower than the
    /// CPU count therefore costs the net once, and a net that runs out ends the loop like the second does. Two more
    /// cases cost the net, because the pool then never reaches the CPU count: a caller that is itself on a pool
    /// thread (it holds one thread, so one blocker fewer arrives than the pool is wide), and a second `FullPool`
    /// created while another one is filling (each waits for threads the other holds). So create it from the main
    /// actor or a thread of one's own, one at a time. On a machine so loaded that even the net is too short, the
    /// pool is taken for full too early; `isFull` tells afterwards.
    public final class FullPool: Sendable {
        private final class Tasks: Sendable {
            let gate = DispatchSemaphore(value: 0)
            let arrived = DispatchSemaphore(value: 0)
            let started = Mutex(0)

            /// Runs on a thread of the pool and keeps it until `gate` is signalled.
            func block() {
                started.withLock { $0 += 1 }
                arrived.signal()
                gate.wait()
            }
        }

        private let tasks = Tasks()
        private let spawned: Int

        /// How many pool threads this blocks.
        public let blockers: Int

        public init(priority: TaskPriority = .medium) {
            var blockers = 0
            var spawned = 0
            let expected = ProcessInfo.processInfo.activeProcessorCount
            while spawned < 256 {
                Task.detached(priority: priority) { [tasks] in tasks.block() }
                spawned += 1
                let patience = blockers < expected ? TestSupport.scaled(.seconds(30)) : .seconds(1)
                let (seconds, attoseconds) = patience.components
                let limit = DispatchTime.now() + Double(seconds) + Double(attoseconds) / 1e18
                guard tasks.arrived.wait(timeout: limit) == .success else { break }
                blockers += 1
            }
            self.blockers = blockers
            self.spawned = spawned
        }

        /// Whether the pool is still full: the last blocking task, the one that found no thread, has not started.
        public var isFull: Bool { tasks.started.withLock { $0 } < spawned }

        /// Lets every blocked thread go on.
        public func release() {
            for _ in 0..<spawned { tasks.gate.signal() }
        }
    }

    /// Whether the calling thread is one of the cooperative pool's (`onOwnThread`): the pool's
    /// threads run the root queues `com.apple.root.<QoS>.cooperative`. Always `false` where the
    /// label cannot be read (`detectsCooperativePool`: Linux, where only the Kit tests run).
    public static var isOnCooperativePool: Bool {
        #if canImport(Darwin)
            String(cString: __dispatch_queue_get_label(nil)).hasSuffix(".cooperative")
        #else
            false
        #endif
    }

    /// Whether `isOnCooperativePool` can tell: on Apple platforms.
    public static var detectsCooperativePool: Bool {
        #if canImport(Darwin)
            true
        #else
            false
        #endif
    }

    /// Suspends until the task is cancelled; for a body that must keep running until its test
    /// stops it.
    public static func waitForCancellation() async {
        let gate = Checkpoint()
        await withTaskCancellationHandler {
            await gate.pass()
        } onCancel: {
            gate.release()
        }
    }
}

/// Something a test waits for. A hook, a stub or a subscriber calls `fire()`; the test awaits
/// `wait(for:)`, which returns as soon as `fire()` was called that often, at once if it already
/// was. The timeout is the safety net only.
///
/// ```swift
/// let analyzed = TestSignal()
/// environment.someHook = { _ in analyzed.fire() }
/// … start the work …
/// await analyzed.wait()
/// ```
public final class TestSignal: Sendable {
    private struct Waiter {
        let count: Int
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct State {
        var count = 0
        var waiters: [UUID: Waiter] = [:]
        var expired: Set<UUID> = []
    }

    private let state = Mutex(State())

    public init() {}

    /// How often `fire()` was called.
    public var count: Int { state.withLock { $0.count } }

    public func fire() {
        let ready = state.withLock { state -> [CheckedContinuation<Bool, Never>] in
            state.count += 1
            let reached = state.waiters.filter { $0.value.count <= state.count }
            for id in reached.keys { state.waiters[id] = nil }
            return reached.values.map(\.continuation)
        }
        for continuation in ready { continuation.resume(returning: true) }
    }

    /// Waits until `fire()` was called `count` times in all. Records an issue and returns `false`
    /// when that has not happened within `timeout` (scaled, see `TestSupport.safetyNet`).
    /// The safety net takes its rounds on the waiter's actor too (`TestSupport.safetyNet`).
    @discardableResult
    public func wait(
        for count: Int = 1, timeout: Duration = .seconds(30), _ comment: Comment? = nil,
        isolation: isolated (any Actor)? = #isolation,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        let id = UUID()
        let watchdog = Task.detached { [self] in
            await TestSupport.safetyNet(timeout, on: isolation)
            guard !Task.isCancelled else { return }
            expire(id)
        }
        defer { watchdog.cancel() }
        let reached = await withCheckedContinuation { continuation in
            let answer = state.withLock { state -> Bool? in
                if state.count >= count { return true }
                if state.expired.remove(id) != nil { return false }
                state.waiters[id] = Waiter(count: count, continuation: continuation)
                return nil
            }
            if let answer { continuation.resume(returning: answer) }
        }
        if !reached {
            Issue.record(
                comment ?? "Signalled \(self.count) of \(count) times within \(TestSupport.scaled(timeout))",
                sourceLocation: sourceLocation)
        }
        return reached
    }

    private func expire(_ id: UUID) {
        let waiter = state.withLock { state -> Waiter? in
            guard let waiter = state.waiters.removeValue(forKey: id) else {
                state.expired.insert(id)
                return nil
            }
            return waiter
        }
        waiter?.continuation.resume(returning: false)
    }

    /// A signal that fires once for every element of `stream`. The subscriber runs on the main
    /// actor, so it never needs the cooperative thread pool. Cancel the task at the end of the test.
    @MainActor
    public static func counting(_ stream: AsyncStream<Void>) -> (TestSignal, Task<Void, Never>) {
        let signal = TestSignal()
        let task = Task { @MainActor in
            for await _ in stream { signal.fire() }
        }
        return (signal, task)
    }
}

/// A handshake with a hook: the hook stops at `pass()` until the test lets it go. The test
/// awaits `reached()`, does what must happen at that point (stop the run, change the input), then
/// calls `release()`. Once released, every later `pass()` goes straight through. Release in a
/// `defer`, so a failing test does not leave the hook waiting.
///
/// ```swift
/// let recognition = Checkpoint()
/// environment.someCheckpoint = { _ in await recognition.pass() }
/// let run = Task { await work(environment) }
/// await recognition.reached()
/// run.cancel()
/// recognition.release()
/// ```
public final class Checkpoint: Sendable {
    private struct State {
        var released = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var blocked: [DispatchSemaphore] = []
    }

    private let arrivals = TestSignal()
    private let state = Mutex(State())

    public init() {}

    /// For the hook: stops until `release()`.
    public func pass() async {
        arrivals.fire()
        await withCheckedContinuation { continuation in
            let released = state.withLock { state in
                if !state.released { state.waiting.append(continuation) }
                return state.released
            }
            if released { continuation.resume() }
        }
    }

    /// `pass()` for a synchronous hook that runs on a thread of its own (`TestSupport.onOwnThread`, a
    /// `Thread`, `TestSupport.OwnThreadExecutor`): blocks that thread until `release()`. Returns
    /// `false` after recording an issue (`comment`) when the release does not come within `timeout`
    /// (scaled), so a test that never releases fails instead of hanging.
    ///
    /// Never on a thread of the cooperative pool (pklnx/dokumentum-legacy#164, `TestSupport.onOwnThread`,
    /// `TestSupport.OwnThreadExecutor`): there it records an issue and returns `false` at once, without
    /// blocking.
    @discardableResult
    public func passBlocking(
        timeout: Duration = .seconds(60), _ comment: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> Bool {
        guard !TestSupport.isOnCooperativePool else {
            arrivals.fire()
            Issue.record(
                """
                passBlocking() on a thread of the cooperative pool: run the hook on a thread of its own \
                (TestSupport.onOwnThread, TestSupport.OwnThreadExecutor)
                """,
                sourceLocation: sourceLocation)
            return false
        }
        return block(timeout: timeout, comment, sourceLocation: sourceLocation)
    }

    /// Blocks the calling thread until `release()` or until `timeout` (scaled) has passed on the
    /// clock. The clock is right here, unlike in the waits of the pool (`TestSupport.safetyNet`): the
    /// blocked thread is not the pool's, and it wakes up at its deadline whatever the pool does.
    private func block(timeout: Duration, _ comment: Comment?, sourceLocation: SourceLocation) -> Bool {
        arrivals.fire()
        let semaphore = DispatchSemaphore(value: 0)
        let released = state.withLock { state in
            if !state.released { state.blocked.append(semaphore) }
            return state.released
        }
        if released { return true }
        let limit = TestSupport.scaled(timeout).components
        let seconds = Double(limit.seconds) + Double(limit.attoseconds) / 1e18
        guard semaphore.wait(timeout: .now() + seconds) == .timedOut else { return true }
        state.withLock { state in state.blocked.removeAll { $0 === semaphore } }
        Issue.record(
            comment ?? "The blocked hook was not released within \(TestSupport.scaled(timeout))",
            sourceLocation: sourceLocation)
        return false
    }

    /// For the test: waits until the hook is at `pass()`.
    @discardableResult
    public func reached(
        timeout: Duration = .seconds(60), _ comment: Comment? = nil,
        isolation: isolated (any Actor)? = #isolation,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        await arrivals.wait(
            timeout: timeout, comment ?? "The hook was not reached", isolation: isolation,
            sourceLocation: sourceLocation)
    }

    /// Lets every waiting and every later `pass()` go on.
    public func release() {
        let (waiting, blocked) = state.withLock { state in
            state.released = true
            defer {
                state.waiting = []
                state.blocked = []
            }
            return (state.waiting, state.blocked)
        }
        for continuation in waiting { continuation.resume() }
        for semaphore in blocked { semaphore.signal() }
    }
}

/// A debounce whose quiet period ends when the test says so: the code under test sleeps with
/// `debounce.sleep`. Each debounced event starts a sleep (`started` counts them, so a test waits
/// for the events it expects with `waitForStarts`); a new event cancels the running sleep, as the
/// real timer would be restarted. `fire()` ends the sleep that is running, and the code under test
/// goes on.
///
/// ```swift
/// let debounce = ManualDebounce()
/// let observer = SomeObserver(sleep: debounce.sleep)
/// … cause two changes …
/// await debounce.waitForStarts(2)
/// debounce.fire()                   // the quiet period is over
/// ```
public final class ManualDebounce: Sendable {
    /// What the code under test sleeps with, in place of `Task.sleep(for:)`.
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    private struct State {
        var waiting: [Int: CheckedContinuation<Void, any Error>] = [:]
        var cancelled: Set<Int> = []
        var next = 0
        var lastRegisteredOnMainThread: Bool?
    }

    private let starts = TestSignal()
    private let state = Mutex(State())

    public init() {}

    /// What the code under test sleeps with.
    public var sleep: Sleep {
        { [self] _ in try await wait(isolation: nil) }
    }

    /// `sleep` for code under test whose timer task lives on an actor off the pool (the main actor): the sleep
    /// starts on the caller's actor, and after `fire()` or a cancel the task returns to it through
    /// `TestSupport.offPool`, not through the cooperative pool. A full pool then cannot hold the sleeping task back
    /// while a test waits for its end (pklnx/dokumentum-legacy#288; wait with `TestSupport.waitForEnd(of:)`). The plain `sleep` needs a
    /// pool thread to start and one to return. Inject it in a closure of that actor:
    ///
    /// ```swift
    /// let timer = ManualDebounce()
    /// let model = SomeModel(sleep: { @MainActor _ in try await timer.sleepOnCallersActor() })
    /// ```
    ///
    /// The preference holds only inside the sleep: what the task awaits elsewhere resumes as usual.
    public func sleepOnCallersActor(isolation: isolated (any Actor)? = #isolation) async throws {
        try await withTaskExecutorPreference(TestSupport.offPool, isolation: isolation) {
            try await wait(isolation: isolation)
        }
    }

    /// Whether the sleep started last registered on the main thread; `nil` before the first sleep. A test shows with
    /// it that its injected sleep starts on the main actor (`sleepOnCallersActor`) and not on a thread of the
    /// cooperative pool or of `TestSupport.offPool`; it says nothing about the way back after `fire()`.
    public var lastSleepRegisteredOnMainThread: Bool? { state.withLock { $0.lastRegisteredOnMainThread } }

    /// How many sleeps were started.
    public var started: Int { starts.count }

    /// Whether a sleep is running, i.e. something would follow `fire()`.
    public var isWaiting: Bool { state.withLock { !$0.waiting.isEmpty } }

    /// Waits until `count` sleeps were started in all.
    @discardableResult
    public func waitForStarts(
        _ count: Int, timeout: Duration = .seconds(60), _ comment: Comment? = nil,
        isolation: isolated (any Actor)? = #isolation,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        await starts.wait(
            for: count, timeout: timeout, comment ?? "\(count) sleeps were not started",
            isolation: isolation, sourceLocation: sourceLocation)
    }

    /// Ends the running sleep: the quiet period is over.
    public func fire() {
        let waiting = state.withLock { state in
            defer { state.waiting = [:] }
            return Array(state.waiting.values)
        }
        for continuation in waiting { continuation.resume() }
    }

    /// Runs on `isolation`, down to the continuation's body: with `nil` on the cooperative pool, as every nonisolated
    /// async function does. The resumed task goes to the global executor first (the pool, or the task's executor
    /// preference), whatever `isolation` is.
    private func wait(isolation: isolated (any Actor)?) async throws {
        let id = state.withLock { state in
            state.next += 1
            return state.next
        }
        try await withTaskCancellationHandler(
            operation: { try await suspend(id, isolation: isolation) },
            onCancel: {
                let continuation = state.withLock { state in
                    guard let continuation = state.waiting.removeValue(forKey: id) else {
                        state.cancelled.insert(id)
                        return nil as CheckedContinuation<Void, any Error>?
                    }
                    return continuation
                }
                continuation?.resume(throwing: CancellationError())
            }, isolation: isolation)
    }

    /// Registers the sleep `id` on `isolation` and suspends until `fire()` or the cancellation handler resumes it.
    private func suspend(_ id: Int, isolation: isolated (any Actor)?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let onMainThread = Thread.isMainThread
            let cancelled = state.withLock { state in
                state.lastRegisteredOnMainThread = onMainThread
                if state.cancelled.remove(id) != nil { return true }
                state.waiting[id] = continuation
                return false
            }
            // Counted once the sleep can be fired, so a test that saw it start can end it.
            starts.fire()
            if cancelled { continuation.resume(throwing: CancellationError()) }
        }
    }
}
