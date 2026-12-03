import CoreGraphics
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import PDFKit
import Testing

@testable import DokumentumCore

/// The guard's walk over a joined layer (#44, part 1, plan test 9; B1, B3): a real joined file is valid, and each
/// fault gives a problem. The value faults (B3) are written into the file by `JoinedFile`, which writes the table,
/// `startxref` and every `/Length` for the bytes as written, so only the value reader can see them; PDFKit and
/// CoreGraphics open those files with the same page count.
struct PDFLayoutCheckTests {
    /// A real joined file: 3 pages, page 2 rotated, through the real redraw and join, a chunk per page (so a font
    /// descriptor per chunk).
    static func joined() throws -> Data {
        let source = TestPDF.makeRaw(
            pages: [.bar(), .bar(keys: "/Rotate 90"), .bar()], info: "<< /Title (Rechnung) >>")
        let lines = Dictionary(uniqueKeysWithValues: (0..<3).map { ($0, StubRecognizer.boxedLines(["Zeile \($0)"])) })
        return try #require(
            TextLayer.rewrite(source, lines: lines, in: try TestSupport.makeTemporaryDirectory(), chunkPages: 1))
    }

    static func problems(_ data: Data) -> [String] {
        if case .problems(let problems) = PDFLayoutCheck.check(data) { return problems }
        return []
    }

    @Test func aJoinedFileIsValid() throws {
        let data = try Self.joined()
        #expect(PDFLayoutCheck.check(data) == .valid)
        // The rebuild of the tests writes it byte for byte.
        #expect(try JoinedFile(data).bytes() == data)
    }

    /// One fault of the walk.
    enum Fault: String, CaseIterable, CustomTestStringConvertible {
        case startxref, size, subsectionCount, offset, lengthPlus2, lengthMinus1, danglingReference, count, parent
        /// A `/Length` of `Int.max` (second review, finding 1): a problem, never a trap.
        case lengthMax
        case sharedTag, header
        /// B3: a font descriptor without its closing `>>`.
        case openDictionary
        /// B3: ` (abc` between a page dictionary and `endobj`.
        case literalString
        /// B3: a second value before `endobj`.
        case secondValue

        var testDescription: String { rawValue }

        var isValueFault: Bool { [.openDictionary, .literalString, .secondValue].contains(self) }

        func apply(to data: Data) throws -> Data {
            var file = try JoinedFile(data)
            switch self {
            case .startxref:
                return try file.bytes(startxrefDelta: 1)
            case .size:
                file.trailer = file.trailer.replacingOccurrences(
                    of: "/Size \(file.size)", with: "/Size \(file.size - 1)")
            case .subsectionCount:
                return try file.bytes(subsectionDelta: -1)
            case .offset:
                return try file.bytes(offsetDelta: (number: file.objects.last!.number, delta: 1))
            case .lengthPlus2, .lengthMinus1, .lengthMax:
                let index = try #require(file.objects.firstIndex { $0.stream != nil })
                let length = file.objects[index].stream!.count
                let changed = [.lengthPlus2: length + 2, .lengthMinus1: length - 1, .lengthMax: Int.max][self]!
                file.objects[index].value = file.objects[index].value.replacingOccurrences(
                    of: "/Length \(length)", with: "/Length \(changed)")
            case .danglingReference:
                let index = try file.index(ofType: "Page")
                file.objects[index].value = file.objects[index].value.replacing(
                    #/\/Contents \d+ 0 R/#, with: "/Contents \(file.size + 5) 0 R")
            case .count:
                let index = try #require(file.objects.firstIndex { $0.number == 1 })
                file.objects[index].value = file.objects[index].value.replacingOccurrences(
                    of: "/Count 3", with: "/Count 4")
            case .parent:
                let index = try file.index(ofType: "Page")
                file.objects[index].value = file.objects[index].value.replacingOccurrences(
                    of: "/Parent 1 0 R", with: "/Parent 2 0 R")
            case .sharedTag:
                let descriptors = file.objects.indices.filter {
                    file.objects[$0].value.contains("/Type /FontDescriptor")
                }
                try #require(descriptors.count >= 2)
                let tag = try #require(file.objects[descriptors[0]].value.firstMatch(of: #/\/FontName \/([A-Z]{6})\+/#))
                file.objects[descriptors[1]].value = file.objects[descriptors[1]].value.replacing(
                    #/\/FontName \/[A-Z]{6}\+/#, with: "/FontName /\(tag.1)+")
            case .header:
                var bytes = [UInt8](try file.bytes())
                bytes[7] = UInt8(ascii: "5")
                return Data(bytes)
            case .openDictionary:
                let index = file.objects.firstIndex { $0.value.contains("/Type /FontDescriptor") }!
                file.objects[index].value = String(file.objects[index].value.dropLast(3))
            case .literalString:
                let index = try file.index(ofType: "Page")
                file.objects[index].value += " (abc"
            case .secondValue:
                let index = try file.index(ofType: "Page")
                file.objects[index].value += " 0"
            }
            return try file.bytes()
        }
    }

    /// Plan test 9: each fault gives a problem, for the value faults (B3) while CoreGraphics and PDFKit open the file
    /// with the same page count. *Counter-proofs:* removing each check makes its own case pass (named per case in
    /// the PR); a reader that closes open containers at EOL passes `openDictionary`; one that skips bytes it does
    /// not know passes `literalString`; one that stops after the first value without requiring EOL and `endobj`
    /// passes `secondValue`; a walk without the value reader passes all three; without the bound before the addition
    /// `lengthMax` stops the test process on the overflow (run on its own).
    @Test(arguments: Fault.allCases)
    func eachFaultIsFound(_ fault: Fault) throws {
        let faulty = try fault.apply(to: try Self.joined())

        #expect(!Self.problems(faulty).isEmpty, "no problem found")
        if fault.isValueFault {
            let document = try #require(PDFDocument(data: faulty), "PDFKit opens it")
            let cg = try #require(TextLayer.cgDocument(faulty), "CoreGraphics opens it")
            #expect(document.pageCount == 3)
            #expect(cg.numberOfPages == 3)
        }
    }

    /// N15: the walk checks for cancellation every 256 objects and reports the count there.
    @Test func theWalkStopsWhenCancelled() throws {
        let file = try JoinedFile(try Self.joined())
        var many = file
        // Enough objects for one check: copies of the last object under new numbers.
        let template = file.objects.last!
        for number in (file.size)..<(file.size + 300) {
            many.objects.append((number, template.value, template.stream))
        }
        many.trailer = many.trailer.replacingOccurrences(of: "/Size \(file.size)", with: "/Size \(file.size + 300)")
        let data = try many.bytes()
        var reports: [Int] = []

        #expect(PDFLayoutCheck.check(data, onObjects: { reports.append($0) }, isCancelled: { false }) == .valid)
        #expect(reports == [256])
        #expect(PDFLayoutCheck.check(data, onObjects: { _ in }, isCancelled: { true }) == .cancelled)
    }
}

/// A joined layer as its objects, written back with its table, `startxref` and offsets for the bytes as written.
struct JoinedFile {
    var header: [UInt8]
    var objects: [(number: Int, value: String, stream: [UInt8]?)]
    var trailer: String

    /// The table's `N`.
    var size: Int { (objects.map(\.number).max() ?? 0) + 1 }

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        var position = 0
        func line() throws -> [UInt8] {
            let end = try #require(bytes[position...].firstIndex(of: 0x0A))
            defer { position = end + 1 }
            return Array(bytes[position..<end])
        }
        _ = try line()
        _ = try line()
        header = Array(bytes[0..<position])
        objects = []
        while !bytes[position...].starts(with: Array("xref\n".utf8)) {
            let head = String(decoding: try line(), as: UTF8.self)
            let number = try #require(Int(head.dropLast(" 0 obj".count)))
            let value = String(decoding: try line(), as: UTF8.self)
            let after = String(decoding: try line(), as: UTF8.self)
            if after == "stream" {
                let length = try #require(value.firstMatch(of: #/\/Length (\d+) /#).map { Int($0.1)! })
                let stream = Array(bytes[position..<(position + length)])
                position += length + 1
                #expect(try line() == Array("endstream".utf8))
                #expect(try line() == Array("endobj".utf8))
                objects.append((number, value, stream))
            } else {
                #expect(after == "endobj")
                objects.append((number, value, nil))
            }
        }
        let tail = String(decoding: bytes[position...], as: UTF8.self)
        let start = try #require(tail.range(of: "trailer\n")).upperBound
        trailer = String(tail[start...].prefix { $0 != "\n" })
    }

    func index(ofType type: String) throws -> Int {
        try #require(objects.firstIndex { $0.value.contains("/Type /\(type) ") })
    }

    /// The file, objects in their order, offsets and table for these bytes; the deltas write a fault into the table
    /// or `startxref`.
    func bytes(
        startxrefDelta: Int = 0, subsectionDelta: Int = 0, offsetDelta: (number: Int, delta: Int)? = nil
    ) throws -> Data {
        var bytes = header
        var offsets: [Int: Int] = [:]
        for object in objects {
            offsets[object.number] = bytes.count
            bytes += Array("\(object.number) 0 obj\n\(object.value)\n".utf8)
            if let stream = object.stream {
                bytes += Array("stream\n".utf8) + stream + Array("\nendstream\nendobj\n".utf8)
            } else {
                bytes += Array("endobj\n".utf8)
            }
        }
        let xref = bytes.count
        var table = "xref\n0 \(size + subsectionDelta)\n0000000000 65535 f \n"
        for number in 1..<size {
            var offset = try #require(offsets[number])
            if let offsetDelta, offsetDelta.number == number { offset += offsetDelta.delta }
            table += try PDFWriter.xrefEntry(offset: offset)
        }
        table += "trailer\n\(trailer)\nstartxref\n\(xref + startxrefDelta)\n%%EOF\n"
        return Data(bytes + Array(table.utf8))
    }
}
