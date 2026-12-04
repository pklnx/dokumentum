import Foundation

/// The guard's walk over a joined text layer (#44, part 1; plan revisions 1 and 2, B1, B3, N15): it reads the file
/// itself, in place in the mapped bytes, **never through PDFKit or CoreGraphics**, which open and repair a file whose
/// offsets, lengths, table or object values are wrong (the plan reviews' probes: a wrong `startxref`, `/Size`,
/// subsection count, `/Length`, a dictionary without its `>>`, a stray value before `endobj` all render
/// pixel-identical). It checks `PDFChunkJoiner`'s one layout exactly, not general PDF, and shares no code with the
/// joiner's tokeniser, so a bug in one cannot hide in the other.
///
/// What it checks, in order (any problem keeps the stored bytes: `TextLayer.GuardFailure.layout`):
/// - the header `%PDF-1.4` and a binary comment line;
/// - a walk from the header to `xref`: each object starts `n 0 obj` on its own line (`n` ≥ 1, no leading zero); its
///   **value is read whole by a strict reader** of the layout's closed grammar: `<<` `>>` `[` `]`, names (regular
///   characters, `#` only with two hex digits), integers and reals, `true`, `false`, `null`, hex strings of an even
///   number of hex digits, references `n 0 R`, tokens separated by single spaces; exactly one value, keys that are
///   names, containers balanced (an explicit stack of at most 64 levels), all on its one line. Anything else, a `(`,
///   `{`, `%`, a bare `R`, a second value, a value that runs past its line, is a problem. Then EOL and `endobj` EOL,
///   or, for a dictionary with a direct integer `/Length`, EOL `stream` EOL, the `/Length` bytes, EOL `endstream` EOL
///   `endobj` EOL;
/// - the cross-reference table: one subsection `0 N` with 20-byte entries, entry 0 `0000000000 65535 f`, every other
///   entry in use and at exactly the offset where the walk met its object, no object the table does not name;
/// - the trailer on one line: `/Size` is `N`, `/Root` and `/Info` name objects; `startxref` is the position of
///   `xref`, and the file ends with `%%EOF` EOL;
/// - every reference names an object of the file;
/// - the catalog holds only `/Type /Catalog` and `/Pages`; the page tree's `/Count` is the number of its `/Kids`,
///   each kid is a `/Type /Page` whose `/Parent` is the tree;
/// - no two font descriptors share a subset tag in their `/FontName` (B2).
///
/// After every 256 objects it reports the count (`onObjects`) and checks `isCancelled` (N15).
enum PDFLayoutCheck {
    enum Result: Equatable {
        case valid
        /// What is wrong, in the order above; the walk stops at the first object it cannot read.
        case problems([String])
        case cancelled
    }

    /// How often the walk reports and checks for cancellation, in objects.
    static let objectsPerCheck = 256

    static func check(
        _ data: Data, onObjects: ((Int) -> Void)? = nil, isCancelled: @escaping () -> Bool = { Task.isCancelled }
    ) -> Result {
        data.withUnsafeBytes { bytes in
            var walker = Walker(bytes: bytes, onObjects: onObjects, isCancelled: isCancelled)
            return walker.run()
        }
    }

    /// A value of the layout, as far as the checks after the walk need it.
    indirect enum Value: Equatable {
        case dictionary([String: Value])
        case array([Value])
        case name(String)
        case integer(Int)
        case real
        case hexString
        case boolean
        case null
        case reference(Int)

        subscript(key: String) -> Value? {
            if case .dictionary(let entries) = self { entries[key] } else { nil }
        }
        var integer: Int? { if case .integer(let value) = self { value } else { nil } }
        var reference: Int? { if case .reference(let value) = self { value } else { nil } }
        var name: String? { if case .name(let value) = self { value } else { nil } }
        var keys: Set<String> { if case .dictionary(let entries) = self { Set(entries.keys) } else { [] } }
    }

    private struct Stop: Error {
        let problem: String?
    }

