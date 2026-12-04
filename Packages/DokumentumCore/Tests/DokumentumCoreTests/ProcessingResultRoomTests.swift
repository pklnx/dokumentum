import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// The real stage with plenty of room for its own checks, whose `availableFree()` (what the queue's result write and a
/// room wait read) is the test's function of the layer the stage wrote: 0 before and while the stage runs, the
/// layer's bytes once it returned (the stage's free-space seam drops by the layer, no time involved). It hands the
/// queue a fixed thumbnail, so the backfill's bytes are known.
final class ResultRoomStage: ProcessingStage {
    private struct State {
        var layer: Int64 = 0
        var calls = 0
    }

    private let inner: DocumentStage
    private let thumbnail: Data?
    private let state = Mutex(State())
    private let free: @Sendable (_ layer: Int64) -> TextLayer.Free?
    private let afterProcess: (@Sendable (_ layer: Int64) -> Void)?

    init(
        recognizer: any TextRecognizing = StubRecognizer.boxed(ProcessingResultRoomTests.lines),
        thumbnail: Data? = ProcessingResultRoomTests.thumbnail,
        afterProcess: (@Sendable (Int64) -> Void)? = nil,
        free: @escaping @Sendable (Int64) -> TextLayer.Free?
    ) {
        inner = DocumentStage(
            recognizer: recognizer, textLayer: TextLayer(availableCapacity: { _ in 1 << 40 }), workRoot: testWorkRoot)
        self.thumbnail = thumbnail
        self.free = free
        self.afterProcess = afterProcess
    }

    var layer: Int64 { state.withLock { $0.layer } }
    var calls: Int { state.withLock { $0.calls } }

    /// Forgets the last layer: the free space as it is before the next attempt writes one.
    func resetLayer() { state.withLock { $0.layer = 0 } }

    func process(pdfData: Data, progress: @escaping ProcessingProgress) async throws -> ProcessingResult {
        state.withLock {
            $0.calls += 1
            $0.layer = 0
        }
        var result = try await inner.process(pdfData: pdfData, progress: progress)
        let layer = Int64(result.layeredPDF?.count ?? 0)
        state.withLock { $0.layer = layer }
        afterProcess?(layer)
        result.thumbnail = thumbnail
        return result
    }

    func availableFree() -> TextLayer.Free? { free(layer) }
    func availableRoom() -> Int64? { availableFree()?.combined }
}

/// #61, part 1, S2: the processing result write reserves the room for the layer and the backfill thumbnail it stores
/// (`StoreRoom`), and without room defers as the stage's deferral does, with a room wait whose need and plain need are
/// what the next attempt needs (T5, T5r, T5h, T5w, T6). The documents are step 3's (`done` without text, no thumbnail),
/// so the re-queue pass records them for the thumbnail backfill; an image-only PDF gets a layer, a text PDF none.
struct ProcessingResultRoomTests {
    static let lines = ["Fälligkeit: 15.12.2026", "80331 München"]
    static let thumbnail = Data(repeating: 9, count: 4_000)
    static let thumbnailBytes = Int64(thumbnail.count)
    static let margin = TextLayer.roomMargin
    static let big: Int64 = 1 << 40

    static func free(_ bytes: Int64) -> TextLayer.Free { TextLayer.Free(important: bytes, plain: bytes) }

    /// A document's source: an image-only PDF (recognition, a layer) or a text PDF (no layer).
    enum Source: String, CaseIterable, CustomTestStringConvertible {
        case layer, thumbnailOnly
        var testDescription: String { rawValue }

        var pdf: Data {
            switch self {
            case .layer: TestPDF.makeImageOnly(pages: [ProcessingResultRoomTests.lines])
            case .thumbnailOnly: TestPDF.make(pages: ["Stadtwerke Musterstadt Rechnung"])
            }
        }
    }

    /// One test's store, document and queue.
    struct Setup {
        let store: ProcessingStore
        let id: UUID
        let source: Data
        let failures: ProcessingFailures
        let queue: ProcessingQueue
        let clock: TestClock
        let storeURL: URL
        let handOff: URL
    }

