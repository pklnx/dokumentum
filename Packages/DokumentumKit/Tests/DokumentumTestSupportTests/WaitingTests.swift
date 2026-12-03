import DokumentumTestSupport
import Foundation
import Testing

/// The waits of `Waiting.swift` (docs/development/testing.md, "Waiting in tests"). When a helper is
/// broken, these tests fail at a safety net: they wait on `TestSignal`, never on a task that might
/// never end (`task.value` comes only after the signal that says it will end).
struct WaitingTests {
    /// Gives something that must not happen the time to happen. It only keeps a mutation from going
    /// unnoticed: a slow machine can miss it, but can never fail a correct helper with it.
    // allow-wait: a negative check has no signal to wait for
    private func negativeCheck() async {
        await TestSupport.safetyNet(.milliseconds(100), interval: .milliseconds(10))
    }

    // MARK: TestSignal

    @Test func aSignalThatAlreadyFiredIsNotWaitedFor() async {
        let signal = TestSignal()
        signal.fire()
        signal.fire()
        #expect(await signal.wait(for: 2))
        #expect(signal.count == 2)
    }

    @Test func aSignalWakesItsWaiter() async {
        let signal = TestSignal()
        let waiter = Task { await signal.wait(for: 1) }
        signal.fire()
        #expect(await waiter.value)
    }

    /// A waiter stays until the signal fired as often as it asked for.
    @Test func aSignalWakesItsWaiterOnlyAtItsCount() async {
        let signal = TestSignal()
        let woken = TestSignal()
        let waiter = Task {
            let reached = await signal.wait(for: 2)
            woken.fire()
            return reached
        }
        await negativeCheck()  // The waiter is waiting by now, so the first `fire()` can reach it.
        signal.fire()
        await negativeCheck()
        #expect(woken.count == 0, "one of two is not enough")
        signal.fire()
        #expect(await woken.wait())
        #expect(await waiter.value)
    }