    private struct Walker {
        let bytes: UnsafeRawBufferPointer
        let onObjects: ((Int) -> Void)?
        let isCancelled: () -> Bool
        var problems: [String] = []
        /// Where each object begins.
        var offsets: [Int: Int] = [:]
        /// The values the graph check needs: catalogs, page trees, pages, font descriptors.
        var kept: [Int: Value] = [:]
        /// Every reference met, with the object it was met in.
        var references: [(from: Int, to: Int)] = []

        init(bytes: UnsafeRawBufferPointer, onObjects: ((Int) -> Void)?, isCancelled: @escaping () -> Bool) {
            self.bytes = bytes
            self.onObjects = onObjects
            self.isCancelled = isCancelled
        }

        mutating func run() -> Result {
            do {
                var position = try header()
                try walk(from: &position)
                let xref = position
                let size = try table(at: &position)
                let trailer = try trailer(at: &position, size: size, xref: xref)
                for reference in references where offsets[reference.to] == nil || reference.to >= size {
                    problems.append("obj \(reference.from): a reference to \(reference.to), no object")
                }
                graph(trailer)
            } catch let stop as Stop {
                guard let problem = stop.problem else { return .cancelled }
                problems.append(problem)
            } catch {
                problems.append("\(error)")
            }
            return problems.isEmpty ? .valid : .problems(problems)
        }

        // MARK: Header and walk

        func header() throws -> Int {
            let start = Array("%PDF-1.4\n%".utf8)
            guard bytes.count > start.count, bytes.starts(with: start) else {
                throw Stop(problem: "header: not %PDF-1.4")
            }
            guard let end = lineEnd(from: start.count), end - start.count >= 4,
                bytes[start.count..<end].allSatisfy({ $0 >= 128 })
            else { throw Stop(problem: "header: no binary comment line") }
            return end + 1
        }

        mutating func walk(from position: inout Int) throws {
            var count = 0
            while !matches("xref\n", at: position) {
                guard let head = lineEnd(from: position), let number = objectNumber(position..<head) else {
                    throw Stop(problem: "offset \(position): no `n 0 obj` line")
                }
                if offsets[number] != nil { problems.append("obj \(number): twice") }
                offsets[number] = position
                guard let end = lineEnd(from: head + 1) else { throw Stop(problem: "obj \(number): no value line") }
                let value: Value
                do {
                    value = try ValueReader(bytes: bytes, range: (head + 1)..<end).read()
                } catch let error as ValueReader.Problem {
                    throw Stop(problem: "obj \(number): \(error.text)")
                }
                collectReferences(value, from: number)
                if let type = value["Type"]?.name, ["Catalog", "Pages", "Page", "FontDescriptor"].contains(type) {
                    kept[number] = value
                }
                let next = end + 1
                if matches("endobj\n", at: next) {
                    position = next + 7
                } else if matches("stream\n", at: next) {
                    guard let length = value["Length"]?.integer, length >= 0 else {
                        throw Stop(problem: "obj \(number): a stream without a direct /Length")
                    }
                    let start = next + 7
                    // Compared before the addition, so a `/Length` near `Int.max` is a problem, never a trap.
                    guard length <= bytes.count - start, matches("\nendstream\nendobj\n", at: start + length) else {
                        throw Stop(problem: "obj \(number): /Length does not end at endstream")
                    }
                    let streamEnd = start + length
                    position = streamEnd + 18
                } else {
                    throw Stop(problem: "obj \(number): no EOL and endobj after its value")
                }
                count += 1
                if count % objectsPerCheck == 0 {
                    onObjects?(count)
                    if isCancelled() { throw Stop(problem: nil) }
                }
            }
        }

        /// `n 0 obj` with `n` ≥ 1 and no leading zero.
        func objectNumber(_ range: Range<Int>) -> Int? {
            let suffix = Array(" 0 obj".utf8)
            guard range.count > suffix.count,
                bytes[(range.upperBound - suffix.count)..<range.upperBound].elementsEqual(suffix)
            else { return nil }
            let digits = bytes[range.lowerBound..<(range.upperBound - suffix.count)]
            guard !digits.isEmpty, digits.count <= 10, digits.first != 0x30,
                digits.allSatisfy({ (0x30...0x39).contains($0) })
            else { return nil }
            return digits.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        }

