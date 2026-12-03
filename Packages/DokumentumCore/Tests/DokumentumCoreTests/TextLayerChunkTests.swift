import CoreGraphics
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import PDFKit
import Synchronization
import Testing

@testable import DokumentumCore

/// What a text layer reported as it was written (`TextLayer.Event`), from any thread.
final class LayerEvents: Sendable {
    private let events = Mutex<[TextLayer.Event]>([])
    private let action: (@Sendable (TextLayer.Event) -> Void)?

    init(_ action: (@Sendable (TextLayer.Event) -> Void)? = nil) {
        self.action = action
    }

    var record: @Sendable (TextLayer.Event) -> Void {
        { event in
            self.events.withLock { $0.append(event) }
            self.action?(event)
        }
    }

    var all: [TextLayer.Event] { events.withLock { $0 } }

    var contextsMade: [Int] { all.compactMap { if case .contextMade(let chunk) = $0 { chunk } else { nil } } }
    var joined: [Int] { all.compactMap { if case .joined(let chunk) = $0 { chunk } else { nil } } }
    var walked: [Int] { all.compactMap { if case .walked(let objects) = $0 { objects } else { nil } } }
}

/// The free space a test gives the layer, by rule: a number, or the work folder's bytes + 64 MiB − 1 once `low` is
/// set (just below the running check's line, D1), counted per read.
final class RoomSeam: Sendable {
    private struct State {
        var free: Int64
        var low = false
        var reads = 0
        /// From this read on (from 1), `0`.
        var fullFromRead: Int?
    }

    private let state: Mutex<State>

    init(free: Int64 = 1 << 40, fullFromRead: Int? = nil) {
        state = Mutex(State(free: free, fullFromRead: fullFromRead))
    }

    func setLow() { state.withLock { $0.low = true } }
    func set(free: Int64) { state.withLock { $0.free = free } }
    var reads: Int { state.withLock { $0.reads } }

    var capacity: TextLayer.Capacity {
        { url in
            self.state.withLock { state in
                state.reads += 1
                if let full = state.fullFromRead, state.reads >= full { return 0 }
                if state.low { return TextLayer.workBytes(in: url) + TextLayer.roomMargin - 1 }
                return state.free
            }
        }
    }
}

/// The text layer in chunk files (#44, part 1, plan tests 3, 4, 12 to 15, and E2 of the option B review).
extension TextLayerTests {
    /// `pages` raw pages with a bar, no text of their own.
    static func bars(_ pages: Int, last: TestPDF.RawPage = .bar()) -> Data {
        TestPDF.makeRaw(pages: Array(repeating: TestPDF.RawPage.bar(), count: pages - 1) + [last])
    }

    // MARK: - Test 3

    /// Plan test 3: through the events of the redraw's Quartz contexts, a 20-page layer draws at most 8 pages into a
    /// context, and each context is closed before the next one is made: 3 contexts. *Counter-proof:* one context for
    /// all pages fails.
    @Test func theRedrawClosesEachChunk() throws {
        let source = Self.bars(20)
        let events = LayerEvents()

        let outcome = try Self.apply(TextLayer(events: events.record), source, lines: try Self.lines(for: source))

        guard case .layered = outcome else {
            Issue.record("not layered: \(outcome)")
            return
        }
        var open: Int?
        var drawn = 0
        for event in events.all {
            switch event {
            case .contextMade(let chunk):
                #expect(open == nil, "context \(chunk) made while \(open ?? -1) was open")
                open = chunk
                drawn = 0
            case .pageDrawn(let chunk):
                #expect(open == chunk)
                drawn += 1
                #expect(drawn <= ProcessingChunk.pages, "more than 8 pages in one context")
            case .contextClosed(let chunk, _):
                #expect(open == chunk)
                open = nil
            default:
                break
            }
        }
        #expect(open == nil)
        #expect(events.contextsMade == [0, 1, 2])
    }

    // MARK: - Test 4

