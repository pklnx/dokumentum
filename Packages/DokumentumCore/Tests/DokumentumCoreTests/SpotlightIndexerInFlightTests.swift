import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// A batch that began and did not end successfully (pklnx/dokumentum-legacy#231 review A, N1; maintainer decision Q5): the header does not say
/// that its items were not journaled, so the engine notes its identifiers as in flight before the batch begins, and the
/// next pass asks for them again. A trashed document must not stay in Spotlight. Each test runs on the in-memory index
/// both as it stages a batch (`journalsEachCall: false`) and as the header reads literally (`true`: `index` and
/// `delete` take effect at once, the end only handles the client state). Review A's probes P1 and P2.
struct SpotlightIndexerInFlightTests {
    /// P1. A batch's end fails (not a mismatch) after its `index` succeeded; one of its documents is trashed before the
    /// next good pass, which removes its item.
    @Test(arguments: [false, true])
    func aFailedEndThenATrashedDocumentLeavesNoItem(journalsEachCall: Bool) async throws {
        let failing = HookSwitch()
        let harness = try SpotlightHarness(
            index: InMemorySpotlightIndex(journalsEachCall: journalsEachCall, hook: failing.hook))
        try SpotlightStore.insert(count: 2, in: harness.container)
        let indexer = harness.indexer()
        #expect(await indexer.runPass().outcome == .done)

        let late = try SpotlightStore.insert(count: 3, in: harness.container)
        failing.fail([.endBatch])
        #expect(await indexer.runPass().outcome == .failed)
        failing.clear()
        #expect(Set(harness.state.state?.inFlight ?? []) == Set(late.map(\.uuidString)), "noted before the batch")

        try SpotlightStore.trash(late[0], in: harness.container)
        #expect(await indexer.runPass().outcome == .done)
        let items = await harness.items()
        #expect(items[late[0]] == nil, "a trashed document is still in Spotlight")
        #expect(items[late[1]] != nil && items[late[2]] != nil)
        #expect(harness.state.state?.inFlight == nil, "cleared once its batches ended")
        #expect(harness.fingerprinted() == Set(items.keys))
    }

    /// P2. The app quits (the indexer stops) while a batch's `index` is held, so the batch is abandoned. The next launch
    /// trashes the document before its first pass, which removes its item: the in-flight note is in the state file, so
    /// it survives the quit.
    @Test(arguments: [false, true])
    func anAbandonedBatchThenATrashedDocumentLeavesNoItem(journalsEachCall: Bool) async throws {
        let held = Checkpoint()
        defer { held.release() }
        let armed = Armed()
        let harness = try SpotlightHarness(
            index: InMemorySpotlightIndex(
                journalsEachCall: journalsEachCall,
                hook: { call in
                    if armed.isOn, call.operation == .index { await held.pass() }
                }))
        try SpotlightStore.insert(count: 1, in: harness.container)
        #expect(await harness.indexer().runPass().outcome == .done)

        let late = try SpotlightStore.insert(count: 2, in: harness.container)
        armed.turnOn()
        let passes = PassSignal()
        let quitting = harness.indexer(hooks: passes.hooks)
        quitting.start()
        await held.reached()
        quitting.stop()
        held.release()
        await passes.ended.wait()
        #expect(await harness.index.batchViolations == 0)

        // The next launch.
        try SpotlightStore.trash(late[0], in: harness.container)
        await harness.index.setHook(nil)
        #expect(await harness.indexer().runPass().outcome == .done)
        let items = await harness.items()
        #expect(items[late[0]] == nil, "a trashed document is still in Spotlight")
        #expect(items[late[1]] != nil)
        #expect(harness.state.state?.inFlight == nil)
        #expect(await harness.index.batchViolations == 0)
    }
}
