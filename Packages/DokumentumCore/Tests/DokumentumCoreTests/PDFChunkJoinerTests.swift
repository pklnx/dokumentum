import CoreGraphics
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import PDFKit
import Testing

@testable import DokumentumCore

/// The join of the text layer's chunk files (#44, part 1, plan tests 5, 5b, 6 and 7): the real redraw's chunk files,
/// hand-written chunk files for what the redraw never writes, and the joined file read by `PDFStructureCheck`, never
/// by PDFKit or CoreGraphics. Every PDF is made in the test.
struct PDFChunkJoinerTests {
    static let lines = ["Fälligkeit: 15.12.2026", "80331 München"]
    static let foreign = ["Привет мир", "你好世界", "Grüße"]

    /// A 20-page source: bar pages, page 3 rotated by 90°.
    static func source(pages: Int = 20) -> Data {
        TestPDF.makeRaw(
            pages: (0..<pages).map { $0 == 2 ? .bar(keys: "/Rotate 90") : .bar() },
            info: "<< /Title (Rechnung) >>")
    }

    /// The source's lines per page: page 6 in Cyrillic and CJK, the others in German.
    static func lines(pages: Int = 20) -> [Int: [RecognizedLine]] {
        Dictionary(
            uniqueKeysWithValues: (0..<pages).map { ($0, StubRecognizer.boxedLines($0 == 5 ? foreign : lines)) })
    }

    /// The real redraw's chunk files of `source` in a new folder.
    static func chunks(
        of source: Data, lines: [Int: [RecognizedLine]], chunkPages: Int = 8
    ) throws -> (folder: URL, chunks: [URL], rotations: [Int]) {
        let folder = try TestSupport.makeTemporaryDirectory()
        let pageCount = try #require(TextLayer.cgDocument(source)).numberOfPages
        let (chunks, rotations) = try TextLayer.redraw(
            source, lines: lines, pageCount: pageCount, chunkPages: chunkPages, in: folder, progress: {})
        return (folder, chunks, rotations)
    }

    static let info = TextLayer.serializedDictionary(
        TextLayer.markedInfo([Array("Title".utf8): .string(Array("Rechnung".utf8))]))!

    /// Joins `chunks` into a new file and returns its bytes.
    static func join(_ chunks: [URL], rotations: [Int], in folder: URL) throws -> Data {
        let output = folder.appending(path: "layered-\(UUID().uuidString).pdf")
        try PDFChunkJoiner(chunks: chunks, rotations: rotations, info: info, output: output).join()
        return try Data(contentsOf: output)
    }

    // MARK: - Test 5

    /// Plan test 5 (B2, N16): 20 pages in 3 chunk files (8, 8, 4) of the real redraw, page 3 rotated by 90°, page 6
    /// with Cyrillic and CJK lines; joined. `PDFStructureCheck` walks it (offsets, `/Length`s, table, trailer,
    /// `startxref`), resolves every reference, and checks the page tree, each page's `/Parent`, `/MediaBox` and
    /// `/Rotate`, that no chunk's catalog, page tree or Info is left, that no literal string is left, and the subset
    /// tags: unique per descriptor, a font's tag its descriptor's (a Type 0 font's its descendant's). The chunk files
    /// are gone after the join. *Counter-proofs:* an xref offset ±1; one reference not renumbered; the inherited
    /// `/MediaBox` not pushed down; `/Count` +1; `/Rotate` dropped; the tags copied unchanged.
    @Test func theJoinedFileIsStructurallyValid() throws {
        let source = Self.source()
        let (folder, chunks, rotations) = try Self.chunks(of: source, lines: Self.lines())
        try #require(chunks.count == 3)
        #expect(rotations == (0..<20).map { $0 == 2 ? 90 : 0 })
        // Quartz restarts its tags in every file: the chunk files share them.
        let chunkTags = try chunks.map { try Self.subsetTags(in: Data(contentsOf: $0)) }
        #expect(!chunkTags[0].isDisjoint(with: chunkTags[1]), "Quartz's tags repeat across chunk files")

        let joined = try Self.join(chunks, rotations: rotations, in: folder)

        #expect(PDFStructureCheck.joinedProblems(in: joined, rotations: rotations) == [])
        #expect(chunks.allSatisfy { !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
        let objects = try #require(PDFStructureCheck.objects(in: joined))
        let descriptors = objects.values.filter { $0.value["Type"]?.name == "FontDescriptor" }
        #expect(descriptors.count >= 4, "a Helvetica subset per chunk, more for the foreign lines")
        // A reader still sees the pages and the lines.
        let document = try #require(PDFDocument(data: joined))
        #expect(document.pageCount == 20)
        #expect(document.page(at: 2)?.rotation == 90)
        #expect(document.page(at: 5)?.string?.contains("Привет") == true)
        #expect(document.page(at: 19)?.string?.contains("München") == true)
    }

