import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import PDFKit
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// The queue's result write with the text (pklnx/dokumentum-legacy#6, part 2): `extractedText`, `textSource`, `pageCount` and `done` in one
/// save, the check of the text row before it, and the UTF-8 cap. The stage uses a stub recogniser.
struct ProcessingTextTests {
    static let textLine = "Rechnung Nummer 2026-0042"

    @Test func theResultWriteSetsTheTextItsSourceThePageCountAndDoneInOneSave() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let scan = try store.insert(
            device: deviceA, claimedAt: clock.now, pdf: TestPDF.makeImageOnly(pages: [["a"], ["b"], ["c"]]))
        let born = try store.insert(
            title: "Born digital", device: deviceA, claimedAt: clock.now,
            pdf: TestPDF.make(contents: [.text(Self.textLine)]))

        let report = await store.queue(deviceA, clock: clock).run()

        #expect(report.done == 2)
        #expect(report.saves == 2, "own fresh claims: one result write each")
        #expect(try store.row(scan).stateRaw == "done")
        #expect(try store.row(scan).pageCount == 3)
        let scanText = try store.text(of: scan)
        #expect(scanText.source == .vision)
        #expect(scanText.text == "Recognised 1\u{0C}Recognised 2\u{0C}Recognised 3")
        let bornText = try store.text(of: born)
        #expect(bornText.source == .pdfText)
        #expect(bornText.text == Self.textLine)
        #expect(try store.row(born).pageCount == 1)
    }

    /// A blank scan is `.vision` with an empty text, never `.none` again.
    @Test func aBlankScanIsDoneWithAnEmptyTextFromVision() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insert(device: deviceA, claimedAt: clock.now, pdf: TestPDF.make(contents: [.blank]))
        let stage = DocumentStage(recognizer: StubRecognizer { _ in [] }, workRoot: testWorkRoot)

        #expect(await store.queue(deviceA, stage: stage, clock: clock).run().done == 1)

        let text = try store.text(of: id)
        #expect(text.source == .vision)
        #expect(text.text == "")
    }

    /// An edit of the text row saved between the write's fetch and its check makes the write back off; the edit
    /// stays, and the next run completes the document.
    @Test func anEditOfTheTextRowInTheWindowBacksOffAndTheNextRunCompletes() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insert(device: deviceA, claimedAt: clock.now)
        let edited = Mutex(false)
        let hooks = ProcessingQueue.Hooks(beforeCheck: { kind in
            guard kind == .result, !edited.withLock({ $0 }) else { return }
            edited.withLock { $0 = true }
            // Only the text row changes: the document row stays as the write read it.
            let context = ModelContext(store.container)
            let text = try #require(try ProcessingStore.fetch(id, in: context)?.text)
            text.extractedText = "Another writer"
            try context.save()
        })
        let stage = DocumentStage(recognizer: StubRecognizer { _ in ["Recognised"] }, workRoot: testWorkRoot)
        let queue = store.queue(deviceA, stage: stage, clock: clock, hooks: hooks)

        let first = await queue.run()

        #expect(first.backedOff == 1)
        #expect(first.saves == 0)
        #expect(try store.text(of: id).text == "Another writer")
        #expect(try store.text(of: id).source == TextSource.none)
        #expect(try store.row(id).stateRaw == "pending")

        let next = await queue.run()
        #expect(next.done == 1)
        #expect(try store.text(of: id).text == "Recognised\u{0C}Recognised")
        #expect(try store.text(of: id).source == .vision)
    }

    /// T7, N6: a text over 500,000 UTF-8 bytes is stored cut at the last page boundary below it, and counted.
    @Test func aTextOverTheCapIsStoredCutAtAPageBoundary() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insert(device: deviceA, claimedAt: clock.now, pages: 3)
        let page = String(repeating: "ä", count: 100_000)  // 200,000 bytes
        let stage = DocumentStage(recognizer: StubRecognizer { _ in [page] }, workRoot: testWorkRoot)

        let report = await store.queue(deviceA, stage: stage, clock: clock).run()

        #expect(report.done == 1)
        #expect(report.textsCapped == 1)
        let stored = try #require(try store.text(of: id).text)
        #expect(stored == page + "\u{0C}" + page)
        #expect(stored.utf8.count <= ExtractedText.byteLimit)
    }

    /// A stage without text (a test's) leaves the text record and `textSource` alone.
    @Test func aResultWithoutTextLeavesTheTextAlone() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insert(device: deviceA, claimedAt: clock.now)
        let stage = ClosureStage { _, progress in
            progress(1, 1)
            return ProcessingResult(pageCount: 2)
        }

        #expect(await store.queue(deviceA, stage: stage, clock: clock).run().done == 1)

        #expect(try store.text(of: id).source == TextSource.none)
        #expect(try store.text(of: id).text == "")
    }
}