    /// A `fire()` reaches everyone who waits for that count, not just one of them.
    @Test func aSignalWakesAllItsWaiters() async {
        let signal = TestSignal()
        let reached = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<2 {
                group.addTask { await signal.wait() }
            }
            await negativeCheck()  // Both are waiting by now, so one `fire()` has to reach both.
            signal.fire()
            var results: [Bool] = []
            for await result in group { results.append(result) }
            return results
        }
        #expect(reached == [true, true])
    }

    /// The safety net ends a wait whose signal never comes, with an issue and `false`. The result is
    /// checked outside `withKnownIssue`: inside, its failure would count as the known issue.
    @Test func aSignalThatNeverComesTimesOut() async {
        let signal = TestSignal()
        var reached = true
        await withKnownIssue {
            reached = await signal.wait(timeout: .milliseconds(100))
        }
        #expect(!reached)
    }

    @Test @MainActor func aCountingSignalFiresForEveryElement() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let (signal, task) = TestSignal.counting(stream)
        defer { task.cancel() }
        continuation.yield()
        continuation.yield()
        #expect(await signal.wait(for: 2))
        #expect(signal.count == 2)
    }

    // MARK: The safety net

    @Test func aCancelledSafetyNetEndsEarly() async {
        let ended = TestSignal()
        let net = Task {
            await TestSupport.safetyNet(.seconds(3600))
            ended.fire()
        }
        net.cancel()
        #expect(await ended.wait())
    }

    // MARK: Checkpoint

    /// The handshake. With a `release()` that does nothing, this fails at the safety net of
    /// `passed.wait()` and does not hang.
    @Test func aCheckpointHoldsTheHookUntilReleased() async throws {
        let checkpoint = Checkpoint()
        defer { checkpoint.release() }
        let passed = TestSignal()
        Task {
            await checkpoint.pass()
            passed.fire()
        }
        #expect(await checkpoint.reached())
        await negativeCheck()
        #expect(passed.count == 0, "still held")
        checkpoint.release()
        try #require(await passed.wait())

        // Once released, a later pass goes straight through.
        Task {
            await checkpoint.pass()
            passed.fire()
        }
        #expect(await passed.wait(for: 2))
    }

    @Test func aBlockingCheckpointHoldsItsThread() async {
        let checkpoint = Checkpoint()
        defer { checkpoint.release() }
        let passed = TestSignal()
        let thread = Thread {
            checkpoint.passBlocking()
            passed.fire()
        }
        thread.start()
        #expect(await checkpoint.reached())
        await negativeCheck()
        #expect(passed.count == 0, "still held")
        checkpoint.release()
        #expect(await passed.wait())
    }

    @Test func aCheckpointThatIsNeverReachedTimesOut() async {
        let checkpoint = Checkpoint()
        var reached = true
        await withKnownIssue {
            reached = await checkpoint.reached(timeout: .milliseconds(100))
        }
        #expect(!reached)
    }

    /// On a thread of the cooperative pool, `passBlocking()` does not block (pklnx/dokumentum-legacy#164): it records its issue
    /// and goes on at once. Without that guard, it blocks until its net (100 ms, scaled) runs out, and
    /// the issue it records then is not the one expected here.
    @Test(.enabled(if: TestSupport.detectsCooperativePool))
    func aBlockingCheckpointOnThePoolIsAnIssue() async {
        let checkpoint = Checkpoint()
        defer { checkpoint.release() }
        #expect(TestSupport.isOnCooperativePool, "a nonisolated test runs on the pool")
        var released = true
        withKnownIssue {
            released = checkpoint.passBlocking(timeout: .milliseconds(100))
        } matching: { issue in
            issue.comments.contains { $0.rawValue.contains("thread of the cooperative pool") }
        }
        #expect(!released)
        #expect(await checkpoint.reached(), "the hook counts as reached")
    }

    /// A blocked hook that is never released records an issue and goes on (pklnx/dokumentum-legacy#164), so a test that
    /// misses its `release()` fails instead of hanging. On the main thread, which is not the pool's.
    @Test @MainActor func aBlockingCheckpointThatIsNeverReleasedTimesOut() {
        let checkpoint = Checkpoint()
        #expect(!TestSupport.isOnCooperativePool)
        var released = true
        withKnownIssue {
            released = checkpoint.passBlocking(timeout: .milliseconds(100))
        } matching: { issue in
            issue.comments.contains { $0.rawValue.contains("not released") }
        }
        #expect(!released)
    }

    /// `onOwnThread` runs its body off the cooperative pool and hands back its result or its error.
    @Test func onOwnThreadRunsOffThePool() async {
        if TestSupport.detectsCooperativePool {
            #expect(await Task.detached { TestSupport.isOnCooperativePool }.value, "a detached task runs on the pool")
        }
        #expect(await TestSupport.onOwnThread { TestSupport.isOnCooperativePool } == false)
        struct Failed: Error {}
        await #expect(throws: Failed.self) {
            try await TestSupport.onOwnThread { () throws(Failed) -> Int in throw Failed() }
        }
    }

    /// A task that prefers an `OwnThreadExecutor` runs its nonisolated work there, off the pool.
    @Test func anOwnThreadExecutorRunsOffThePool() async {
        let executor = TestSupport.OwnThreadExecutor(name: "WaitingTests")
        #expect(await Task(executorPreference: executor) { TestSupport.isOnCooperativePool }.value == false)
        if TestSupport.detectsCooperativePool {
            let onPool = await Task(executorPreference: nil) { TestSupport.isOnCooperativePool }.value
            #expect(onPool, "without it: the pool")
        }
    }

    /// Suspends until cancelled, built on `Checkpoint`.
    @Test func waitForCancellationEndsWithItsTask() async {
        let started = TestSignal()
        let ended = TestSignal()
        let task = Task {
            started.fire()
            await TestSupport.waitForCancellation()
            ended.fire()
        }
        #expect(await started.wait())
        await negativeCheck()
        #expect(ended.count == 0, "still suspended")
        task.cancel()
        #expect(await ended.wait())
    }

    // MARK: ManualDebounce

    /// `fire()` ends the running sleep; a cancelled one throws, as `Task.sleep` does.
    @Test func manualDebounceEndsWhenFiredOrCancelled() async throws {
        let debounce = ManualDebounce()
        let ended = TestSignal()
        let fired = Task {
            defer { ended.fire() }
            try await debounce.sleep(.seconds(3600))
        }
        await debounce.waitForStarts(1)
        #expect(debounce.isWaiting)
        #expect(debounce.started == 1)
        await negativeCheck()
        #expect(ended.count == 0, "only `fire()` ends it, not its duration")
        debounce.fire()
        try #require(await ended.wait())
        try await fired.value
        #expect(!debounce.isWaiting)

        let cancelled = Task {
            defer { ended.fire() }
            try await debounce.sleep(.seconds(3600))
        }
        await debounce.waitForStarts(2)
        cancelled.cancel()
        try #require(await ended.wait(for: 2))
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(!debounce.isWaiting)
    }

    /// The sleep on the caller's actor registers on that actor's thread, here the main thread, and ends when fired or
    /// cancelled (pklnx/dokumentum-legacy#288); the plain `sleep` registers elsewhere. Where the task runs on its way back is
    /// `FullPoolTests`' matter: the code after the sleep is on the main actor either way. Apple platforms only: on
    /// Linux the main actor's thread is not the one `Thread.isMainThread` names.
    @Test(.enabled(if: TestSupport.detectsCooperativePool))
    @MainActor func aDebounceSleepOnTheCallersActorStartsOnThatActor() async throws {
        let debounce = ManualDebounce()
        #expect(debounce.lastSleepRegisteredOnMainThread == nil)
        let ended = TestSignal()
        let fired = Task { @MainActor in
            defer { ended.fire() }
            try await debounce.sleepOnCallersActor()
        }
        await debounce.waitForStarts(1)
        #expect(debounce.lastSleepRegisteredOnMainThread == true, "the sleep left the main actor")
        #expect(debounce.isWaiting)
        debounce.fire()
        try #require(await ended.wait())
        try await fired.value
        #expect(!debounce.isWaiting)

        let cancelled = Task { @MainActor in
            defer { ended.fire() }
            try await debounce.sleepOnCallersActor()
        }
        await debounce.waitForStarts(2)
        #expect(debounce.lastSleepRegisteredOnMainThread == true, "the sleep left the main actor")
        cancelled.cancel()
        try #require(await ended.wait(for: 2))
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(!debounce.isWaiting)

        let plain = Task { @MainActor in try await debounce.sleep(.seconds(3600)) }
        await debounce.waitForStarts(3)
        #expect(debounce.lastSleepRegisteredOnMainThread == false, "the plain sleep is the nonisolated one")
        debounce.fire()
        try await plain.value
    }

    @Test func aDebounceThatNeverStartsTimesOut() async {
        let debounce = ManualDebounce()
        var started = true
        await withKnownIssue {
            started = await debounce.waitForStarts(1, timeout: .milliseconds(100))
        }
        #expect(!started)
    }

    // MARK: waitUntil

    @Test func waitUntilReturnsOnceTheConditionHolds() async throws {
        let signal = TestSignal()
        signal.fire()
        let reached = try await TestSupport.waitUntil { signal.count == 1 }
        #expect(reached)
        var never = true
        await withKnownIssue {
            never = try await TestSupport.waitUntil(timeout: .milliseconds(100)) { false }
        }
        #expect(!never)
    }

    /// A main-actor test checks main-actor state: the condition runs on the caller's actor, and the waits let
    /// the main actor run what sets it.
    @Test @MainActor func waitUntilChecksMainActorState() async throws {
        let state = MainActorFlag()
        Task { @MainActor in state.isSet = true }
        let reached = try await TestSupport.waitUntil { state.isSet }
        #expect(reached)
    }

    /// The overload for a condition that needs an actor's turn.
    @Test func waitUntilChecksAnAsynchronousCondition() async throws {
        let counter = Counter()
        let reached = try await TestSupport.waitUntil(asynchronously: { await counter.next() >= 3 })
        #expect(reached)
        var never = true
        await withKnownIssue {
            never = try await TestSupport.waitUntil(timeout: .milliseconds(100), asynchronously: { false })
        }
        #expect(!never)
    }
}

