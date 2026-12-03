import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The scans decide by the pick among all copies (pklnx/dokumentum-legacy#339, part 1b-W of #32; B1 of the plan review, tests 2 and 3):
/// `ProcessingQueue.scan`, `ProcessingRequeue.scan`, `forgetCounters` and `OpenDocuments` read the pick's state, so a
/// hidden open copy causes no work and the write meets the row the decision was made on. The pick is the copy modified
/// last; in every fixture it also has the later `createdAt` and the larger token, so a reader that picks by the oldest
/// `createdAt`, the smaller token or the store's first row picks the other copy.
struct CopyScanTests {
    /// The hidden copy, inserted first, and the pick, inserted second.
    private static func hidden(_ change: (inout CopySpec) -> Void = { _ in }) -> CopySpec {
        CopySpec(
            "Hidden", token: copyToken(1), modifiedAt: processingStart.addingTimeInterval(100),
            createdAt: processingStart
        ).with(change)
    }

    private static func pick(_ change: (inout CopySpec) -> Void = { _ in }) -> CopySpec {
        CopySpec(
            "Pick", token: copyToken(2), modifiedAt: processingStart.addingTimeInterval(200),
            createdAt: processingStart.addingTimeInterval(60)
        ).with(change)
    }

    /// The pick is `done`; the other copy is `pending` with this device's fresh claim, which is what the importer writes.
    private static func hiddenOpenCopy() -> [CopySpec] {
        [
            hidden {
                $0.device = deviceA
                $0.claimedAt = processingStart
            },
            pick {
                $0.stateRaw = "done"
                $0.textSource = .vision
            },
        ]
    }

    // MARK: Test 3, the processing scan

    @Test func aHiddenOpenCopyOffersNothingAndRunsNoStage() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try TestSupport.insertCopies(Self.hiddenOpenCopy(), into: store.container)
        let failures = store.failures(deviceA)
        let stage = TestStage()
        let queue = store.queue(deviceA, failures: failures, stage: stage, clock: clock)

        #expect(try ProcessingQueue.scan(in: store.container).isEmpty)
        let first = await queue.run()
        let second = await queue.run()

        #expect(stage.count == 0, "the stage ran for a hidden open copy")
        #expect(first.done == 0 && second.done == 0)
        let rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows["Pick"]?.stateRaw == "done" && rows["Hidden"]?.stateRaw == "pending")
        #expect(rows["Hidden"]?.deviceID == deviceA, "nothing was written")

        #expect(try OpenDocuments.count(in: store.container) == 0)
        #expect(try OpenDocuments.count(in: store.container, among: [id]) == 0)
    }

    @Test func forgetCountersDropsADocumentWhosePickIsDone() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try TestSupport.insertCopies(Self.hiddenOpenCopy(), into: store.container)
        let failures = store.failures(deviceA)
        _ = failures.begin(id, at: clock.now)
        #expect(failures.documents == [id])

        try ProcessingQueue.forgetCounters(
            [failures], sightings: ClaimSightings(defaultsSuite: nil), in: store.container)

        #expect(failures.documents.isEmpty, "the pick is done: the counters go")
    }

    @Test func forgetCountersKeepsADocumentWhosePickIsOpen() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try TestSupport.insertCopies(
            [Self.hidden { $0.stateRaw = "done" }, Self.pick { $0.device = deviceA }], into: store.container)
        let failures = store.failures(deviceA)
        _ = failures.begin(id, at: clock.now)

        try ProcessingQueue.forgetCounters(
            [failures], sightings: ClaimSightings(defaultsSuite: nil), in: store.container)

        #expect(failures.documents == [id], "the pick is open: the counters stay")
    }

    /// The reverse: the pick is `pending`, the other copy `done`. The scan offers it with the **pick's** state, the run
    /// processes it, and the result write saves.
    @Test func aPendingPickIsOfferedWithItsOwnStateAndProcessed() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let specs = [
            Self.hidden { $0.stateRaw = "done" },
            Self.pick {
                $0.device = deviceA
                $0.claimedAt = processingStart
            },
        ]
        let id = try TestSupport.insertCopies(specs, into: store.container)

        let candidates = try ProcessingQueue.scan(in: store.container)
        #expect(candidates.map(\.instanceID) == [id])
        #expect(candidates.first?.stateRaw == "pending")
        #expect(candidates.first?.input.state == .pending && candidates.first?.input.deviceID == deviceA)
        #expect(try OpenDocuments.count(in: store.container) == 1)

        let stage = TestStage()
        let report = await store.queue(deviceA, stage: stage, clock: clock).run()

        #expect(report.done == 1 && stage.count == 1, "\(report)")
        let rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows["Pick"]?.stateRaw == "done")
    }

    // MARK: Test 3, the re-queue scan

    @Test func theRequeueScanOffersNothingWhenThePickHasATextSource() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let specs = [
            Self.hidden {
                $0.stateRaw = "done"
                $0.textSource = .none
            },
            Self.pick {
                $0.stateRaw = "done"
                $0.textSource = .vision
            },
        ]
        let id = try TestSupport.insertCopies(specs, into: store.container)

        #expect(try ProcessingRequeue.scan(in: store.container).isEmpty)
        let report = ProcessingRequeue(defaultsSuite: store.failures(deviceA).defaultsSuite)
            .run(in: store.container, deviceID: deviceA, now: clock.now)

        #expect(report.requeued == 0 && report.changed == 0, "requeue was called: \(report)")
        #expect(try TestSupport.rows(of: id, in: store.container)["Hidden"]?.stateRaw == "done")
    }

    @Test func theRequeueScanOffersAPickWithoutATextSource() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let specs = [
            Self.hidden {
                $0.stateRaw = "done"
                $0.textSource = .vision
            },
            Self.pick {
                $0.stateRaw = "done"
                $0.textSource = .none
            },
        ]
        let id = try TestSupport.insertCopies(specs, into: store.container)

        #expect(try ProcessingRequeue.scan(in: store.container) == [id])
    }

    // MARK: Test 2, the order across documents

    /// Three documents, the pick's `createdAt` order differs from the `instanceID` order, and one document's hidden copy
    /// is older than the others: a document keeps the position of its pick. *Counter-proof:* `instanceID` order, or the
    /// oldest copy's `createdAt`, fails it.
    @Test func theScansListOneRowPerDocumentInCreatedAtOrderOfThePick() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        func id(_ number: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))! }
        let start = processingStart
        // Created in the order y, z, x; the instanceIDs sort x, y, z.
        try TestSupport.insertCopies(
            [CopySpec("y", token: copyToken(1), createdAt: start)], into: store.container, instanceID: id(2))
        try TestSupport.insertCopies(
            [
                CopySpec("z old", token: copyToken(1), modifiedAt: start, createdAt: start.addingTimeInterval(-5)),
                CopySpec(
                    "z", token: copyToken(2), modifiedAt: start.addingTimeInterval(50),
                    createdAt: start.addingTimeInterval(10)),
            ], into: store.container, instanceID: id(3))
        try TestSupport.insertCopies(
            [CopySpec("x", token: copyToken(1), createdAt: start.addingTimeInterval(20))], into: store.container,
            instanceID: id(1))

        #expect(try ProcessingQueue.scan(in: store.container).map(\.instanceID) == [id(2), id(3), id(1)])

        let done = try ModelContext(store.container).fetch(FetchDescriptor<Document>())
        #expect(done.count == 4)
        let context = ModelContext(store.container)
        for document in try context.fetch(FetchDescriptor<Document>()) {
            document.processingStateRaw = "done"
            document.textSource = .none
        }
        try context.save()
        #expect(try ProcessingRequeue.scan(in: store.container) == [id(2), id(3), id(1)])
    }
}
