import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import PDFKit
import Testing

@testable import DokumentumCore

/// N5 of plan rev 4 on #38, a measurement (#32, part 3b, pklnx/dokumentum-legacy#362): two devices that each process their importer copy
/// write the text layer on the same PDF with the same recognition result. Condition 2 of the planner (B10) defers a pair
/// whose `fileSize` differs, so whether two such writes give the same size decides whether two processed copies can be
/// deduped. The stub recogniser stands for a fixed OCR result.
///
/// **Measured** (2026-11-22, this toolchain): the two writes have the same size (30,003 bytes for a one-page scan of
/// 21,055 bytes, 31,253 for three pages of 21,787), and their bytes differ only in the trailer's `/ID`, two 16-byte
/// values written in hex, so of fixed length. Since #44 the app's joiner writes the file (the same `/ID` form), and
/// the test holds for its output too. The Info dictionary is the source's (the guard requires it), so no date
/// is written. Not measured: two different OS versions, whose CoreGraphics may write the file otherwise; their copies
/// then differ in `fileSize` and stay deferred as `incomplete` (`sync-repair.md`, "The dedupe (apply)").
struct DedupeTextLayerSizeTests {
    static let lines = ["Fälligkeit: 15.12.2026", "80331 München"]

    private func layered(_ source: Data, lines texts: [String] = Self.lines) throws -> Data {
        let document = try #require(PDFDocument(data: source))
        var lines: [Int: [RecognizedLine]] = [:]
        for index in 0..<document.pageCount { lines[index] = StubRecognizer.boxedLines(texts) }
        let folder = try StagingFolder(root: testWorkRoot)
        guard case .layered(let file) = TextLayer().apply(to: source, lines: lines, in: folder) else {
            Issue.record("no layer")
            return Data()
        }
        return file.data
    }

    /// *Counter-proof:* another recognised line in the second write ("Munchen") gives another size.
    @Test(arguments: [1, 3])
    func twoWritesOfTheLayerHaveTheSameSizeAndDifferOnlyInTheID(pages: Int) throws {
        let source = TestPDF.makeImageOnly(pages: Array(repeating: Self.lines, count: pages))
        let first = try layered(source)
        let second = try layered(source)
        #expect(first.count == second.count, "\(first.count) and \(second.count)")
        let (a, b) = ([UInt8](first), [UInt8](second))
        let marker = Array("/ID [".utf8)
        // Every byte that differs lies inside an `/ID [ <32 hex> <32 hex>` entry, which starts at most 74 bytes before.
        for index in 0..<min(a.count, b.count) where a[index] != b[index] {
            let window = a[max(0, index - 74)..<index]
            let inID = window.indices.contains { start in
                start + marker.count <= index && Array(a[start..<start + marker.count]) == marker
            }
            #expect(inID, "a difference outside the /ID at \(index)")
            if !inID { break }
        }
    }
}