    /// Plan test 4: the `Data` the result write hands to the file record is file-backed (mapped), as long as the
    /// stored `fileSize` and byte-equal to the stored `pdfData`; it passes `PDFStructureCheck`, and the work root is
    /// empty after the run. *Counter-proofs:* the layered file read without `.alwaysMapped`; the redraw into
    /// `NSMutableData` handed straight to the write.
    @Test func theLayerIsAFileAndGoesToTheStoreMapped() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let source = TestPDF.makeImageOnly(pages: [Self.lines, ["Seite 2"]])
        let id = try store.insert(device: deviceA, claimedAt: clock.now, pdf: source)
        let handed = Mutex<[Data]>([])
        let workRoot = try TestSupport.makeTemporaryDirectory()
        let hooks = ProcessingQueue.Hooks(layerWillStore: { data in handed.withLock { $0.append(data) } })
        let stage = DocumentStage(recognizer: StubRecognizer.boxed(Self.lines), workRoot: workRoot)

        let report = await store.queue(deviceA, stage: stage, clock: clock, hooks: hooks).run()

        #expect(report.layered == 1)
        let data = try #require(handed.withLock { $0.count == 1 ? $0.first : nil }, "handed to the store once")
        #expect(TestSupport.isFileBacked(data), "the store got the layered file, mapped")
        #expect(try store.fileSize(of: id) == data.count)
        #expect(try store.pdfData(of: id) == data)
        #expect(PDFStructureCheck.joinedProblems(in: data, rotations: [0, 0]) == [])
        #expect(TestSupport.entries(in: workRoot) == [], "the work folder is gone")
    }

    // MARK: - Test 12

    /// Where the room runs out in test 12.
    enum Shortage: String, CaseIterable, CustomTestStringConvertible {
        case beforeTheRedraw, duringTheRedraw, duringTheJoin, outOfSpace, ioError
        var testDescription: String { rawValue }
    }

    /// Plan test 12 (N13, D1, the option B addendum): a 20-page layer (3 chunks) whose room runs out
    /// - before the redraw (the room below 2 × the source + 64 MiB after the check before the text): `.noRoom`, no
    ///   chunk drawn;
    /// - during the redraw: after chunk 2 is drawn the room is one byte below the work folder's bytes (both chunk
    ///   files) + 64 MiB, more than `layered.pdf` alone (empty then) + 64 MiB: `.noRoom`, chunk 3 never drawn;
    /// - during the join, against the same line: `.noRoom`, chunk 3 never joined;
    /// - a joiner output that throws `ENOSPC`: `.noRoom`; one that throws `EIO`: `.rewriteFailed`.
    ///
    /// Through the queue the stored `pdfData` is unchanged and the work root is empty; a `.noRoom` defers the
    /// document (`pending`), `EIO` finishes it `done` with its text. *Counter-proofs:* without the first check the
    /// first case is layered; counting only `layered.pdf` the second case draws chunk 3; with no check during the
    /// join the third is layered; every write error as `.rewriteFailed` fails `outOfSpace`; every write error as
    /// `.noRoom` fails `ioError`.
    @Test(arguments: Shortage.allCases)
    func withoutRoomTheStoredBytesStay(_ shortage: Shortage) async throws {
        let source = Self.bars(20)
        let need = 2 * Int64(source.count) + TextLayer.roomMargin
        func layer() -> (TextLayer, LayerEvents, RoomSeam) {
            // The stage reads the room once before the text; `apply` reads it before the redraw.
            let room = RoomSeam(fullFromRead: shortage == .beforeTheRedraw ? 2 : nil)
            let events = LayerEvents { event in
                switch (shortage, event) {
                case (.duringTheRedraw, .contextClosed(1, _)), (.duringTheJoin, .joined(1)): room.setLow()
                default: break
                }
            }
            let open: PDFWriter.Opener = { url in
                switch shortage {
                case .outOfSpace: throw POSIXError(.ENOSPC)
                case .ioError: throw POSIXError(.EIO)
                default: return try PDFWriter.createFile(url)
                }
            }
            return (TextLayer(availableCapacity: room.capacity, events: events.record, openOutput: open), events, room)
        }

        let (textLayer, events, room) = layer()
        if shortage == .beforeTheRedraw { _ = room.capacity(testWorkRoot) }
        let outcome = try Self.apply(textLayer, source, lines: try Self.lines(for: source))

        switch shortage {
        case .beforeTheRedraw:
            #expect(outcome == .kept(.noRoom(need: need)))
            #expect(events.contextsMade == [], "no chunk drawn")
        case .duringTheRedraw:
            guard case .kept(.noRoom) = outcome else {
                Issue.record("not deferred: \(outcome)")
                return
            }
            #expect(events.contextsMade == [0, 1], "chunk 3 never drawn")
        case .duringTheJoin:
            guard case .kept(.noRoom) = outcome else {
                Issue.record("not deferred: \(outcome)")
                return
            }
            #expect(events.joined == [0, 1], "chunk 3 never joined")
        case .outOfSpace:
            guard case .kept(.noRoom) = outcome else {
                Issue.record("not deferred: \(outcome)")
                return
            }
        case .ioError:
            #expect(outcome == .kept(.rewriteFailed))
        }

        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insert(device: deviceA, claimedAt: clock.now, pdf: source)
        let workRoot = try TestSupport.makeTemporaryDirectory()
        let stage = DocumentStage(
            recognizer: StubRecognizer.boxed(Self.lines), textLayer: layer().0, workRoot: workRoot)

        let report = await store.queue(deviceA, stage: stage, clock: clock).run()

        #expect(try store.pdfData(of: id) == source, "the stored file changed")
        #expect(TestSupport.entries(in: workRoot) == [], "the work folder is left")
        if shortage == .ioError {
            #expect(report.done == 1)
            #expect(report.layered == 0)
            #expect(try store.text(of: id).text?.contains(Self.lines[0]) == true)
        } else {
            #expect(report.deferred == 1)
            #expect(try store.row(id).stateRaw == "pending")
        }
    }

    // MARK: - E2

    /// When the room runs out in the E2 test.
    enum SilentFailure: String, CaseIterable, CustomTestStringConvertible {
        /// The disk stays full after Quartz's silent failure (what the full-disk probe showed).
        case diskStaysFull
        /// The room is still there after the chunk, and gone when the join refuses the chunk.
        case fullWhenTheJoinRefuses
        /// Room throughout: the refusal is real.
        case roomThroughout
        var testDescription: String { rawValue }
    }

    /// E2 of the option B review: Quartz reports no error when its write fails (`closePDF()`), so a disk that fills
    /// inside a chunk leaves a short chunk file (here: cut to half as it is closed). With the disk full after it, the
    /// running check defers (`.noRoom`); with the disk full only when the join refuses the chunk, the check after the
    /// refusal (free space below 64 MiB + the last chunk's size) defers too; with room throughout the refusal stays
    /// `.rewriteFailed`. *Counter-proof:* without the check after a refusal, `fullWhenTheJoinRefuses` is
    /// `.rewriteFailed`.
    @Test(arguments: SilentFailure.allCases)
    func aSilentChunkWriteFailureOnAFullDiskDefers(_ failure: SilentFailure) throws {
        let source = Self.bars(2)
        // Reads: 1 before the redraw, 2 after the chunk is drawn, 3 after the join refused.
        let room = RoomSeam(
            fullFromRead: [.diskStaysFull: 2, .fullWhenTheJoinRefuses: 3, .roomThroughout: nil][failure]!)
        let events = LayerEvents { event in
            guard case .contextClosed(_, let file) = event, let bytes = try? Data(contentsOf: file) else { return }
            try? bytes.prefix(bytes.count / 2).write(to: file)
        }
        let textLayer = TextLayer(availableCapacity: room.capacity, events: events.record)

        let outcome = try Self.apply(textLayer, source, lines: try Self.lines(for: source))

        switch failure {
        case .diskStaysFull, .fullWhenTheJoinRefuses:
            guard case .kept(.noRoom) = outcome else {
                Issue.record("not deferred: \(outcome)")
                return
            }
        case .roomThroughout:
            #expect(outcome == .kept(.rewriteFailed))
        }
    }

    /// E2's arm after the guard (first review N2): a layer the joiner accepts and the guard refuses (one page's
    /// `/MediaBox` changed by one unit, same length, through `alterRewrite`). The same layer unchanged is layered
    /// after R reads of the room, all before the guard. Changed, with room throughout, the refusal stays
    /// `.guardFailed` after R + 1 reads (the one after the guard); with the disk full from read R + 1 on, it is
    /// `.noRoom`. *Counter-proof:* without the check after the guard's refusal the full case is `.guardFailed`.
    @Test func aGuardRefusalOnAFullDiskDefers() throws {
        let source = TestPDF.makeImageOnly(pages: [["Seite 1"], ["Seite 2"]])
        let lines = try Self.lines(for: source)
        let alter: @Sendable (Data) -> Data = { data in
            var bytes = [UInt8](data)
            let box = Array("/MediaBox [0 0 595 842]".utf8)
            guard let start = Self.find(box, in: bytes, from: 0) else { return data }
            bytes.replaceSubrange(start..<start + box.count, with: Array("/MediaBox [0 0 595 843]".utf8))
            return Data(bytes)
        }
        let unchanged = RoomSeam()
        guard case .layered = try Self.apply(TextLayer(availableCapacity: unchanged.capacity), source, lines: lines)
        else {
            Issue.record("the unchanged layer was not layered")
            return
        }
        let beforeTheGuard = unchanged.reads
        let withRoom = RoomSeam()

        let refused = try Self.apply(
            TextLayer(alterRewrite: alter, availableCapacity: withRoom.capacity), source, lines: lines)

        guard case .kept(.guardFailed) = refused else {
            Issue.record("the guard did not refuse: \(refused)")
            return
        }
        #expect(withRoom.reads == beforeTheGuard + 1, "no read after the guard")
        let full = RoomSeam(fullFromRead: beforeTheGuard + 1)
        let deferred = try Self.apply(
            TextLayer(alterRewrite: alter, availableCapacity: full.capacity), source, lines: lines)
        guard case .kept(.noRoom) = deferred else {
            Issue.record("not deferred: \(deferred)")
            return
        }
    }

    // MARK: - Test 13

    /// Plan test 13 (N2, N10): a 20-page layer through `alterRewrite` with two same-length changes, page 12's
    /// `/MediaBox` and one byte of page 3's image stream (page 3 is an image page), so the walk passes. The result is
    /// `.boxes(page: 11)`: the boxes of every page come before the pixels of any. *Counter-proof:* one pass per chunk
    /// gives `.pixels(page: 2)`.
    @Test func theGuardKeepsItsOrderAcrossChunks() throws {
        let source = TestPDF.makeImageOnly(pages: (1...20).map { ["Seite \($0)"] })
        let lines = try Self.lines(for: source)
        let textLayer = TextLayer { data in
            var bytes = [UInt8](data)
            guard let objects = PDFStructureCheck.objects(in: data),
                let tree = objects.values.first(where: { $0.value["Type"]?.name == "Pages" }),
                case .array(let kids)? = tree.value["Kids"], kids.count == 20,
                let page12 = kids[11].reference.flatMap({ objects[$0] }),
                let page3 = kids[2].reference.flatMap({ objects[$0]?.value })
            else { return data }
            let resources = page3["Resources"]?.reference.flatMap { objects[$0]?.value } ?? page3["Resources"]
            guard case .dictionary(let images)? = resources?["XObject"],
                let image = images.values.first?.reference.flatMap({ objects[$0]?.stream })
            else { return data }
            let box = Array("/MediaBox [0 0 595 842]".utf8)
            if let start = Self.find(box, in: bytes, from: page12.offset) {
                bytes.replaceSubrange(start..<start + box.count, with: Array("/MediaBox [0 0 595 843]".utf8))
            }
            let middle = image.lowerBound + image.count / 2
            bytes[middle] ^= 0xFF
            return Data(bytes)
        }

        #expect(try Self.apply(textLayer, source, lines: lines) == .kept(.guardFailed(.boxes(page: 11))))
    }

    static func find(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard bytes.count >= needle.count else { return nil }
        return (start...(bytes.count - needle.count)).first { bytes[$0..<$0 + needle.count].elementsEqual(needle) }
    }

    // MARK: - Test 14

    /// Plan test 14 (N15): the stage's task cancelled once the joiner has joined chunk 1 of 3: `.kept(.cancelled)`,
    /// chunk 2 never joined, and through the stage `CancellationError` with an empty work root; then cancelled once
    /// the walk has read 256 objects (a layer of 150 one-page chunks, over 512 objects): `.kept(.cancelled)`, and the
    /// walk read no further. *Counter-proofs:* without the joiner's check all chunks are joined; without the walk's
    /// check the walk reads to the end (a second report at 512).
    @Test func theJoinAndTheWalkStopWhenCancelled() async throws {
        let source = Self.bars(20)
        let lines = try Self.lines(for: source)
        let joinEvents = LayerEvents { event in
            if event == .joined(chunk: 0) { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let joinLayer = TextLayer(events: joinEvents.record)

        let joinOutcome = try await Task { try Self.apply(joinLayer, source, lines: lines) }.value

        #expect(joinOutcome == .kept(.cancelled))
        #expect(joinEvents.joined == [0], "chunk 2 joined after the cancel")
        let workRoot = try TestSupport.makeTemporaryDirectory()
        let stage = DocumentStage(
            recognizer: StubRecognizer.boxed(Self.lines),
            textLayer: TextLayer(events: { if $0 == .joined(chunk: 0) { withUnsafeCurrentTask { $0?.cancel() } } }),
            workRoot: workRoot)
        await #expect(throws: CancellationError.self) {
            try await Task { try await stage.process(pdfData: source) { _, _ in } }.value
        }
        #expect(TestSupport.entries(in: workRoot) == [])

        let many = Self.bars(150)
        let walkEvents = LayerEvents { event in
            if case .walked = event { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let walkLayer = TextLayer(events: walkEvents.record, chunkPages: 1)

        let walkOutcome = try await Task { try Self.apply(walkLayer, many, lines: try Self.lines(for: many)) }.value

        #expect(walkOutcome == .kept(.cancelled))
        #expect(walkEvents.walked == [256], "the walk read on after the cancel")
    }

    // MARK: - Test 15

    /// Plan test 15 (N12): a 20-page PDF whose page 20 has a key outside `pageKeys` is refused before any context is
    /// made, also when the room is below the need. *Counter-proofs:* the page rules per chunk make two contexts; the
    /// room check before the rules gives `.noRoom`.
    @Test func theRulesComeBeforeTheRoomAndTheRedraw() throws {
        let source = Self.bars(20, last: .bar(keys: "/TrimBox [10 10 585 832]"))
        let lines = try Self.lines(for: source)
        let events = LayerEvents()

        #expect(
            try Self.apply(TextLayer(events: events.record), source, lines: lines)
                == .kept(.pageKey(page: 19, key: "TrimBox")))
        #expect(events.contextsMade == [], "a context was made")

        let short = TextLayer(availableCapacity: { _ in 1 << 20 }, events: events.record)
        #expect(try Self.apply(short, source, lines: lines) == .kept(.pageKey(page: 19, key: "TrimBox")))
        #expect(events.contextsMade == [])
    }
}