    /// The subset tags in a file's names outside streams, as the joiner reads them.
    static func subsetTags(in data: Data) throws -> Set<String> {
        let text = String(decoding: data, as: UTF8.self)
        let expression = try NSRegularExpression(pattern: "/(?:BaseFont|FontName) /([A-Z]{6})\\+")
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return Set(matches.compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } })
    }

    /// Plan test 5 with a Type 0 font (N16), which the redraw of the test's lines does not write: a hand-written
    /// chunk file whose Type 0 font, its descendant and the descriptor share one tag, joined after a chunk of the
    /// real redraw. The joined file's Type 0 font, descendant and descriptor carry one new tag.
    /// *Counter-proof:* a joiner that maps `/BaseFont` of a Type 0 font apart from its descendant fails.
    @Test func aType0FontKeepsOneTagWithItsDescendant() throws {
        let (folder, chunks, rotations) = try Self.chunks(of: Self.source(pages: 2), lines: Self.lines(pages: 2))
        let handWritten = folder.appending(path: "type0.pdf")
        try HandWrittenChunk.type0().write(to: handWritten)

        let joined = try Self.join(chunks + [handWritten], rotations: rotations + [0], in: folder)

        #expect(PDFStructureCheck.joinedProblems(in: joined, rotations: rotations + [0]) == [])
        let objects = try #require(PDFStructureCheck.objects(in: joined))
        let type0 = try #require(objects.values.first { $0.value["Subtype"]?.name == "Type0" }?.value)
        let tag = try #require(type0["BaseFont"]?.name).prefix(6)
        let others = objects.values.filter { $0.value["Type"]?.name == "FontDescriptor" }
            .compactMap { $0.value["FontName"]?.name?.prefix(6) }
        #expect(others.filter { $0 == tag }.count == 1, "the Type 0 font's tag is its own descriptor's only")
    }

    // MARK: - Test 5b

    /// Plan test 5b (N7, N16): a hand-written chunk file with a dictionary over several lines, the literal string
    /// `(a \) (b) 1 0 R)`, a literal with `\n`, `\053`, a backslash before EOL and a raw CRLF, a hex string, a
    /// comment, and a stream with `/Length1` before `/Length`. Joined, each string is a hex string of its decoded
    /// bytes, the real reference is renumbered, and the stream is copied whole. *Counter-proofs:* renumbering by a
    /// pattern over the raw bytes (the string changes); `/Length` matched as a prefix (the stream is cut); the
    /// literal's raw bytes copied into hex (the escape and CRLF cases).
    @Test func theJoinerReadsTokensNotLines() throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let chunk = folder.appending(path: "chunk-0.pdf")
        try HandWrittenChunk.tokens().write(to: chunk)

        let joined = try Self.join([chunk], rotations: [0], in: folder)

        #expect(PDFStructureCheck.joinedProblems(in: joined, rotations: [0]) == [])
        let objects = try #require(PDFStructureCheck.objects(in: joined))
        let page = try #require(objects.values.first { $0.value["Type"]?.name == "Page" }?.value)
        // The real reference is renumbered: it names the dictionary it named in the chunk.
        let resources = try #require(page["Resources"]?.reference.flatMap { objects[$0]?.value })
        #expect(resources["Marker"]?.integer == 7, "the reference names its object")
        #expect(resources["Note"]?.hexBytes == Array("a ) (b) 1 0 R".utf8), "the string's bytes, not renumbered")
        #expect(resources["Escapes"]?.hexBytes == Array("x\ny+zw\nv".utf8), "escapes decoded, CRLF read as LF")
        #expect(resources["Hex"]?.hexBytes == Array("Hello".utf8))
        let contents = try #require(page["Contents"]?.reference.flatMap { objects[$0] })
        let stream = try #require(contents.stream)
        #expect(Data([UInt8](joined)[stream]) == Data(HandWrittenChunk.streamBytes), "the stream copied whole")
        #expect(contents.value["Length1"]?.integer == 5)
    }

    // MARK: - Test 6

    /// Plan test 6: the joiner's table past 2 GiB, through an output seam into a pipe (no disk): 140 chunks of one
    /// page with a 16 MiB stream each (one generated chunk file, handed in 140 times), about 2.2 GiB. The table's
    /// entries are 20 bytes of 10 digits, the last page's objects and objects 1 to 3 lie past 2 GiB, and each entry
    /// and `startxref` within the kept tail point at their object or table. *Counter-proof:* `%010d` in
    /// `PDFWriter.xrefEntry`.
    @Test func anOffsetPast2GiBIsWrittenWhole() throws {
        let pipe = Pipe()
        let reader = PipeTail(pipe.fileHandleForReading, keeping: 1 << 20)
        let chunk = HandWrittenChunk.page(streamBytes: 16 << 20)
        let count = 140
        let joiner = PDFChunkJoiner(
            chunks: (0..<count).map { URL(filePath: "/unused/chunk-\($0).pdf") },
            rotations: Array(repeating: 0, count: count),
            info: Self.info, output: URL(filePath: "/unused/layered.pdf"), open: { _ in pipe.fileHandleForWriting },
            read: { _ in chunk })

        let length = try joiner.join()
        let (total, tail) = reader.waitForEnd()

        #expect(total == length)
        try #require(length > Int(Int32.max) + (16 << 20))
        let tailStart = total - tail.count
        let text = String(decoding: tail, as: UTF8.self)
        let afterStartxref = try #require(text.range(of: "startxref\n", options: .backwards)).upperBound
        let xref = try #require(Int(text[afterStartxref...].prefix { $0.isNumber }))
        try #require(xref >= tailStart)
        // Per chunk: the page, its contents and its length; then the tree, the catalog and the Info.
        let size = 3 * count + 4
        let header = "xref\n0 \(size)\n0000000000 65535 f \n"
        let table = tail[(xref - tailStart)...]
        #expect(table.starts(with: Data(header.utf8)))
        var offsets: [Int] = [0]
        let entries = table.dropFirst(header.utf8.count).prefix(20 * (size - 1))
        for start in stride(from: entries.startIndex, to: entries.endIndex, by: 20) {
            let entry = String(decoding: entries[start..<min(start + 20, entries.endIndex)], as: UTF8.self)
            let digits = entry.prefix(10)
            #expect(digits.allSatisfy(\.isASCII) && digits.allSatisfy(\.isNumber), "\(entry)")
            #expect(entry.dropFirst(10) == " 00000 n \n", "\(entry)")
            offsets.append(Int(digits) ?? -1)
        }
        try #require(offsets.count == size)
        #expect(offsets[(size - 3)...].allSatisfy { $0 > Int(Int32.max) }, "the last chunk's objects")
        #expect(offsets[1...3].allSatisfy { $0 > Int(Int32.max) }, "page tree, catalog and Info")
        for (number, offset) in offsets.enumerated().dropFirst() where offset >= tailStart {
            #expect(tail[(offset - tailStart)...].starts(with: Data("\(number) 0 obj\n".utf8)), "object \(number)")
        }
    }

    // MARK: - Overflow

    /// A number in a chunk file that would overflow an addition (second review, finding 1).
    enum Overflow: String, CaseIterable, CustomTestStringConvertible {
        /// `/Length 9223372036854775807`: the stream's end.
        case length
        /// Subsection `1 9223372036854775807`: the subsection's last number.
        case subsection
        var testDescription: String { rawValue }

        var file: Data {
            switch self {
            case .length: return HandWrittenChunk.page(streamBytes: 64, length: String(Int.max))
            case .subsection:
                // The table's own offset is before its first line, so `startxref` stays right.
                let page = String(decoding: HandWrittenChunk.page(streamBytes: 64), as: UTF8.self)
                return Data(page.replacingOccurrences(of: "xref\n0 6\n", with: "xref\n1 \(Int.max)\n").utf8)
            }
        }
    }

    /// A `/Length` or a subsection count near `Int.max` throws `.layout`, never traps. *Counter-proof:* without
    /// the bound before the addition the test process stops on the overflow (run on its own).
    @Test(arguments: Overflow.allCases)
    func aNumberThatWouldOverflowThrows(_ overflow: Overflow) throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let chunk = folder.appending(path: "chunk-0.pdf")
        let file = overflow.file
        try #require(file != HandWrittenChunk.page(streamBytes: 64), "the number was not written")
        try file.write(to: chunk)

        #expect {
            try PDFChunkJoiner(
                chunks: [chunk], rotations: [0], info: Self.info, output: folder.appending(path: "out.pdf")
            ).join()
        } throws: { error in
            guard case PDFChunkJoiner.JoinError.layout = error else { return false }
            return true
        }
    }

    // MARK: - Test 7

    /// A chunk file the joiner does not know.
    enum Unknown: String, CaseIterable, CustomTestStringConvertible {
        case xrefStream, indirectLength, header17
        var testDescription: String { rawValue }

        var file: Data {
            switch self {
            case .xrefStream: HandWrittenChunk.withXrefStream()
            case .indirectLength: HandWrittenChunk.page(streamBytes: 64, indirectLength: true)
            case .header17: HandWrittenChunk.page(streamBytes: 64, header: "%PDF-1.7")
            }
        }
    }

    /// Plan test 7: a chunk file with an xref stream, one with an indirect `/Length` (whose stream holds
    /// `endstream`), one with header `%PDF-1.7`: the joiner throws; through the queue the layer is
    /// `.kept(.rewriteFailed)` (the chunk file replaced as Quartz closes it), the document is `done` with its text,
    /// and the stored `pdfData` is unchanged. *Counter-proof:* a joiner that copies an indirect-`/Length` stream by
    /// searching for `endstream` gives a layer whose walk fails (`.guardFailed(.layout)`), not `.rewriteFailed`.
    @Test(arguments: Unknown.allCases)
    func aFileItDoesNotKnowKeepsTheStoredBytes(_ unknown: Unknown) async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let chunk = folder.appending(path: "chunk-0.pdf")
        try unknown.file.write(to: chunk)
        #expect(throws: PDFChunkJoiner.JoinError.self) {
            try PDFChunkJoiner(
                chunks: [chunk], rotations: [0], info: Self.info, output: folder.appending(path: "out.pdf")
            ).join()
        }

        let source = TestPDF.makeImageOnly(pages: [Self.lines])
        let replaced = unknown.file
        let textLayer = TextLayer(
            availableCapacity: { _ in 1 << 40 },
            events: { event in
                if case .contextClosed(_, let file) = event { try? replaced.write(to: file) }
            })
        let lines = [0: StubRecognizer.boxedLines(Self.lines)]
        let direct = try StagingFolder(root: try TestSupport.makeTemporaryDirectory())
        #expect(textLayer.apply(to: source, lines: lines, in: direct) == .kept(.rewriteFailed))
        let workRoot = try TestSupport.makeTemporaryDirectory()

        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insert(device: deviceA, claimedAt: clock.now, pdf: source)
        let stage = DocumentStage(
            recognizer: StubRecognizer.boxed(Self.lines), textLayer: textLayer, workRoot: workRoot)

        let report = await store.queue(deviceA, stage: stage, clock: clock).run()

        #expect(report.done == 1)
        #expect(report.layered == 0)
        #expect(try store.pdfData(of: id) == source)
        #expect(try store.text(of: id).text == Self.lines.joined(separator: "\n"))
        #expect(TestSupport.entries(in: workRoot) == [])
    }
}