/// The guard's walk and the work folder at queue level (#44, part 1, plan tests 8 and 10).
extension ProcessingTextTests {
    static let lines = ["Fälligkeit: 15.12.2026", "80331 München"]

    /// A fault test 8 writes into the joined file.
    enum BrokenJoin: String, CaseIterable, CustomTestStringConvertible {
        case startxrefPlus1, lengthMinus1
        var testDescription: String { rawValue }

        func apply(to data: Data) -> Data {
            var text = [UInt8](data)
            switch self {
            case .startxrefPlus1:
                guard let marker = Data(text).range(of: Data("startxref\n".utf8), options: .backwards),
                    let end = text[marker.upperBound...].firstIndex(of: 0x0A),
                    let value = Int(String(decoding: text[marker.upperBound..<end], as: UTF8.self))
                else { return data }
                text.replaceSubrange(marker.upperBound..<end, with: Array(String(value + 1).utf8))
            case .lengthMinus1:
                guard let objects = PDFStructureCheck.objects(in: data),
                    let stream = objects.values.first(where: { $0.stream != nil }), let range = stream.stream,
                    let start = TextLayerTests.find(
                        Array("/Length \(range.count) ".utf8), in: text, from: stream.offset)
                else { return data }
                let old = Array("/Length \(range.count) ".utf8)
                let new = Array("/Length \(range.count - 1) ".utf8)
                // The same length where the digits allow; otherwise the table is off too, which the walk sees as well.
                text.replaceSubrange(start..<start + old.count, with: new)
            }
            return Data(text)
        }
    }

    /// Plan test 8 (B1): the joined file with `startxref` + 1, and with one `/Length` − 1, through `alterRewrite`:
    /// `.kept(.guardFailed(.layout))`, and through the queue the document is `done` with its text and the stored
    /// `pdfData` is unchanged. *Counter-proof:* without the walk both are layered (PDFKit and CoreGraphics repair
    /// them).
    @Test(arguments: BrokenJoin.allCases)
    func aBrokenJoinIsKept(_ fault: BrokenJoin) async throws {
        let source = TestPDF.makeImageOnly(pages: [Self.lines, ["Seite 2"]])
        let textLayer = TextLayer(alterRewrite: { fault.apply(to: $0) })
        let lines = [0: StubRecognizer.boxedLines(Self.lines), 1: StubRecognizer.boxedLines(Self.lines)]
        #expect(
            textLayer.apply(to: source, lines: lines, in: try StagingFolder(root: testWorkRoot))
                == .kept(.guardFailed(.layout)))

        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insert(device: deviceA, claimedAt: clock.now, pdf: source)
        let stage = DocumentStage(
            recognizer: StubRecognizer.boxed(Self.lines), textLayer: textLayer, workRoot: testWorkRoot)

        let report = await store.queue(deviceA, stage: stage, clock: clock).run()

