import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// What part 2 adds to the indexer (pklnx/dokumentum-legacy#13, part 2): the system's re-index requests return only once a pass that started
/// after them has ended, its state written (N8), and the setting changes nothing when it is set to its own value (pklnx/dokumentum-legacy#226
/// review, N3). Every test uses `InMemorySpotlightIndex`.
struct SpotlightIndexerAcknowledgementTests {
    /// Runs a call that must wait on its own task, and says when it came back.
    final class Caller: Sendable {
        let returned = TestSignal()

        init(_ call: @escaping @Sendable () async -> Void) {
            let returned = returned
            Task {
                await call()
                returned.fire()
            }
        }
    }

    /// `reindexAllAndWait()` returns only after the full pass it asked for has ended: while that pass is held after its
    /// last state write, the caller has not returned; after the release it has, and the state lists every document.
    @Test func reindexAllAndWaitReturnsAfterThePassHasWrittenItsState() async throws {
        let held = Checkpoint()
        defer { held.release() }
        let armed = Armed()
        let passes = PassSignal()
        let hooks = SpotlightIndexer.Hooks(afterPass: { report in
            if armed.isOn, report.full != nil { await held.pass() }
            passes.ended.fire()
        })
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert(count: 3, in: harness.container)
        let indexer = harness.indexer(hooks: hooks)
        defer { indexer.stop() }
        indexer.start()
        await passes.ended.wait()
        armed.turnOn()

        let caller = Caller { await indexer.reindexAllAndWait() }
        await held.reached()
        // The pass's state is written (the hook runs after the last write), but the pass has not ended yet.
        #expect(harness.state.state?.fingerprints.count == ids.count)
        #expect(await indexer.waitingCallers == 1, "returned before the pass it asked for ended")
        held.release()
        await caller.returned.wait()
        #expect(await indexer.reports.last?.full == .requested)
        #expect(harness.fingerprinted() == Set(ids))
    }

    /// `refreshAndWait(identifiers:)` returns only after the pass that deleted a gone identifier (a stale result) and
    /// pushed a live one has ended.
    @Test func refreshAndWaitReturnsAfterTheItemsArePushedOrDeleted() async throws {
        let held = Checkpoint()
        defer { held.release() }
        let armed = Armed()
        let passes = PassSignal()
        let hooks = SpotlightIndexer.Hooks(afterPass: { report in
            if armed.isOn, report.deleted > 0 { await held.pass() }
            passes.ended.fire()
        })
        let harness = try SpotlightHarness()
        let ids = try SpotlightStore.insert(count: 1, in: harness.container)
        let indexer = harness.indexer(hooks: hooks)
        defer { indexer.stop() }
        indexer.start()
        await passes.ended.wait()
        await harness.index.clearCalls()
        armed.turnOn()
        let gone = UUID()
        let caller = Caller { await indexer.refreshAndWait(identifiers: [ids[0], gone]) }
        await held.reached()
        #expect(await indexer.waitingCallers == 1, "returned before the pass it asked for ended")
        held.release()
        await caller.returned.wait()
        #expect(await harness.deleted() == [gone])
        #expect(await harness.pushed() == [ids[0]])
    }

    /// An indexer that is not running (never started, or stopped) never keeps a caller waiting.
    @Test func aWaitOnAnIndexerThatIsNotRunningReturns() async throws {
        let harness = try SpotlightHarness()
        let idle = harness.indexer()
        await idle.reindexAllAndWait()
        await idle.refreshAndWait(identifiers: [UUID()])

        let passes = PassSignal()
        let stopped = harness.indexer(hooks: passes.hooks)
        stopped.start()
        await passes.ended.wait()
        stopped.stop()
        await stopped.reindexAllAndWait()
    }

    /// A caller that waits for a pass when the indexer stops is released by the loop's end (pklnx/dokumentum-legacy#231 review B, N3): the pass
    /// it waits for never comes.
    @Test func aWaitingCallerIsReleasedWhenTheIndexerStops() async throws {
        let held = Checkpoint()
        defer { held.release() }
        let hooks = SpotlightIndexer.Hooks(afterPass: { _ in await held.pass() })
        let harness = try SpotlightHarness()
        try SpotlightStore.insert(count: 1, in: harness.container)
        let indexer = harness.indexer(hooks: hooks)
        indexer.start()
        await held.reached()
        // The launch pass is held; this caller waits for the pass after it.
        let caller = Caller { await indexer.reindexAllAndWait() }
        try await TestSupport.waitUntil(asynchronously: { await indexer.waitingCallers == 1 })
        indexer.stop()
        held.release()
        await caller.returned.wait()
        #expect(await indexer.waitingCallers == 0)
        #expect(await indexer.reports.count == 1, "the pass it waited for never ran")
    }

    /// pklnx/dokumentum-legacy#226 review, N3: `setEnabled(true)` while the setting is on is no event: no `deleteAll`, no full pass.
    @Test func turningOnWhileOnChangesNothing() async throws {
        let harness = try SpotlightHarness()
        try SpotlightStore.insert(count: 2, in: harness.container)
        let indexer = harness.indexer()
        #expect(await indexer.runPass().full == .noState)
        let generation = harness.state.state?.generation
        await harness.index.clearCalls()

        await indexer.setEnabled(true)
        let report = await indexer.runPass()
        #expect(report.full == nil)
        #expect(await harness.index.count(of: .deleteAll) == 0)
        #expect(harness.state.state?.generation == generation)

        // Off while off is no event either: the removal ran once.
        await indexer.setEnabled(false)
        #expect(await indexer.runPass().outcome == .disabled)
        await harness.index.clearCalls()
        await indexer.setEnabled(false)
        #expect(await indexer.runPass().outcome == .disabled)
        #expect(await harness.index.calls.isEmpty)
    }
}
