import Foundation

@testable import DokumentumCore

/// The structural check of the app's PDF writer (pklnx/dokumentum-legacy#451, plan test 8): reads the file's bytes itself, never through
/// PDFKit or CoreGraphics, which open and repair a file whose offsets or lengths are wrong (review P4 on pklnx/dokumentum-legacy#451). It is
/// a test of `PDFWriter`'s own layout, not a general PDF parser: one-line dictionaries, direct `/Length`s, one classic
/// cross-reference subsection. A change of the writer's layout changes this checker in the same pull request.
///
/// What it checks, in order:
/// - the header `%PDF-1.4` and a binary comment line;
/// - a walk from the header to `xref`: each object begins `<n> 0 obj` on its own line, its dictionary or array on the
///   next; a stream's `/Length` bytes after `stream` + EOL are followed directly by EOL, `endstream`, EOL, `endobj`,
///   EOL (it never searches for `endstream`, which JPEG bytes can contain); anything else ends with `endobj` + EOL;
/// - the cross-reference table: one subsection `0 N`, 20-byte entries, entry 0 `0000000000 65535 f`, the in-use
///   entries exactly the objects the walk met, at exactly the offsets where it met them;
/// - the trailer: `/Size` is `N`, `/Root` and `/Info` name objects the walk met; `startxref` is the position of
///   `xref`, and the file ends with `%%EOF` + EOL;
/// - the object graph: the catalog has only `/Type /Catalog` and `/Pages`; the page tree's `/Kids` exist and `/Count`
///   is their number (and `pages` when given); each page has only keys of `TextLayer.pageKeys`, its `/Parent` is the
///   tree, its `/Contents` a stream, its `/Im0` an image stream; each image's `/Width`, `/Height` and number of
///   components match its JPEG's frame header; its `/ColorSpace` is `/DeviceGray`, `/DeviceRGB` or `[/ICCBased n 0 R]`
///   with a profile stream whose `/N` matches; no profile is written twice; the Info dictionary has `/CreationDate`
///   and `/ModDate`.
///
/// **The joined text layer** (#44, part 1, plan test 5): `joinedProblems(in:rotations:)` walks a file of
/// `PDFChunkJoiner` the same way (header, walk, table, trailer), with hex strings and `null` as values, and checks
/// its object graph instead: every reference resolves; the catalog has only `/Type /Catalog /Pages`, and it is the
/// only catalog; one page tree, its `/Count` the number of `/Kids` and of `rotations`; each page has only keys of
/// `TextLayer.pageKeys`, its `/Parent` is the tree, a `/MediaBox`, its `/Contents` a stream, and `/Rotate` exactly
/// when its rotation is not 0; no Info of a chunk is left (no dictionary but the trailer's Info holds `/Producer`);
/// no literal string outside streams; **the tags**: no two font descriptors share a subset tag, a simple font's
/// `/BaseFont` tag is its descriptor's `/FontName` tag, a Type 0 font's `/BaseFont` tag is its descendant's
/// `/BaseFont` tag, which is the descendant's descriptor's `/FontName` tag. It is a third reader beside the joiner and
/// `PDFLayoutCheck`, written for the tests.
enum PDFStructureCheck {
    /// The problems found, in the order above; empty when the file is valid. The walk stops at the first object it
    /// cannot read, the table at its first entry it cannot read.
    static func problems(in data: Data, pages: Int? = nil) -> [String] {
        var check = Checker(bytes: [UInt8](data))
        check.run(pages: pages)
        return check.problems
    }

    /// The problems of a joined text layer whose pages have `rotations`; empty when it is valid.
    static func joinedProblems(in data: Data, rotations: [Int]) -> [String] {
        var check = Checker(bytes: [UInt8](data))
        check.runJoined(rotations: rotations)
        return check.problems
    }

    /// The objects of a valid file by number, for tests that look into them; `nil` when the walk fails.
    static func objects(in data: Data) -> [Int: Object]? {
        var check = Checker(bytes: [UInt8](data))
        guard var position = check.header(), check.walk(from: &position) else { return nil }
        return check.objects
    }