        #expect(report.done == 1)
        #expect(report.layered == 0)
        #expect(try store.pdfData(of: id) == source)
    }

    /// How the queue's handling of a stage ends in test 10.
    enum End: String, CaseIterable, CustomTestStringConvertible {
        case layered, kept, guardFailed, metAnotherSave, interruptedAndReturnsLater, noRoomDuringTheJoin
        var testDescription: String { rawValue }
    }

    /// Plan test 10 (the option B addendum for `.noRoom`): the work root is empty once the queue has handled the
    /// outcome, or once the late result of an interrupted stage is dropped: layered and saved; kept (a PDF outside
    /// the allow-lists); the guard fails; the result write meets another save; the stage interrupted after its layer
    /// and returning later; a deferral during the join (the document `pending` with no claim). *Counter-proof:*
    /// dropping the queue's `defer` removal, the stage's removal of a layer it keeps, and `StagingFolder`'s `deinit`
    /// removal fails every case; returning from `process` before its `defer` on the deferral path leaves the folder.
    /// In the kept case no work folder is made at all (first review N5). *Counter-proof:* a stage that builds the
    /// layer despite the rules' refusal makes one in the kept case.
    @Test(arguments: End.allCases)
    func theWorkFolderGoesOnEveryEnd(_ end: End) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let source =
            end == .kept
            ? TestPDF.makeRaw(pages: [.bar(keys: "/TrimBox [10 10 585 832]")])
            : TestPDF.makeImageOnly(pages: [Self.lines, ["Seite 2"]])
        let id = try store.insert(device: deviceA, claimedAt: clock.now, pdf: source)
        let workRoot = try TestSupport.makeTemporaryDirectory()
        let room = RoomSeam()
        let textLayer: TextLayer
        switch end {
        case .guardFailed:
            textLayer = TextLayer(alterRewrite: { _ in TestPDF.makeImageOnly(pages: [["a"], ["b"]]) })
        case .noRoomDuringTheJoin:
            textLayer = TextLayer(
                availableCapacity: room.capacity, events: { if $0 == .joined(chunk: 0) { room.setLow() } })
        default:
            textLayer = TextLayer()
        }
        let folders = Mutex(0)
        let inner = DocumentStage(
            recognizer: StubRecognizer.boxed(Self.lines), textLayer: textLayer, workRoot: workRoot,
            open: { PDFDocument(data: $0) },
            makeFolder: { root in
                folders.withLock { $0 += 1 }
                return try StagingFolder(root: root)
            })
        let layerBuilt = Checkpoint()
        defer { layerBuilt.release() }
        let stage: any ProcessingStage =
            end == .interruptedAndReturnsLater
            ? ClosureStage { data, progress in
                let result = try await withoutActuallyEscaping(progress) {
                    try await inner.process(pdfData: data, progress: $0)
                }
                await layerBuilt.pass()
                return result
            } : inner
        let saved = Mutex(false)
        let hooks = ProcessingQueue.Hooks(beforeCheck: { kind in
            guard end == .metAnotherSave, kind == .result, !saved.withLock({ $0 }) else { return }
            saved.withLock { $0 = true }
            try store.edit(id) { document, _ in document.title = "Edited meanwhile" }
        })
        let queue = store.queue(deviceA, stage: stage, clock: clock, hooks: hooks)

        let report: ProcessingReport
        if end == .interruptedAndReturnsLater {
            let run = Task { await queue.run() }
            await layerBuilt.reached()
            #expect(TestSupport.entries(in: workRoot).count == 1, "the layer is built")
            queue.interruptNow()
            #expect(await run.value.interrupted == 1)
            layerBuilt.release()
            // The next run starts its stage only once the interrupted one has ended, its result dropped.
            report = await queue.run()
        } else {
            report = await queue.run()
        }

        #expect(TestSupport.entries(in: workRoot) == [], "the work folder is left")
        // The interrupted case makes one per run.
        let made = folders.withLock { $0 }
        #expect(end == .kept ? made == 0 : made >= 1, "work folders made")
        switch end {
        case .layered, .interruptedAndReturnsLater:
            #expect(report.layered == 1)
        case .kept, .guardFailed:
            #expect(report.done == 1)
            #expect(report.layered == 0)
        case .metAnotherSave:
            #expect(report.backedOff == 1)
        case .noRoomDuringTheJoin:
            #expect(report.deferred == 1)
            let row = try store.row(id)
            #expect(row.stateRaw == "pending")
            #expect(row.deviceID == "")
            #expect(row.claimedAt == nil)
        }
    }
}