/// The safety net while the waiter's actor is blocked. Each test blocks its actor for its whole run; the
/// actor runs on a thread of its own (`BusyActor`), so no thread of the cooperative pool is held (pklnx/dokumentum-legacy#164).
/// Serialized, so that the nets each test compares run with as little load from the others as possible.
@Suite(.serialized) struct BlockedActorTests {
    /// The safety net takes its rounds on the waiter's actor: while that actor is blocked, the
    /// net stands still, and a net without an actor with twice the budget runs out first.
    @Test func aBlockedActorHoldsItsSafetyNet() async {
        let busy = BusyActor()
        let blocked = Checkpoint()
        defer { blocked.release() }
        Task { await busy.block(blocked) }
        #expect(await blocked.reached())

        let ranOut = TestSignal()
        Task.detached {
            await TestSupport.safetyNet(.milliseconds(100), interval: .milliseconds(10), on: busy)
            ranOut.fire()
        }
        // The free net gets the same treatment (detached, no actor) and twice the budget, so a
        // loaded machine slows both alike; we wait for it to finish, not for a time.
        let free = Task.detached {
            await TestSupport.safetyNet(.milliseconds(200), interval: .milliseconds(10))
        }
        await free.value
        #expect(ranOut.count == 0, "the net ran out while its actor was blocked")

        blocked.release()
        #expect(await ranOut.wait(), "it runs out once the actor is free again")
    }

