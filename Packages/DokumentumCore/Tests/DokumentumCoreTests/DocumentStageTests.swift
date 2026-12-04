import CoreGraphics
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import PDFKit
import Synchronization
import Testing

@testable import DokumentumCore

/// The stage's page loop in chunks (#44, part 1, plan tests 1, 2 and 16): the documents it opens, the text it gives,
/// and the room it reads before the text. Every PDF is made in the test, with a stub recogniser.
struct DocumentStageTests {
    /// A document that counts the distinct pages read from it, and reports the most any document read.
    final class CountingDocument: PDFDocument, @unchecked Sendable {
        private let read = Mutex<Set<Int>>([])
        var most: Maximum?

        override func page(at index: Int) -> PDFPage? {
            let count = read.withLock {
                $0.insert(index)
                return $0.count
            }
            most?.record(count)
            return super.page(at: index)
        }
    }

    /// The documents the stage opened, held weakly: how many, how many pages any one gave at most, and how often an
    /// earlier one was still alive when the next opened.
    final class Opened: Sendable {
        private struct Weak: @unchecked Sendable {
            weak var document: CountingDocument?
        }

        private let documents = Mutex<[Weak]>([])
        private let overlapCount = Mutex(0)
        let most = Maximum()

        func open(_ data: Data) -> PDFDocument? {
            guard let document = CountingDocument(data: data) else { return nil }
            document.most = most
            documents.withLock { documents in
                if documents.contains(where: { $0.document != nil }) { overlapCount.withLock { $0 += 1 } }
                documents.append(Weak(document: document))
            }
            return document
        }

        var count: Int { documents.withLock { $0.count } }
        var overlaps: Int { overlapCount.withLock { $0 } }
    }

    /// Plan test 1: a 20-page PDF through the stage with the `open` seam: no document has more than 8 pages read,
    /// at most one document is alive at a time (each earlier one is gone when the next opens: the checks' one, then
    /// one per chunk), and the pages are read in 3 chunk documents. *Counter-proof:* one document for all pages fails
    /// both checks.
    @Test func pagesAreReadInChunks() async throws {
        let source = TestPDF.makeImageOnly(pages: (1...20).map { ["Seite \($0)"] })
        let opened = Opened()
        let stage = DocumentStage(
            recognizer: StubRecognizer(), workRoot: try TestSupport.makeTemporaryDirectory(),
            open: { opened.open($0) })

        let result = try await stage.process(pdfData: source) { _, _ in }

        #expect(result.pageCount == 20)
        #expect(result.text?.pages.count == 20)
        #expect(opened.count == 4, "the checks, then three chunks of 8, 8 and 4 pages")
        #expect(opened.overlaps == 0, "an earlier document was still alive when the next opened")
        #expect(opened.most.value == ProcessingChunk.pages, "at most 8 pages read from one document")
    }

    /// Plan test 2: a 20-page PDF of text pages and image pages gives the same text, `textSource`, first page
    /// layout and drawn lines in chunks of 8 as in one chunk of 20. *Counter-proof:* a chunk loop that skips the last
    /// page of each chunk fails.
    @Test func theTextIsTheSameInChunks() async throws {
        let contents: [TestPDF.PageContent] = (1...20).map { index in
            index % 3 == 0
                ? .text("Rechnung Nummer 2026-\(1000 + index)") : .image(["Seite \(index)", "Zeile \(index)"])
        }
        let source = TestPDF.make(contents: contents)
        let recognizer: @Sendable () -> StubRecognizer = {
            StubRecognizer.boxed(perPage: { ["Erkannt \($0)", "Zweite \($0)"] })
        }
        let open: DocumentStage.Opener = { PDFDocument(data: $0) }
        let chunked = DocumentStage(
            recognizer: recognizer(), workRoot: try TestSupport.makeTemporaryDirectory(), open: open, chunkPages: 8)
        let whole = DocumentStage(
            recognizer: recognizer(), workRoot: try TestSupport.makeTemporaryDirectory(), open: open, chunkPages: 20)

        let inChunks = try await chunked.process(pdfData: source) { _, _ in }
        let atOnce = try await whole.process(pdfData: source) { _, _ in }

        #expect(inChunks.text == atOnce.text)
        #expect(inChunks.text?.source == .vision)
        #expect(inChunks.text?.pages.count == 20)
        #expect(inChunks.firstPageLayout == atOnce.firstPageLayout)
        let chunkedLayer = try #require(inChunks.layeredPDF.flatMap(PDFDocument.init(data:)))
        let wholeLayer = try #require(atOnce.layeredPDF.flatMap(PDFDocument.init(data:)))
        #expect(chunkedLayer.pageCount == 20)
        for index in 0..<20 {
            #expect(chunkedLayer.page(at: index)?.string == wholeLayer.page(at: index)?.string, "page \(index)")
        }
    }