    /// A step-3 document of `source` with a hand-off of its bytes (the load maps it), and a queue with the re-queue
    /// pass, so the first run re-queues the document, records it for the backfill and processes it.
    static func setUp(
        _ source: Source, stage: ResultRoomStage, hooks: ProcessingQueue.Hooks = .init()
    ) throws -> Setup {
        let store = try ProcessingStore()
        let clock = TestClock()
        let pdf = source.pdf
        let id = try store.insert(stateRaw: "done", pageCount: 1, pdf: pdf)
        try store.edit(id) { document, _ in document.fileSize = pdf.count }
        let handOff = try #require(ProcessingHandOff(container: store.container))
        try handOff.makeFolder()
        let file = try #require(try store.row(id).fileInstanceID)
        let handOffURL = handOff.url(document: id, file: file)
        try pdf.write(to: handOffURL)
        let failures = store.failures(deviceA)
        let queue = ProcessingQueue(
            container: store.container, deviceID: deviceA, failures: failures, stage: stage,
            requeue: ProcessingRequeue(defaultsSuite: failures.defaultsSuite), matchingBudget: testMatchingBudget,
            watchdogSleep: ManualDebounce().sleep, now: clock.function, hooks: hooks)
        return Setup(
            store: store, id: id, source: pdf, failures: failures, queue: queue, clock: clock,
            storeURL: try #require(StoreRoom.storeURL(of: store.container)), handOff: handOffURL)
    }

    static func hasThumbnail(_ store: ProcessingStore, _ id: UUID) throws -> Bool {
        try ProcessingStore.fetch(id, in: ModelContext(store.container))?.thumbnail != nil
    }

    /// Nothing of the result was written, the document is `pending` again without a claim, its attempt was given back.
    static func expectNothingWritten(_ setup: Setup, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let row = try setup.store.row(setup.id)
        #expect(row.stateRaw == "pending", sourceLocation: sourceLocation)
        #expect(row.deviceID == "", sourceLocation: sourceLocation)
        #expect(row.claimedAt == nil, sourceLocation: sourceLocation)
        #expect(try setup.store.pdfData(of: setup.id) == setup.source, sourceLocation: sourceLocation)
        #expect(try setup.store.fileSize(of: setup.id) == setup.source.count, sourceLocation: sourceLocation)
        #expect(try !hasThumbnail(setup.store, setup.id), sourceLocation: sourceLocation)
        let text = try setup.store.text(of: setup.id)
        #expect(text.source == TextSource.none, sourceLocation: sourceLocation)
        #expect(text.text == "", sourceLocation: sourceLocation)
        #expect(setup.failures.count(for: setup.id) == 0, "the attempt was given back", sourceLocation: sourceLocation)
        #expect(StoreRoom.reserved(setup.storeURL) == 0, sourceLocation: sourceLocation)
    }

    // MARK: - T5

    /// T5 (#61): an image-only document with a layer (L) and a backfill thumbnail (T); the stage's free space is plenty
    /// for its own checks and L + T + margin − 1 at the result write. The document is `pending` again with its claim
    /// released, `pdfData`, `fileSize`, the thumbnail link and the text unchanged, the attempt counter unchanged,
    /// `deferred == 1`, the room wait's need `TextLayer.need(source: max(source, L)) + T` and its plain need 2 ×
    /// max(source, L) + T, and the hand-off kept. At the line it is saved, layered and the thumbnail linked.
    /// *Counter-proofs:* without the check the layer is stored; the check after `failures.succeed` fails the counter;
    /// a need of the source only (the layer here is larger than the source) fails the need; a need without the
    /// thumbnail fails it; a plain need of L + T (the layer's work file left out) fails the plain need.
    @Test(arguments: [false, true])
    func aResultWriteWithoutRoomDefers(atTheLine: Bool) async throws {
        let t = Self.thumbnailBytes
        let stage = ResultRoomStage { layer in
            layer > 0 ? Self.free(layer + t + Self.margin - (atTheLine ? 0 : 1)) : Self.free(Self.big)
        }
        let setup = try Self.setUp(.layer, stage: stage)
        defer { setup.store.remove() }

        let report = await setup.queue.run()

        let layer = stage.layer
        try #require(layer > 0, "the stage wrote a layer")
        #expect(
            layer > Int64(setup.source.count), "the layer is larger than its source (\(layer) ≤ \(setup.source.count))")
        if atTheLine {
            #expect(report.deferred == 0)
            #expect(report.done == 1)
            #expect(report.layered == 1)
            #expect(report.thumbnailsBackfilled == 1)
            #expect(try setup.store.pdfData(of: setup.id)?.count == Int(layer))
            #expect(try Self.hasThumbnail(setup.store, setup.id))
            #expect(StoreRoom.reserved(setup.storeURL) == 0)
            return
        }
        #expect(report.deferred == 1)
        #expect(report.done == 0)
        try Self.expectNothingWritten(setup)
        let larger = max(Int64(setup.source.count), layer)
        let wait = try #require(setup.queue.roomWaits.wait(for: setup.id))
        #expect(wait.need == TextLayer.need(source: Int(larger)) + t)
        #expect(wait.plainNeed == 2 * larger + t)
        #expect(FileManager.default.fileExists(atPath: setup.handOff.path(percentEncoded: false)), "the hand-off stays")
    }

    // MARK: - T5r