    /// The budget of the waits below, against the longer free net that runs while their actor is
    /// blocked. A wait that does not pass on its actor runs out during the free net, so the event
    /// that comes after it is too late: the wait reports `false` with an issue.
    private static let budget = Duration.milliseconds(300)

    private func aWaitStandsStillWithItsActor(
        wait: @escaping @Sendable (isolated BusyActor) async -> Bool,
        event: @escaping @Sendable () async -> Void
    ) async throws {
        let busy = BusyActor()
        let blocked = Checkpoint()
        defer { blocked.release() }
        let ended = TestSignal()
        let waiter = Task {
            let reached = await busy.blockOnceSuspended(blocked, during: wait)
            ended.fire()
            return reached
        }
        #expect(await blocked.reached())

        // allow-wait: a negative check, the wait must not run out during this
        await TestSupport.safetyNet(Self.budget * 3)
        await event()
        blocked.release()
        try #require(await ended.wait())
        #expect(await waiter.value)
    }

    @Test func aSignalWaitStandsStillWithItsActor() async throws {
        let signal = TestSignal()
        try await aWaitStandsStillWithItsActor(
            wait: { _ in await signal.wait(timeout: Self.budget) },
            event: { signal.fire() })
    }

    @Test func aCheckpointWaitStandsStillWithItsActor() async throws {
        let checkpoint = Checkpoint()
        defer { checkpoint.release() }
        try await aWaitStandsStillWithItsActor(
            wait: { _ in await checkpoint.reached(timeout: Self.budget) },
            event: {
                Task { await checkpoint.pass() }
                await checkpoint.reached()
            })
    }

    @Test func aDebounceWaitStandsStillWithItsActor() async throws {
        let debounce = ManualDebounce()
        defer { debounce.fire() }
        try await aWaitStandsStillWithItsActor(
            wait: { _ in await debounce.waitForStarts(1, timeout: Self.budget) },
            event: {
                Task { _ = try? await debounce.sleep(.seconds(3600)) }
                await debounce.waitForStarts(1)
            })
    }
}