        mutating func collectReferences(_ value: Value, from number: Int) {
            switch value {
            case .reference(let target): references.append((number, target))
            case .array(let elements): for element in elements { collectReferences(element, from: number) }
            case .dictionary(let entries): for entry in entries.values { collectReferences(entry, from: number) }
            default: break
            }
        }

        // MARK: Table and trailer

        mutating func table(at position: inout Int) throws -> Int {
            position += 5
            guard let end = lineEnd(from: position) else { throw Stop(problem: "xref: no subsection") }
            let header = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[position..<end]), as: UTF8.self)
            let parts = header.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "0", let size = Int(parts[1]), size > 0, String(size) == parts[1] else {
                throw Stop(problem: "xref: the subsection is not `0 N`")
            }
            position = end + 1
            for number in 0..<size {
                guard position + 20 <= bytes.count else { throw Stop(problem: "xref entry \(number): missing") }
                let entry = String(
                    decoding: UnsafeRawBufferPointer(rebasing: bytes[position..<position + 20]), as: UTF8.self)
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
                guard let walked = offsets[number] else {
                    problems.append("xref entry \(number): no object \(number) in the file")
                    continue
                }
                if walked != offset { problems.append("xref entry \(number): not at `\(number) 0 obj`") }
            }
            for number in offsets.keys.sorted() where number >= size {
                problems.append("obj \(number): not in the xref table")
            }
            return size
        }

        mutating func trailer(at position: inout Int, size: Int, xref: Int) throws -> Value {
            guard matches("trailer\n", at: position), let end = lineEnd(from: position + 8) else {
                throw Stop(problem: "trailer: missing")
            }
            let trailer: Value
            do {
                trailer = try ValueReader(bytes: bytes, range: (position + 8)..<end).read()
            } catch let error as ValueReader.Problem {
                throw Stop(problem: "trailer: \(error.text)")
            }
            if trailer["Size"]?.integer != size { problems.append("trailer: /Size is not \(size)") }
            for key in ["Root", "Info"] where trailer[key]?.reference.flatMap({ offsets[$0] }) == nil {
                problems.append("trailer: /\(key) names no object")
            }
            position = end + 1
            guard matches("startxref\n", at: position), let offsetEnd = lineEnd(from: position + 10) else {
                throw Stop(problem: "startxref: missing")
            }
            let digits = bytes[(position + 10)..<offsetEnd]
            if digits.isEmpty || !digits.allSatisfy({ (0x30...0x39).contains($0) })
                || digits.reduce(0, { $0 * 10 + Int($1 - 0x30) }) != xref
            {
                problems.append("startxref: not the `xref` position")
            }
            if !matches("%%EOF\n", at: offsetEnd + 1) || offsetEnd + 7 != bytes.count {
                problems.append("end: not `%%EOF` + EOL")
            }
            return trailer
        }

        // MARK: Graph and tags

        mutating func graph(_ trailer: Value) {
            if let root = trailer["Root"]?.reference {
                let catalog = kept[root]
                if catalog?.keys != ["Type", "Pages"] || catalog?["Type"]?.name != "Catalog" {
                    problems.append("catalog: not only `/Type /Catalog /Pages`")
                }
                if let tree = catalog?["Pages"]?.reference {
                    pages(tree)
                } else {
                    problems.append("catalog: /Pages names no page tree")
                }
            }
            var tags: Set<String> = []
            for number in kept.keys.sorted() {
                guard let value = kept[number], value["Type"]?.name == "FontDescriptor",
                    let name = value["FontName"]?.name, let tag = Self.subsetTag(name)
                else { continue }
                if !tags.insert(tag).inserted { problems.append("obj \(number): the subset tag \(tag) twice") }
            }
        }

        mutating func pages(_ treeNumber: Int) {
            guard let tree = kept[treeNumber], tree["Type"]?.name == "Pages", case .array(let kids)? = tree["Kids"]
            else {
                problems.append("page tree: no /Type /Pages with /Kids")
                return
            }
            if tree["Count"]?.integer != kids.count { problems.append("page tree: /Count is not the number of /Kids") }
            for (index, kid) in kids.enumerated() {
                guard let number = kid.reference, let page = kept[number], page["Type"]?.name == "Page" else {
                    problems.append("page \(index): /Kids names no page")
                    continue
                }
                if page["Parent"]?.reference != treeNumber { problems.append("page \(index): /Parent is not the tree") }
            }
        }

        /// The six capitals before `+` of a subset font's name.
        static func subsetTag(_ name: String) -> String? {
            let scalars = Array(name.unicodeScalars)
            guard scalars.count > 7, scalars[6] == "+", scalars[0..<6].allSatisfy({ ("A"..."Z").contains($0) }) else {
                return nil
            }
            return String(String.UnicodeScalarView(scalars[0..<6]))
        }

        // MARK: Bytes

        func matches(_ text: String, at position: Int) -> Bool {
            let expected = Array(text.utf8)
            return position >= 0 && position + expected.count <= bytes.count
                && bytes[position..<position + expected.count].elementsEqual(expected)
        }

        /// The position of the next LF at or after `position`.
        func lineEnd(from position: Int) -> Int? {
            guard position >= 0, position < bytes.count else { return nil }
            return bytes[position...].firstIndex(of: 0x0A)
        }
    }

    /// The strict reader of one value on one line (B3): its own tokens and grammar, nothing shared with the joiner.
    struct ValueReader {
        struct Problem: Error {
            let text: String
        }

        let bytes: UnsafeRawBufferPointer
        let range: Range<Int>

        private enum Token: Equatable {
            case open(Character)
            case close(Character)
            case name(String)
            case integer(Int)
            case real
            case hexString
            case word(String)
        }

        private enum Frame {
            case dictionary([String: Value], key: String?)
            case array([Value])
        }

        static let maxDepth = 64

        /// Exactly one value filling `range`.
        func read() throws -> Value {
            var tokens = try tokenize()[...]
            var stack: [Frame] = []
            var result: Value?
            func deliver(_ value: Value) throws {
                guard let top = stack.popLast() else {
                    guard result == nil else { throw Problem(text: "a second value on the line") }
                    result = value
                    return
                }
                switch top {
                case .array(var elements):
                    elements.append(value)
                    stack.append(.array(elements))
                case .dictionary(var entries, let key):
                    guard let key else { throw Problem(text: "a dictionary key that is not a name") }
                    entries[key] = value
                    stack.append(.dictionary(entries, key: nil))
                }
            }
            while let token = tokens.popFirst() {
                if result != nil { throw Problem(text: "a second value on the line") }
                switch token {
                case .open(let kind):
                    guard stack.count < Self.maxDepth else { throw Problem(text: "values nested too deep") }
                    if case .dictionary(_, nil)? = stack.last, kind == "[" || kind == "<" {
                        // A container where a dictionary key belongs.
                        throw Problem(text: "a dictionary key that is not a name")
                    }
                    stack.append(kind == "<" ? .dictionary([:], key: nil) : .array([]))
                case .close(let kind):
                    guard let top = stack.popLast() else {
                        throw Problem(text: "a closing delimiter without its opening")
                    }
                    switch (top, kind) {
                    case (.dictionary(let entries, nil), ">"): try deliver(.dictionary(entries))
                    case (.array(let elements), "]"): try deliver(.array(elements))
                    case (.dictionary(_, .some), ">"): throw Problem(text: "a dictionary key without its value")
                    default: throw Problem(text: "unbalanced containers")
                    }
                case .name(let name):
                    if case .dictionary(let entries, nil)? = stack.last {
                        stack.removeLast()
                        stack.append(.dictionary(entries, key: name))
                    } else {
                        try deliver(.name(name))
                    }
                case .integer(let value):
                    try keyCheck(stack)
                    // `n 0 R`.
                    if tokens.count >= 2, tokens[tokens.startIndex] == .integer(0),
                        tokens[tokens.startIndex + 1] == .word("R")
                    {
                        guard value >= 1 else { throw Problem(text: "a reference to object \(value)") }
                        tokens.removeFirst(2)
                        try deliver(.reference(value))
                    } else {
                        try deliver(.integer(value))
                    }
                case .real:
                    try keyCheck(stack)
                    try deliver(.real)
                case .hexString:
                    try keyCheck(stack)
                    try deliver(.hexString)
                case .word(let word):
                    try keyCheck(stack)
                    switch word {
                    case "true", "false": try deliver(.boolean)
                    case "null": try deliver(.null)
                    default: throw Problem(text: "the token `\(word)`")
                    }
                }
            }
            guard stack.isEmpty else { throw Problem(text: "a container not closed on its line") }
            guard let result else { throw Problem(text: "no value") }
            return result
        }

        private func keyCheck(_ stack: [Frame]) throws {
            if case .dictionary(_, nil)? = stack.last { throw Problem(text: "a dictionary key that is not a name") }
        }

        /// The line's tokens, separated by single spaces.
        private func tokenize() throws -> [Token] {
            var tokens: [Token] = []
            var position = range.lowerBound
            var afterSeparator = true
            while position < range.upperBound {
                let byte = bytes[position]
                if byte == 0x20 {
                    // Single spaces between tokens only: none first, none twice.
                    if afterSeparator { throw Problem(text: "a space where the layout has none") }
                    afterSeparator = true
                    position += 1
                    continue
                }
                let start = position
                switch byte {
                case 0x3C:
                    if position + 1 < range.upperBound, bytes[position + 1] == 0x3C {
                        tokens.append(.open("<"))
                        position += 2
                    } else {
                        position += 1
                        var digits = 0
                        while position < range.upperBound, Self.isHex(bytes[position]) {
                            digits += 1
                            position += 1
                        }
                        guard position < range.upperBound, bytes[position] == 0x3E, digits % 2 == 0 else {
                            throw Problem(text: "a hex string it does not read")
                        }
                        position += 1
                        tokens.append(.hexString)
                    }
                case 0x3E:
                    guard position + 1 < range.upperBound, bytes[position + 1] == 0x3E else {
                        throw Problem(text: "a single >")
                    }
                    tokens.append(.close(">"))
                    position += 2
                case 0x5B:
                    tokens.append(.open("["))
                    position += 1
                case 0x5D:
                    tokens.append(.close("]"))
                    position += 1
                case 0x2F:
                    position += 1
                    var name = [UInt8]()
                    while position < range.upperBound, Self.isRegular(bytes[position]) {
                        if bytes[position] == 0x23 {
                            guard position + 2 < range.upperBound, Self.isHex(bytes[position + 1]),
                                Self.isHex(bytes[position + 2])
                            else { throw Problem(text: "a name with a broken #xx") }
                            name += Array(bytes[position..<position + 3])
                            position += 3
                        } else {
                            name.append(bytes[position])
                            position += 1
                        }
                    }
                    tokens.append(.name(String(decoding: name, as: UTF8.self)))
                default:
                    while position < range.upperBound, Self.isRegular(bytes[position]) { position += 1 }
                    guard position > start else { throw Problem(text: "a byte it does not read") }
                    let text = String(
                        decoding: UnsafeRawBufferPointer(rebasing: bytes[start..<position]), as: UTF8.self)
                    if let number = Self.number(text) {
                        tokens.append(number)
                    } else if text.allSatisfy({ $0.isASCII && $0.isLetter }) {
                        tokens.append(.word(text))
                    } else {
                        throw Problem(text: "the token `\(text)`")
                    }
                }
                afterSeparator = false
            }
            if afterSeparator, !tokens.isEmpty { throw Problem(text: "a space at the end of the line") }
            return tokens
        }

        /// An integer (`-`, digits) or a real (`-`, digits, `.`, digits).
        private static func number(_ text: String) -> Token? {
            var body = Substring(text)
            if body.first == "-" { body = body.dropFirst() }
            let parts = body.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count),
                parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
            else { return nil }
            if parts.count == 2 { return .real }
            guard let value = Int(text) else { return nil }
            return .integer(value)
        }

        /// A regular character of the layout: printable ASCII that is no delimiter.
        private static func isRegular(_ byte: UInt8) -> Bool {
            (0x21...0x7E).contains(byte) && !"()<>[]{}/%".utf8.contains(byte)
        }

        private static func isHex(_ byte: UInt8) -> Bool {
            (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
        }
    }
}