    /// T5r (#61, B1, S2): the test holds R bytes on the same store; at the result write free = L + T + margin + R − 1
    /// defers, + R saves. *Counter-proof:* a result write that checks without subtracting reservations saves in the
    /// first case.
    @Test(arguments: [false, true])
    func aResultWriteCountsAnotherReservation(atTheLine: Bool) async throws {
        let t = Self.thumbnailBytes
        let held: Int64 = 7 << 20
        let stage = ResultRoomStage { layer in
            layer > 0 ? Self.free(layer + t + Self.margin + held - (atTheLine ? 0 : 1)) : Self.free(Self.big)
        }
        let setup = try Self.setUp(.layer, stage: stage)
        defer { setup.store.remove() }
        let other = try #require(StoreRoom.reserve(store: setup.storeURL, bytes: held) { nil })
        defer { other.release() }

        let report = await setup.queue.run()

        #expect(report.deferred == (atTheLine ? 0 : 1))
        #expect(report.done == (atTheLine ? 1 : 0))
        #expect(StoreRoom.reserved(setup.storeURL) == held, "only the test's own reservation is left")
    }

    // MARK: - T5h

    struct CheckFailed: Error {}

    /// T5h (#61, B1, S2): `hooks.beforeCheck(.result)`, which runs inside `write(.result …)` before its save, sees
    /// `StoreRoom.reserved(store) == L + T`; afterwards it is 0. A second case throws from that hook (the write fails):
    /// afterwards 0. Once with a layer and once thumbnail only. *Counter-proofs:* releasing before the write gives 0 in
    /// the hook; no release on the throw path leaves L + T reserved.
    @Test(arguments: Source.allCases, [false, true])
    func theResultWriteHoldsItsReservationThroughTheSave(_ source: Source, hookThrows: Bool) async throws {
        let stage = ResultRoomStage { _ in Self.free(Self.big) }
        let seen = Mutex<Int64?>(nil)
        let storeURL = Mutex<URL?>(nil)
        let hooks = ProcessingQueue.Hooks(beforeCheck: { kind in
            guard kind == .result, let url = storeURL.withLock({ $0 }) else { return }
            seen.withLock { $0 = StoreRoom.reserved(url) }
            if hookThrows { throw CheckFailed() }
        })
        let setup = try Self.setUp(source, stage: stage, hooks: hooks)
        defer { setup.store.remove() }
        storeURL.withLock { $0 = setup.storeURL }

        let report = await setup.queue.run()

        if source == .layer { try #require(stage.layer > 0) } else { #expect(stage.layer == 0) }
        #expect(seen.withLock { $0 } == stage.layer + Self.thumbnailBytes, "held through the write")
        #expect(StoreRoom.reserved(setup.storeURL) == 0, "released after the write")
        #expect(report.done == (hookThrows ? 0 : 1))
    }

    // MARK: - T5w

    /// T5w (Q1), thumbnail only: a document deferred at the result write has the plain need P = T. After `retryAt`,
    /// with the combined figure above the need and plain = P − 1, the wait does not end (`waiting`, no load); with
    /// plain = P it ends and the document is processed. *Counter-proof:* a wait that reads the combined figure only
    /// ends at P − 1 (one load).
    @Test func theRoomWaitNeedsThePlainFigure() async throws {
        let t = Self.thumbnailBytes
        let plain = Mutex<Int64>(t - 1)
        let stage = ResultRoomStage { _ in TextLayer.Free(important: Self.big, plain: plain.withLock { $0 }) }
        let loads = Mutex(0)
        let setup = try Self.setUp(
            .thumbnailOnly, stage: stage, hooks: ProcessingQueue.Hooks(willLoad: { _ in loads.withLock { $0 += 1 } }))
        defer { setup.store.remove() }

        #expect(await setup.queue.run().deferred == 1)
        let wait = try #require(setup.queue.roomWaits.wait(for: setup.id))
        #expect(wait.plainNeed == t)
        loads.withLock { $0 = 0 }
        setup.clock.advance(by: ProcessingQueue.roomRetry)

        let short = await setup.queue.run()
        #expect(short.waiting == 1)
        #expect(loads.withLock { $0 } == 0, "no load below the plain need")

        plain.withLock { $0 = t }
        setup.clock.advance(by: ProcessingQueue.roomRetry)
        let found = await setup.queue.run()
        #expect(found.done == 1)
        #expect(found.thumbnailsBackfilled == 1)
        #expect(setup.queue.roomWaits.wait(for: setup.id) == nil)
    }

    /// T5w, an entry without `plainNeed`, written as an older build writes it (`need` and `retryAt` only): it reads as
    /// `nil` and ends on the combined figure alone: the plain figure is 0 when the wait is checked (no layer yet), and
    /// just the layer's bytes when the result is saved. *Counter-proof:* treating a missing plain need as a refusal
    /// (requiring it) keeps the document waiting.
    @Test func anOldRoomWaitEndsOnTheCombinedFigure() async throws {
        let stage = ResultRoomStage(thumbnail: nil) { layer in TextLayer.Free(important: Self.big, plain: layer) }
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insert()
        let failures = store.failures(deviceA)
        let defaults = try #require(UserDefaults(suiteName: failures.defaultsSuite))
        defaults.set(
            [id.uuidString: ["need": NSNumber(value: Int64(1 << 30)), "retryAt": clock.now]],
            forKey: ProcessingRoomWaits.defaultsKey)
        let queue = store.queue(deviceA, failures: failures, stage: stage, clock: clock)
        let wait = try #require(queue.roomWaits.wait(for: id))
        #expect(wait.plainNeed == nil)

        let report = await queue.run()

        #expect(report.done == 1, "the combined figure alone ended the wait")
        #expect(queue.roomWaits.wait(for: id) == nil)
    }

    /// T5w, the layer case (revision 2, B1): a document with a layer L and a backfill thumbnail T, deferred at the
    /// result write (plain L + T − 1 there), so P = 2 × max(source, L) + T. The stage's free space drops by L once the
    /// stage wrote the layer. With plain = P − 1 (combined large) the wait does not end (no load); with plain = P it
    /// ends, the stage writes the layer, the result write sees plain − L ≥ L + T and saves: layered, thumbnail linked,
    /// no deferral in that run and no new room wait. *Counter-proof:* a plain need of L + T ends the wait at P − 1
    /// (one load), and the OCR runs again.
    @Test func theRoomWaitLeavesRoomForTheNextLayer() async throws {
        let t = Self.thumbnailBytes
        // The plain figure before the stage wrote its layer; the stage's write takes L of it.
        let base = Mutex<Int64>(Self.big)
        let stage = ResultRoomStage(
            afterProcess: { layer in
                // The first attempt: refused at the result write by the plain figure alone.
                base.withLock { if $0 == Self.big { $0 = 2 * layer + t - 1 } }
            },
            free: { layer in TextLayer.Free(important: Self.big, plain: base.withLock { $0 } - layer) })
        let loads = Mutex(0)
        let setup = try Self.setUp(
            .layer, stage: stage, hooks: ProcessingQueue.Hooks(willLoad: { _ in loads.withLock { $0 += 1 } }))
        defer { setup.store.remove() }

        #expect(await setup.queue.run().deferred == 1)
        let layer = stage.layer
        try #require(layer > 0)
        let p = 2 * max(Int64(setup.source.count), layer) + t
        #expect(setup.queue.roomWaits.wait(for: setup.id)?.plainNeed == p)
        stage.resetLayer()
        loads.withLock { $0 = 0 }

        base.withLock { $0 = p - 1 }
        setup.clock.advance(by: ProcessingQueue.roomRetry)
        let short = await setup.queue.run()
        #expect(short.waiting == 1)
        #expect(loads.withLock { $0 } == 0, "no load, no OCR below P")
        #expect(stage.calls == 1)

        base.withLock { $0 = p }
        setup.clock.advance(by: ProcessingQueue.roomRetry)
        let found = await setup.queue.run()
        #expect(found.deferred == 0)
        #expect(found.done == 1)
        #expect(found.layered == 1)
        #expect(found.thumbnailsBackfilled == 1)
        #expect(stage.calls == 2)
        #expect(setup.queue.roomWaits.wait(for: setup.id) == nil)
    }

    // MARK: - T6

    /// T6 (#61, N2): a text document (no layer) with a backfill thumbnail T; free = T + margin − 1 at the result write:
    /// deferred, nothing written, the wait's need T + margin and its plain need T (not 2 × the source + margin). With
    /// T + margin after `retryAt`, the next run writes the text and the thumbnail. *Counter-proofs:* checking only when
    /// there is a layer writes at once; a need of `TextLayer.need(source:)` fails the need.
    @Test func aThumbnailBackfillWithoutRoomDefers() async throws {
        let t = Self.thumbnailBytes
        let free = Mutex<Int64>(t + Self.margin - 1)
        let stage = ResultRoomStage { _ in Self.free(free.withLock { $0 }) }
        let setup = try Self.setUp(.thumbnailOnly, stage: stage)
        defer { setup.store.remove() }

        let first = await setup.queue.run()

        #expect(first.deferred == 1)
        try Self.expectNothingWritten(setup)
        let wait = try #require(setup.queue.roomWaits.wait(for: setup.id))
        #expect(wait.need == t + Self.margin)
        #expect(wait.plainNeed == t)

        free.withLock { $0 = t + Self.margin }
        setup.clock.advance(by: ProcessingQueue.roomRetry)
        let second = await setup.queue.run()
        #expect(second.done == 1)
        #expect(second.thumbnailsBackfilled == 1)
        #expect(try setup.store.text(of: setup.id).source == .pdfText)
        #expect(try Self.hasThumbnail(setup.store, setup.id))
    }
}