    /// A PDF value, as far as the writer's layout uses them.
    indirect enum Value: Equatable {
        case dictionary([String: Value])
        case array([Value])
        case name(String)
        case integer(Int)
        case real(Double)
        case reference(Int)
        case boolean(Bool)
        case string(String)
        case hexString([UInt8])
        case null

        subscript(key: String) -> Value? {
            if case .dictionary(let entries) = self { entries[key] } else { nil }
        }
        var integer: Int? { if case .integer(let value) = self { value } else { nil } }
        var reference: Int? { if case .reference(let value) = self { value } else { nil } }
        var name: String? { if case .name(let value) = self { value } else { nil } }
        var keys: Set<String> { if case .dictionary(let entries) = self { Set(entries.keys) } else { [] } }
        var hexBytes: [UInt8]? { if case .hexString(let bytes) = self { bytes } else { nil } }

        /// Every reference in the value.
        var references: [Int] {
            switch self {
            case .reference(let number): [number]
            case .array(let elements): elements.flatMap(\.references)
            case .dictionary(let entries): entries.values.flatMap(\.references)
            default: []
            }
        }

        /// Whether the value holds a literal string.
        var hasLiteralString: Bool {
            switch self {
            case .string: true
            case .array(let elements): elements.contains(where: \.hasLiteralString)
            case .dictionary(let entries): entries.values.contains(where: \.hasLiteralString)
            default: false
            }
        }
    }

    /// One object the walk met.
    struct Object {
        var offset: Int
        var value: Value
        /// The stream's bytes, for a stream.
        var stream: Range<Int>?
    }

    private struct Checker {
        let bytes: [UInt8]
        var problems: [String] = []
        var objects: [Int: Object] = [:]

        mutating func run(pages: Int?) {
            guard var position = header() else { return }
            guard walk(from: &position) else { return }
            let xref = position
            guard let size = table(at: &position) else { return }
            guard let trailer = trailer(at: &position, size: size, xref: xref) else { return }
            graph(trailer: trailer, pages: pages)
        }

        mutating func runJoined(rotations: [Int]) {
            guard var position = header() else { return }
            guard walk(from: &position) else { return }
            let xref = position
            guard let size = table(at: &position) else { return }
            guard let trailer = trailer(at: &position, size: size, xref: xref) else { return }
            joinedGraph(trailer: trailer, rotations: rotations)
        }

        // MARK: The joined file's graph

        mutating func joinedGraph(trailer: Value, rotations: [Int]) {
            for number in objects.keys.sorted() {
                let value = objects[number]!.value
                for target in value.references where objects[target] == nil {
                    problems.append("obj \(number): a reference to \(target), no object")
                }
                if value.hasLiteralString { problems.append("obj \(number): a literal string") }
            }
            let catalogs = objects.values.filter { $0.value["Type"]?.name == "Catalog" }
            let trees = objects.values.filter { $0.value["Type"]?.name == "Pages" }
            if catalogs.count != 1 || trees.count != 1 { problems.append("not one catalog and one page tree") }
            let infoNumber = trailer["Info"]?.reference
            for number in objects.keys.sorted() where number != infoNumber {
                if objects[number]!.value["Producer"] != nil { problems.append("obj \(number): an Info of a chunk") }
            }
            guard let root = trailer["Root"]?.reference, let catalog = objects[root]?.value else { return }
            if catalog.keys != ["Type", "Pages"] || catalog["Type"]?.name != "Catalog" {
                problems.append("catalog: not only `/Type /Catalog /Pages`")
            }
            guard let treeNumber = catalog["Pages"]?.reference, let tree = objects[treeNumber]?.value,
                tree["Type"]?.name == "Pages", case .array(let kids)? = tree["Kids"]
            else {
                problems.append("page tree: no /Type /Pages with /Kids")
                return
            }
            if tree["Count"]?.integer != kids.count { problems.append("page tree: /Count is not the number of /Kids") }
            if kids.count != rotations.count {
                problems.append("page tree: \(kids.count) pages, not \(rotations.count)")
            }
            for (index, kid) in kids.enumerated() {
                guard let number = kid.reference, let page = objects[number]?.value, page["Type"]?.name == "Page" else {
                    problems.append("page \(index): /Kids names no page")
                    continue
                }
                if !page.keys.isSubset(of: TextLayer.pageKeys) {
                    problems.append("page \(index): a key outside the list")
                }
                if page["Parent"]?.reference != treeNumber { problems.append("page \(index): /Parent is not the tree") }
                if case .array(let box)? = page["MediaBox"], box.count == 4 {
                } else {
                    problems.append("page \(index): no /MediaBox")
                }
                if page["Contents"]?.reference.flatMap({ objects[$0]?.stream }) == nil {
                    problems.append("page \(index): /Contents names no stream")
                }
                let expected = index < rotations.count ? rotations[index] : 0
                if page["Rotate"]?.integer != (expected == 0 ? nil : expected) {
                    problems.append("page \(index): /Rotate is not \(expected)")
                }
            }
            tags()
        }