/// Chunk files written by hand, in Quartz's plain layout or just outside it.
enum HandWrittenChunk {
    /// The stream of `tokens()`: bytes that hold `endstream` and a `)`.
    static let streamBytes = Array("q 1 0 0 1 0 0 cm (endstream) Q\n% not a comment\nendstream".utf8)

    /// Objects numbered from 1 with their table: `bodies[n - 1]` is object n's text between `n 0 obj` and
    /// `endobj` (a stream's included). The trailer names `/Root 1 0 R` and, when given, `/Info`.
    static func written(
        _ bodies: [[UInt8]], header: String = "%PDF-1.3", info: Int? = nil, table: Bool = true
    ) -> Data {
        var bytes = Array("\(header)\n%\u{C4}\u{E5}\n".utf8)
        var offsets: [Int] = []
        for (index, body) in bodies.enumerated() {
            offsets.append(bytes.count)
            bytes += Array("\(index + 1) 0 obj\n".utf8) + body + Array("\nendobj\n".utf8)
        }
        let xref = bytes.count
        if table {
            bytes += Array("xref\n0 \(bodies.count + 1)\n0000000000 65535 f \n".utf8)
            for offset in offsets {
                let digits = String(offset)
                bytes += Array((String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n").utf8)
            }
            let infoEntry = info.map { " /Info \($0) 0 R" } ?? ""
            bytes += Array("trailer\n<< /Size \(bodies.count + 1) /Root 1 0 R\(infoEntry) >>\n".utf8)
        }
        bytes += Array("startxref\n\(xref)\n%%EOF\n".utf8)
        return Data(bytes)
    }

    /// One page whose contents stream has `streamBytes` zero bytes (the 2 GiB test) or, with `indirectLength`,
    /// `/Length 5 0 R` and bytes that hold `endstream`; `length` writes another `/Length` (the table stays right).
    static func page(
        streamBytes: Int, indirectLength: Bool = false, header: String = "%PDF-1.3", length lengthText: String? = nil
    ) -> Data {
        let content: [UInt8] =
            indirectLength
            ? Array(repeating: 0x20, count: streamBytes - 20) + Array("endstream\nendobj\nq Q".utf8)
            : [UInt8](repeating: 0, count: streamBytes)
        let length = lengthText ?? (indirectLength ? "5 0 R" : String(content.count))
        return written(
            [
                Array("<< /Type /Catalog /Pages 2 0 R >>".utf8),
                Array("<< /Type /Pages /MediaBox [0 0 595 842] /Count 1 /Kids [ 3 0 R ] >>".utf8),
                Array("<< /Type /Page /Parent 2 0 R /Contents 4 0 R /MediaBox [0 0 595 842] >>".utf8),
                Array("<< /Length \(length) >>\nstream\n".utf8) + content + Array("\nendstream".utf8),
                Array(String(content.count).utf8),
            ], header: header)
    }

    /// The cases of test 5b: tokens across lines, strings, a comment, `/Length1` before `/Length`.
    static func tokens() -> Data {
        let page = Array(
            "<< /Type /Page\n/Parent 2 0 R /Resources 4 0 R\r\n/Contents 5 0 R /MediaBox [0 0\n595 842] % a comment 9 0 R\n>>"
                .utf8)
        var resources = Array("<< /Marker 7 /Note (a \\) (b) 1 0 R)\n".utf8)
        resources += Array("/Escapes (x\\ny\\053z\\\nw\r\nv) /Hex <48 65 6C6C6F> >>".utf8)
        return written(
            [
                Array("<< /Type /Catalog /Pages 2 0 R >>".utf8),
                Array("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
                page,
                resources,
                Array("<< /Length1 5 /Length \(streamBytes.count) >>\nstream\n".utf8) + streamBytes
                    + Array("\nendstream".utf8),
            ])
    }

    /// One page with a Type 0 font whose descendant and descriptor share one tag (not one the joiner hands out
    /// next, so a font the joiner leaves out of the mapping shows), as the redraw of the test's lines writes none.
    static func type0() -> Data {
        written([
            Array("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Array("<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 595 842] >>".utf8),
            Array("<< /Type /Page /Parent 2 0 R /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>".utf8),
            Array("<< /Length 0 >>\nstream\n\nendstream".utf8),
            Array(
                "<< /Type /Font /Subtype /Type0 /BaseFont /QWERTY+Song-Identity-H /Encoding /Identity-H /DescendantFonts [6 0 R] >>"
                    .utf8),
            Array("<< /Type /Font /Subtype /CIDFontType2 /BaseFont /QWERTY+Song /FontDescriptor 7 0 R >>".utf8),
            Array("<< /Type /FontDescriptor /FontName /QWERTY+Song /Flags 4 /FontFile2 8 0 R >>".utf8),
            Array("<< /Length 4 >>\nstream\nfont\nendstream".utf8),
        ])
    }

    /// A chunk whose table is an xref stream (PDF 1.5).
    static func withXrefStream() -> Data {
        var bytes = Array("%PDF-1.5\n%\u{C4}\u{E5}\n".utf8)
        let first = bytes.count
        bytes += Array("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n".utf8)
        let second = bytes.count
        bytes += Array("2 0 obj\n<< /Type /Pages /Kids [] /Count 0 >>\nendobj\n".utf8)
        let xref = bytes.count
        let entries: [UInt8] = [
            0, 0, 0, 1, UInt8(first >> 8), UInt8(first & 0xFF), 1, UInt8(second >> 8), UInt8(second & 0xFF),
        ]
        bytes += Array(
            "3 0 obj\n<< /Type /XRef /Size 4 /W [1 2 0] /Index [0 3] /Root 1 0 R /Length \(entries.count) >>\nstream\n"
                .utf8)
        bytes += entries + Array("\nendstream\nendobj\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return Data(bytes)
    }
}