    /// Plan test 16 (option B addendum, section 3): with the room below 2 × the source + 64 MiB, a PDF whose page 1
    /// has text and pages 2 and 3 are images defers before any page is recognised, and the work root stays empty. A
    /// PDF with text on every page returns its text without a layer and without an error; a PDF with images whose
    /// page 3 has a key outside `pageKeys` returns its text, without a layer and without a deferral.
    /// *Counter-proofs:* the check after the OCR calls the recognizer twice; the check for every PDF throws for the
    /// text PDF; the room check before the rules throws for the refused PDF.
    @Test func withoutRoomTheStageDefersBeforeTheText() async throws {
        let workRoot = try TestSupport.makeTemporaryDirectory()
        let textLayer = TextLayer(availableCapacity: { _ in 1 << 20 })
        let mixed = TestPDF.make(contents: [
            .text(ProcessingTextTests.textLine), .image(["Seite 2"]), .image(["Seite 3"]),
        ])
        let recognizer = StubRecognizer.boxed(["Erkannt"])
        let stage = DocumentStage(recognizer: recognizer, textLayer: textLayer, workRoot: workRoot)

        await #expect(throws: ProcessingDeferral.noRoom(need: 2 * Int64(mixed.count) + TextLayer.roomMargin)) {
            try await stage.process(pdfData: mixed) { _, _ in }
        }
        #expect(recognizer.count == 0, "nothing recognised before the deferral")
        #expect(TestSupport.entries(in: workRoot) == [])

        let text = TestPDF.make(contents: (1...3).map { .text("Rechnung Nummer 2026-004\($0)") })
        let textResult = try await stage.process(pdfData: text) { _, _ in }
        #expect(textResult.text?.source == .pdfText)
        #expect(textResult.layeredPDF == nil)

        let refused = TestPDF.makeRaw(pages: [.bar(), .bar(), .bar(keys: "/TrimBox [10 10 585 832]")])
        let refusedResult = try await stage.process(pdfData: refused) { _, _ in }
        #expect(refusedResult.text?.joined == "Erkannt\u{0C}Erkannt\u{0C}Erkannt")
        #expect(refusedResult.layeredPDF == nil)
        #expect(TestSupport.entries(in: workRoot) == [])
    }

    /// The error the work folder's creation throws in the test below.
    enum FolderError: String, CaseIterable, CustomTestStringConvertible {
        /// Cocoa's out-of-space error.
        case outOfSpace
        /// POSIX `ENOSPC`, under a Cocoa error.
        case underlyingENOSPC
        /// Any other error: no permission.
        case noPermission
        var testDescription: String { rawValue }

        var error: any Error {
            switch self {
            case .outOfSpace: CocoaError(.fileWriteOutOfSpace)
            case .underlyingENOSPC:
                NSError(
                    domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                    userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
            case .noPermission: CocoaError(.fileWriteNoPermission)
            }
        }
    }

    /// First review N4: when the work folder cannot be made for lack of room, the stage defers with the need before
    /// the text (2 × the source + 64 MiB) instead of returning the text without a layer; any other error still
    /// returns the text without a layer. *Counter-proof:* without the out-of-space arm in `buildLayer` the two
    /// out-of-space cases return the text without a layer.
    @Test(arguments: FolderError.allCases)
    func aWorkFolderThatCannotBeMadeForLackOfRoomDefers(_ failure: FolderError) async throws {
        let source = TestPDF.makeImageOnly(pages: [["Seite 1"]])
        let made = Mutex(0)
        let stage = DocumentStage(
            recognizer: StubRecognizer.boxed(["Erkannt"]), textLayer: TextLayer(availableCapacity: { _ in 1 << 40 }),
            workRoot: try TestSupport.makeTemporaryDirectory(), open: { PDFDocument(data: $0) },
            makeFolder: { _ in
                made.withLock { $0 += 1 }
                throw failure.error
            })

        switch failure {
        case .outOfSpace, .underlyingENOSPC:
            await #expect(throws: ProcessingDeferral.noRoom(need: TextLayer.need(source: source.count))) {
                try await stage.process(pdfData: source) { _, _ in }
            }
        case .noPermission:
            let result = try await stage.process(pdfData: source) { _, _ in }
            #expect(result.text?.joined == "Erkannt")
            #expect(result.layeredPDF == nil)
        }
        #expect(made.withLock { $0 } == 1)
    }
}

/// The largest number recorded, from any thread.
final class Maximum: Sendable {
    private let stored = Mutex(0)
    func record(_ value: Int) { stored.withLock { $0 = max($0, value) } }
    var value: Int { stored.withLock { $0 } }
}