        /// The subset tags of the fonts (B2).
        mutating func tags() {
            var seen: [String: Int] = [:]
            for number in objects.keys.sorted() {
                let value = objects[number]!.value
                guard value["Type"]?.name == "FontDescriptor", let tag = Self.tag(value["FontName"]?.name) else {
                    continue
                }
                if let other = seen[tag] { problems.append("obj \(number): the tag \(tag) of obj \(other) too") }
                seen[tag] = number
            }
            for number in objects.keys.sorted() {
                let font = objects[number]!.value
                guard font["Type"]?.name == "Font", let base = font["BaseFont"]?.name else { continue }
                if font["Subtype"]?.name == "Type0" {
                    guard case .array(let descendants)? = font["DescendantFonts"], let first = descendants.first,
                        let descendant = first.reference.flatMap({ objects[$0]?.value })
                    else {
                        problems.append("obj \(number): a Type 0 font without its descendant")
                        continue
                    }
                    if Self.tag(base) != Self.tag(descendant["BaseFont"]?.name) {
                        problems.append("obj \(number): a Type 0 font's tag is not its descendant's")
                    }
                    let descriptor = descendant["FontDescriptor"]?.reference.flatMap { objects[$0]?.value }
                    if Self.tag(descendant["BaseFont"]?.name) != Self.tag(descriptor?["FontName"]?.name) {
                        problems.append("obj \(number): a descendant's tag is not its descriptor's")
                    }
                } else if let descriptor = font["FontDescriptor"]?.reference.flatMap({ objects[$0]?.value }) {
                    if Self.tag(base) != Self.tag(descriptor["FontName"]?.name) {
                        problems.append("obj \(number): a font's tag is not its descriptor's")
                    }
                }
            }
        }

        /// The six capitals before `+`, or `nil`.
        static func tag(_ name: String?) -> String? {
            guard let name, name.count > 7, Array(name)[6] == "+",
                name.prefix(6).allSatisfy({ $0.isASCII && $0.isUppercase })
            else { return nil }
            return String(name.prefix(6))
        }

        // MARK: Header and walk

        mutating func header() -> Int? {
            let start = Array("%PDF-1.4\n%".utf8)
            guard bytes.starts(with: start) else {
                problems.append("header: not %PDF-1.4")
                return nil
            }
            guard let end = lineEnd(from: start.count), end - start.count >= 4,
                bytes[start.count..<end].allSatisfy({ $0 >= 128 })
            else {
                problems.append("header: no binary comment line")
                return nil
            }
            return end + 1
        }