/// What must not need the cooperative pool, shown with every pool thread blocked (`TestSupport.FullPool`, pklnx/dokumentum-legacy#288).
/// The tests run on the main actor and wait with `TestSupport.waitOffPool` while the pool is blocked: a broken
/// helper fails after its turns instead of hanging. Serialized, so that the pool is blocked by one test at a time.
@Suite(.serialized, .enabled(if: TestSupport.detectsCooperativePool)) @MainActor struct FullPoolTests {
    /// A run on a machine too loaded to fill the pool proves nothing; it says so without failing.
    private func note(_ wasFull: Bool) {
        if !wasFull { Issue.record("the pool was not full, so this run proved nothing", severity: .warning) }
    }

    /// `FullPool` waits for blockers only up to the CPU count, so a full pool wider than that is outside what the
    /// two stall tests below can compare (the second pool may end the loop at the CPU count while threads come free
    /// one by one). Such a run proves nothing about them; it says so without failing.
    private func fitsCpuCount(_ width: Int) -> Bool {
        let cpus = ProcessInfo.processInfo.activeProcessorCount
        if width > cpus {
            Issue.record(
                "the pool is wider (\(width)) than the CPU count (\(cpus)), so this run proved nothing",
                severity: .warning)
        }
        return width <= cpus
    }

    /// The control: a detached task and the plain `sleep` stand still while the pool is full.
    @Test func aFullPoolHoldsTheTasksOfThePool() async throws {
        let debounce = ManualDebounce()
        defer { debounce.fire() }
        var ran = false
        let pool = TestSupport.FullPool(priority: Task.currentPriority)
        defer { pool.release() }
        #expect(pool.blockers > 0)
        let detached = Task.detached(priority: Task.currentPriority) {}
        let plain = Task {
            ran = true
            try await debounce.sleep(.seconds(3600))
        }
        let reached = await TestSupport.waitOffPool { ran }
        _ = await TestSupport.waitOffPool(turns: 200) { debounce.started > 0 }
        let started = debounce.started
        let wasFull = pool.isFull
        pool.release()

        #expect(reached, "a task of the main actor needs no pool thread to start")
        if wasFull { #expect(started == 0, "the plain sleep started without a pool thread") }
        note(wasFull)
        await detached.value
        await debounce.waitForStarts(1)
        debounce.fire()
        try await plain.value
    }

    /// A pool that is stalled for longer than the second of the "no thread left" probe is not taken for full
    /// (pklnx/dokumentum-legacy#288: on a loaded runner the first blocker did not start within the second and `blockers` was 0): the
    /// second pool is created while the first holds every thread, and the first lets go after 1.5 s. A full first
    /// pool says how wide the pool is, so the second must arrive at the same width.
    @Test func aStalledPoolIsNotTakenForFull() async {
        let first = TestSupport.FullPool(priority: Task.currentPriority)
        defer { first.release() }
        let firstWasFull = first.isFull
        let releaser = Thread {
            // allow-wait: the stimulus, not a wait: a stall longer than the one-second probe of `FullPool`
            Thread.sleep(forTimeInterval: 1.5)
            first.release()
        }
        releaser.start()
        let second = TestSupport.FullPool(priority: Task.currentPriority)
        defer { second.release() }
        #expect(second.blockers > 0, "a stall of 1.5 s was taken for a full pool")
        // Equal whenever the first pool was full: it then blocked every thread, and all of them come free at once.
        if firstWasFull, fitsCpuCount(first.blockers) {
            #expect(second.blockers == first.blockers, "the pool was taken for full while it stalled")
        }
        note(firstWasFull)
    }

    /// A stall after the first start is not taken for full either: one pool thread is held for 1.5 s, and a pool
    /// created meanwhile gets one blocker fewer than the width (measured by a first pool) for 1.5 s, then the last.
    /// Only the comparison with the CPU count keeps `FullPool` waiting for it: with patience for the first blocker
    /// alone, a second without a start would end the loop one short.
    @Test func aStallAfterTheFirstStartIsNotTakenForFull() {
        let width = TestSupport.FullPool(priority: Task.currentPriority)
        let widthWasFull = width.isFull
        width.release()
        let held = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        nonisolated func hold() {
            held.signal()
            gate.wait()
        }
        Task.detached(priority: Task.currentPriority) { hold() }
        defer { gate.signal() }
        // The wait for a signal; the thread of the pool may need a moment while the first pool lets go.
        let net = TestSupport.scaled(.seconds(30)).components
        let limit = DispatchTime.now() + Double(net.seconds) + Double(net.attoseconds) / 1e18
        guard held.wait(timeout: limit) == .success else {
            Issue.record("the held task did not start")
            return
        }
        let releaser = Thread {
            // allow-wait: the stimulus, not a wait: a stall longer than the one-second probe of `FullPool`
            Thread.sleep(forTimeInterval: 1.5)
            gate.signal()
        }
        releaser.start()
        let pool = TestSupport.FullPool(priority: Task.currentPriority)
        defer { pool.release() }
        if widthWasFull, fitsCpuCount(width.blockers) {
            #expect(pool.blockers == width.blockers, "the stall after the first start was taken for a full pool")
        }
        note(widthWasFull)
    }

    /// A main-actor task in `sleepOnCallersActor` starts its sleep, ends after `fire()`, and `waitForEnd(of:)` sees
    /// it, all while the pool is full.
    @Test func aFiredSleepOnTheCallersActorEndsWhileThePoolIsFull() async throws {
        let debounce = ManualDebounce()
        let pool = TestSupport.FullPool(priority: Task.currentPriority)
        defer { pool.release() }
        var ended = false
        var seen = false
        let sleeper = Task {
            defer { ended = true }
            try await debounce.sleepOnCallersActor()
        }
        let waiter = Task {
            await TestSupport.waitForEnd(of: sleeper)
            seen = true
        }
        let started = await TestSupport.waitOffPool { debounce.started == 1 }
        debounce.fire()
        let endedInTime = await TestSupport.waitOffPool { ended }
        let seenInTime = await TestSupport.waitOffPool { seen }
        let wasFull = pool.isFull
        pool.release()

        #expect(started, "the sleep needed a pool thread to start")
        #expect(endedInTime, "the fired sleep needed a pool thread to return")
        #expect(seenInTime, "the wait for the task's end needed a pool thread")
        note(wasFull)
        await waiter.value
        try await sleeper.value
    }

    /// The same for a cancelled sleep.
    @Test func aCancelledSleepOnTheCallersActorEndsWhileThePoolIsFull() async {
        let debounce = ManualDebounce()
        let pool = TestSupport.FullPool(priority: Task.currentPriority)
        defer { pool.release() }
        var ended = false
        let sleeper = Task {
            defer { ended = true }
            try await debounce.sleepOnCallersActor()
        }
        let started = await TestSupport.waitOffPool { debounce.started == 1 }
        sleeper.cancel()
        let endedInTime = await TestSupport.waitOffPool { ended }
        let wasFull = pool.isFull
        pool.release()

        #expect(started, "the sleep needed a pool thread to start")
        #expect(endedInTime, "the cancelled sleep needed a pool thread to return")
        note(wasFull)
        await #expect(throws: CancellationError.self) { try await sleeper.value }
    }

    /// `waitForEnd(of:)` gives up at its net, with an issue, and cancels the task.
    @Test func aTaskThatDoesNotEndIsCancelledAtTheNet() async {
        let task = Task { await TestSupport.waitForCancellation() }
        var ended = true
        await withKnownIssue {
            ended = await TestSupport.waitForEnd(of: task, timeout: .milliseconds(100))
        }
        #expect(!ended)
        #expect(task.isCancelled)
    }
}

/// An actor whose executor a test blocks (`BlockedActorTests`). It runs on a thread of its own, so blocking it
/// holds that thread, not one of the cooperative pool (pklnx/dokumentum-legacy#164).
private actor BusyActor {
    private let executor = TestSupport.OwnThreadExecutor(name: "BusyActor")

    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    /// Blocks this actor's thread until `checkpoint` is released.
    func block(_ checkpoint: Checkpoint) {
        checkpoint.passBlocking()
    }

    /// Runs `wait` on this actor. The actor is blocked from the moment `wait` suspends: the task is
    /// this actor's next job, so the wait's safety net cannot take a turn before it.
    func blockOnceSuspended(
        _ checkpoint: Checkpoint, during wait: @Sendable (isolated BusyActor) async -> Bool
    ) async -> Bool {
        Task { block(checkpoint) }
        return await wait(self)
    }
}

/// State that only an asynchronous condition can read (`waitUntilChecksAnAsynchronousCondition`).
private actor Counter {
    private var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}

/// State that is not `Sendable`, owned by a main-actor test.
private final class MainActorFlag {
    var isSet = false
}