        /// Walks the objects up to `xref`; `false` when it stops on something it cannot read.
        mutating func walk(from position: inout Int) -> Bool {
            while !matches("xref\n", at: position) {
                guard let line = line(at: position), let number = Self.objectNumber(line.text) else {
                    problems.append("offset \(position): no object")
                    return false
                }
                if objects[number] != nil { problems.append("obj \(number): twice") }
                guard let body = self.line(at: line.next), let value = Tokens.parse(body.text) else {
                    problems.append("obj \(number): no one-line dictionary or array")
                    return false
                }
                var object = Object(offset: position, value: value)
                if matches("stream\n", at: body.next) {
                    guard let length = value["Length"]?.integer, length >= 0 else {
                        problems.append("obj \(number): a stream without a direct /Length")
                        return false
                    }
                    let start = body.next + 7
                    let end = start + length
                    guard end <= bytes.count, matches("\nendstream\nendobj\n", at: end) else {
                        problems.append("obj \(number): /Length does not end at endstream")
                        return false
                    }
                    object.stream = start..<end
                    position = end + 18
                } else if matches("endobj\n", at: body.next) {
                    position = body.next + 7
                } else {
                    problems.append("obj \(number): no endobj")
                    return false
                }
                objects[number] = object
            }
            return true
        }

        static func objectNumber(_ line: String) -> Int? {
            let parts = line.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[1] == "0", parts[2] == "obj", let number = Int(parts[0]), number > 0,
                String(number) == parts[0]
            else { return nil }
            return number
        }

        // MARK: Table and trailer

        /// The cross-reference table; its `N`, or `nil` when it cannot be read.
        mutating func table(at position: inout Int) -> Int? {
            position += 5
            guard let header = line(at: position) else {
                problems.append("xref: no subsection")
                return nil
            }
            let parts = header.text.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "0", let size = Int(parts[1]), size > 0 else {
                problems.append("xref: the subsection is not `0 N`")
                return nil
            }
            position = header.next
            for number in 0..<size {
                guard position + 20 <= bytes.count else {
                    problems.append("xref entry \(number): missing")
                    return nil
                }
                let entry = String(decoding: bytes[position..<position + 20], as: UTF8.self)
                position += 20
                if number == 0 {
                    if entry != "0000000000 65535 f \n" { problems.append("xref entry 0: not `0000000000 65535 f`") }
                    continue
                }
                let digits = entry.prefix(10)
                guard entry.hasSuffix(" 00000 n \n"), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                    let offset = Int(digits)
                else {
                    problems.append("xref entry \(number): not an in-use 20-byte entry")
                    continue
                }
                guard let object = objects[number] else {
                    problems.append("xref entry \(number): no object \(number) in the file")
                    continue
                }
                if object.offset != offset { problems.append("xref entry \(number): offset is not `\(number) 0 obj`") }
            }
            for number in objects.keys.sorted() where number >= size {
                problems.append("obj \(number): not in the xref table")
            }
            return size
        }

        mutating func trailer(at position: inout Int, size: Int, xref: Int) -> Value? {
            guard matches("trailer\n", at: position), let line = line(at: position + 8),
                let trailer = Tokens.parse(line.text)
            else {
                problems.append("trailer: missing")
                return nil
            }
            if trailer["Size"]?.integer != size { problems.append("trailer: /Size is not \(size)") }
            for key in ["Root", "Info"] where trailer[key]?.reference.flatMap({ objects[$0] }) == nil {
                problems.append("trailer: /\(key) names no object")
            }
            position = line.next
            guard matches("startxref\n", at: position), let offset = self.line(at: position + 10) else {
                problems.append("startxref: missing")
                return nil
            }
            if Int(offset.text) != xref { problems.append("startxref: not the `xref` position") }
            if !matches("%%EOF\n", at: offset.next) || offset.next + 6 != bytes.count {
                problems.append("end: not `%%EOF` + EOL")
            }
            return trailer
        }

        // MARK: Object graph

        mutating func graph(trailer: Value, pages expected: Int?) {
            guard let root = trailer["Root"]?.reference, let catalog = objects[root]?.value else { return }
            if catalog.keys != ["Type", "Pages"] || catalog["Type"]?.name != "Catalog" {
                problems.append("catalog: not only `/Type /Catalog /Pages`")
            }
            guard let treeNumber = catalog["Pages"]?.reference, let tree = objects[treeNumber]?.value else {
                problems.append("catalog: /Pages names no object")
                return
            }
            guard tree["Type"]?.name == "Pages", case .array(let kids)? = tree["Kids"] else {
                problems.append("page tree: no /Type /Pages with /Kids")
                return
            }
            if tree["Count"]?.integer != kids.count { problems.append("page tree: /Count is not the number of /Kids") }
            if let expected, kids.count != expected {
                problems.append("page tree: \(kids.count) pages, not \(expected)")
            }
            var profiles: [Int] = []
            for (index, kid) in kids.enumerated() {
                guard let number = kid.reference, let page = objects[number]?.value, page["Type"]?.name == "Page" else {
                    problems.append("page \(index): /Kids names no page")
                    continue
                }
                if !page.keys.isSubset(of: TextLayer.pageKeys) {
                    problems.append("page \(index): a key outside the list")
                }
                if page["Parent"]?.reference != treeNumber { problems.append("page \(index): /Parent is not the tree") }
                if page["Contents"]?.reference.flatMap({ objects[$0]?.stream }) == nil {
                    problems.append("page \(index): /Contents names no stream")
                }
                guard let imageNumber = page["Resources"]?["XObject"]?["Im0"]?.reference,
                    let image = objects[imageNumber], let stream = image.stream,
                    image.value["Subtype"]?.name == "Image"
                else {
                    problems.append("page \(index): /Im0 names no image stream")
                    continue
                }
                checkImage(image.value, jpeg: stream, page: index, profiles: &profiles)
            }
            let streams = profiles.compactMap { objects[$0]?.stream.map { Array(bytes[$0]) } }
            if Set(streams.map { Data($0) }).count != Set(profiles).count {
                problems.append("profiles: one written twice")
            }
            if let info = trailer["Info"]?.reference.flatMap({ objects[$0]?.value }),
                info["CreationDate"] == nil || info["ModDate"] == nil
            {
                problems.append("info: no /CreationDate and /ModDate")
            }
        }

        mutating func checkImage(_ image: Value, jpeg: Range<Int>, page index: Int, profiles: inout [Int]) {
            guard let frame = Self.jpegFrame(bytes[jpeg]) else {
                problems.append("page \(index): the image is no JPEG with a frame header")
                return
            }
            if image["Width"]?.integer != frame.width || image["Height"]?.integer != frame.height {
                problems.append("page \(index): /Width and /Height are not the JPEG's")
            }
            let components: Int?
            switch image["ColorSpace"] {
            case .name("DeviceGray")?: components = 1
            case .name("DeviceRGB")?: components = 3
            case .array(let entries)? where entries.count == 2 && entries[0] == .name("ICCBased"):
                guard let number = entries[1].reference, let profile = objects[number], profile.stream != nil else {
                    problems.append("page \(index): /ICCBased names no profile stream")
                    return
                }
                if !profiles.contains(number) { profiles.append(number) }
                components = profile.value["N"]?.integer
            default:
                components = nil
            }
            if components != frame.components {
                problems.append("page \(index): the colour space's components are not the JPEG's")
            }
        }

        /// Width, height and number of components from a JPEG's frame header (SOF0…SOF15 but DHT, JPG, DAC).
        static func jpegFrame(_ jpeg: ArraySlice<UInt8>) -> (width: Int, height: Int, components: Int)? {
            let bytes = Array(jpeg)
            guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
            var position = 2
            while position + 4 <= bytes.count, bytes[position] == 0xFF {
                let marker = bytes[position + 1]
                let length = Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
                if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                    guard position + 10 <= bytes.count else { return nil }
                    let height = Int(bytes[position + 5]) << 8 | Int(bytes[position + 6])
                    let width = Int(bytes[position + 7]) << 8 | Int(bytes[position + 8])
                    return (width, height, Int(bytes[position + 9]))
                }
                position += 2 + length
            }
            return nil
        }

        // MARK: Bytes

        func matches(_ text: String, at position: Int) -> Bool {
            let expected = Array(text.utf8)
            return position >= 0 && position + expected.count <= bytes.count
                && bytes[position..<position + expected.count].elementsEqual(expected)
        }

        func lineEnd(from position: Int) -> Int? {
            guard position < bytes.count else { return nil }
            return bytes[position...].firstIndex(of: 0x0A)
        }

        /// The line at `position` without its EOL, and where the next begins.
        func line(at position: Int) -> (text: String, next: Int)? {
            guard let end = lineEnd(from: position) else { return nil }
            return (String(decoding: bytes[position..<end], as: UTF8.self), end + 1)
        }
    }

    /// The tokens and values of one line.
    enum Tokens {
        /// The one value the whole line holds, or `nil`.
        static func parse(_ line: String) -> Value? {
            var tokens = tokenize(line)[...]
            guard let value = value(&tokens), tokens.isEmpty else { return nil }
            return value
        }

        private static func tokenize(_ line: String) -> [String] {
            var tokens: [String] = []
            var characters = Array(line)[...]
            while let first = characters.first {
                if first == " " {
                    characters.removeFirst()
                } else if first == "<", characters.dropFirst().first != "<" {
                    // A hex string.
                    guard let end = characters.firstIndex(of: ">") else { return ["?"] }
                    tokens.append(String(characters[characters.startIndex...end]))
                    characters = characters[(end + 1)...]
                } else if first == "<" || first == ">" {
                    guard characters.count >= 2, characters.dropFirst().first == first else { return ["?"] }
                    tokens.append(String([first, first]))
                    characters.removeFirst(2)
                } else if first == "[" || first == "]" {
                    tokens.append(String(first))
                    characters.removeFirst()
                } else if first == "(" {
                    var depth = 0
                    var text = ""
                    while let character = characters.popFirst() {
                        text.append(character)
                        if character == "\\", let escaped = characters.popFirst() {
                            text.append(escaped)
                        } else if character == "(" {
                            depth += 1
                        } else if character == ")" {
                            depth -= 1
                            if depth == 0 { break }
                        }
                    }
                    guard depth == 0 else { return ["?"] }
                    tokens.append(text)
                } else {
                    var text = String(first)
                    characters.removeFirst()
                    while let next = characters.first, !" <>[]()/".contains(next) {
                        text.append(next)
                        characters.removeFirst()
                    }
                    tokens.append(text)
                }
            }
            return tokens
        }

        private static func value(_ tokens: inout ArraySlice<String>) -> Value? {
            guard let token = tokens.popFirst() else { return nil }
            switch token {
            case "<<":
                var entries: [String: Value] = [:]
                while let next = tokens.first, next != ">>" {
                    guard next.hasPrefix("/"), next.count > 1 else { return nil }
                    tokens.removeFirst()
                    guard let entry = value(&tokens) else { return nil }
                    entries[String(next.dropFirst())] = entry
                }
                guard tokens.popFirst() == ">>" else { return nil }
                return .dictionary(entries)
            case "[":
                var entries: [Value] = []
                while let next = tokens.first, next != "]" {
                    guard let entry = value(&tokens) else { return nil }
                    entries.append(entry)
                }
                guard tokens.popFirst() == "]" else { return nil }
                return .array(entries)
            case "true": return .boolean(true)
            case "false": return .boolean(false)
            case "null": return .null
            default:
                if token.hasPrefix("<"), token.hasSuffix(">"), token.count >= 2 {
                    let digits = Array(token.dropFirst().dropLast())
                    guard digits.count % 2 == 0, digits.allSatisfy(\.isHexDigit) else { return nil }
                    return .hexString(
                        stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! })
                }
                if token.hasPrefix("/"), token.count > 1 { return .name(String(token.dropFirst())) }
                if token.hasPrefix("(") { return .string(token) }
                if let integer = Int(token) {
                    // `n 0 R`: a reference.
                    if tokens.count >= 2, tokens[tokens.startIndex] == "0", tokens[tokens.startIndex + 1] == "R" {
                        tokens.removeFirst(2)
                        return .reference(integer)
                    }
                    return .integer(integer)
                }
                if let real = Double(token), token.contains(".") { return .real(real) }
                return nil
            }
        }
    }
}
