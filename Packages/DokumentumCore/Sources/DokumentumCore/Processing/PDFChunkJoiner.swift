import Foundation

/// The join of the text layer's chunk files (#44, part 1; plan revisions 1 and 2, B2, N7, N13, N15, N16): Quartz
/// writes each chunk of 8 pages into a file of its own (`TextLayer`), and the joiner writes them into one PDF,
/// streaming, without the whole file in memory. PDFKit can join files only with the whole result in memory (1.5 GiB
/// at 500 pages in the plan's probe), so the join is the app's own.
///
/// **What it reads.** Only Quartz's plain layout: a header of at most `%PDF-1.4`, a classic cross-reference table
/// (no xref stream, no `/Prev`, no `/XRefStm`), `n 0 obj` at each in-use offset, a direct `/Length` on every stream,
/// one page tree node whose `/Kids` are the pages. Each object is **tokenised**, never read by lines: names (with
/// `#xx`), numbers, literal strings (escapes, octal, a backslash before EOL as line continuation, an unescaped CR or
/// CRLF read as LF; ISO 32000-1, 7.3.4.2), hex strings, arrays, dictionaries, `n g R`, comments. `/Length` is matched
/// as a whole name, so `/Length1` is never taken for it, and a stream's bytes are copied by its `/Length`, never by
/// searching for `endstream` (image bytes can hold it). Anything else (an xref stream, object streams, an indirect
/// `/Length`, a missing object, a token it cannot read, `{`) throws `JoinError.layout`: the caller keeps the stored
/// bytes.
///
/// **What it writes** (the layout `PDFLayoutCheck` walks; the same kind as `PDFWriter`'s):
/// - `%PDF-1.4` and a binary comment line;
/// - every object of every chunk file except its catalog, its page tree node and its Info, under new numbers from 4
///   on, **re-serialised from its tokens**: `n 0 obj` EOL, the value on one line, for a stream `stream` EOL, its
///   bytes, EOL `endstream` EOL, then `endobj` EOL. References are renumbered. **Every string is written as a hex
///   string of its exact bytes** (N16), so no value spans a line;
/// - **subset tags** (B2): Quartz starts its tags at `AAAAAB` in every file, so every `/BaseFont` and `/FontName` name
///   that starts with six capitals and `+` gets the tag mapped from (chunk, old tag) to a new tag unique in the file;
///   within one chunk Quartz gives one tag per subset, so a Type 0 font, its descendant and its descriptor stay
///   consistent. A name inside a compressed font program keeps Quartz's tag (ISO 32000-1, 9.6.4 binds the PDF's names);
/// - each page with `/Parent 1 0 R`, the keys its chunk's page tree node gives by inheritance (`/MediaBox`,
///   `/CropBox`, `/Resources`, `/Rotate`) when the page lacks them, and `/Rotate` from the source page when it is not 0
///   (none when it is 0);
/// - object 1 the page tree (`/Kids`, `/Count`), 2 the catalog (`/Type /Catalog /Pages`, nothing else), 3 the Info
///   dictionary the caller gives (the source's entries plus the marker), then the cross-reference table (one
///   subsection, `PDFWriter.xrefEntry`: 64-bit offsets, a throw above 10 digits), the trailer (`/Size /Root /Info`, a
///   new `/ID`), `startxref` and `%%EOF`.
///
/// **As it goes.** Before each chunk it checks `isCancelled` (N15); each chunk file is mapped, copied and removed
/// (each chunk's own small objects are held while it is copied, the stream bytes never); after each chunk it calls
/// `afterChunk`, which reports progress and checks the room (N13, D1) and may throw. Writes go unbuffered through
/// the throwing `FileHandle.write(contentsOf:)`, as `PDFWriter`'s do; any write error throws as it is.
struct PDFChunkJoiner {
    /// Why the join stopped.
    enum JoinError: Error, Equatable {
        /// A chunk file the joiner does not know (its layout, a missing object, a token it cannot read).
        case layout(String)
        /// `isCancelled` was true before a chunk.
        case cancelled
    }

    /// Reads a chunk file; maps it in the app.
    typealias ChunkReader = @Sendable (URL) throws -> Data

    static let mapChunk: ChunkReader = { try Data(contentsOf: $0, options: .alwaysMapped) }

    /// The keys a page takes from its page tree node when it lacks them (ISO 32000-1, 7.7.3.4).
    static let inheritedKeys = ["MediaBox", "CropBox", "Resources", "Rotate"]

    let chunks: [URL]
    /// Each page's rotation in the source, in page order: the joined file's pages.
    let rotations: [Int]
    /// The Info dictionary as one line of PDF syntax (`TextLayer.serializedDictionary`).
    let info: String
    let output: URL
    var open: PDFWriter.Opener = PDFWriter.createFile
    var read: ChunkReader = PDFChunkJoiner.mapChunk
    /// After chunk `k` (from 0) was joined and its file removed: progress and the room check. A throw ends the join.
    var afterChunk: (Int) throws -> Void = { _ in }
    var isCancelled: () -> Bool = { Task.isCancelled }

    /// Writes the joined file and returns its length.
    @discardableResult
    func join() throws -> Int {
        let writer = try Output(handle: open(output))
        defer { writer.closeIfOpen() }
        try writer.write(Data("%PDF-1.4\n%".utf8) + Data([0xE2, 0xE3, 0xCF, 0xD3, 0x0A]))
        var state = State()
        for (index, url) in chunks.enumerated() {
            if isCancelled() { throw JoinError.cancelled }
            let data = try read(url)
            try data.withUnsafeBytes { bytes in
                try copy(ChunkFile(bytes: bytes), chunk: index, into: writer, state: &state)
            }
            try? FileManager.default.removeItem(at: url)
            try afterChunk(index)
        }
        guard state.pages.count == rotations.count else {
            throw JoinError.layout("the chunks hold \(state.pages.count) pages, not \(rotations.count)")
        }
        let kids = state.pages.map { "\($0) 0 R" }.joined(separator: " ")
        try writer.object(1, "<< /Type /Pages /Kids [\(kids)] /Count \(state.pages.count) >>", offsets: &state.offsets)
        try writer.object(2, "<< /Type /Catalog /Pages 1 0 R >>", offsets: &state.offsets)
        try writer.object(3, info, offsets: &state.offsets)
        let xref = writer.position
        var table = "xref\n0 \(state.offsets.count)\n0000000000 65535 f \n"
        for offset in state.offsets.dropFirst() {
            guard let offset else { throw JoinError.layout("an object number without an object") }
            table += try PDFWriter.xrefEntry(offset: offset)
        }
        let id = Self.hex(Self.randomID())
        table += """
            trailer
            << /Size \(state.offsets.count) /Root 2 0 R /Info 3 0 R /ID [<\(id)> <\(id)>] >>
            startxref
            \(xref)
            %%EOF

            """
        try writer.write(Data(table.utf8))
        try writer.close()
        return writer.position
    }

    /// What the join keeps across chunks: the offset of each new object (index 0 unused; 1 to 3 are written last),
    /// the pages in order, and the next subset tag.
    struct State {
        var offsets: [Int?] = [nil, nil, nil, nil]
        var pages: [Int] = []
        var nextTag = 0
    }

    // MARK: - One chunk

    private func copy(_ file: ChunkFile, chunk: Int, into writer: Output, state: inout State) throws {
        let table = try file.table()
        guard let root = table.trailer["Root"]?.reference else { throw JoinError.layout("no /Root") }
        let infoNumber = table.trailer["Info"]?.reference
        var objects: [Int: ChunkObject] = [:]
        for (number, offset) in table.offsets {
            objects[number] = try file.object(number, at: offset)
        }
        guard let catalog = objects[root]?.value, catalog["Type"]?.name == "Catalog",
            let treeNumber = catalog["Pages"]?.reference, let tree = objects[treeNumber]?.value,
            tree["Type"]?.name == "Pages", case .array(let kids)? = tree["Kids"]
        else { throw JoinError.layout("no catalog with one page tree node") }
        let pageNumbers = try kids.map { kid -> Int in
            guard let number = kid.reference, let page = objects[number], page.stream == nil,
                page.value["Type"]?.name == "Page"
            else { throw JoinError.layout("a kid that is not a page") }
            return number
        }
        guard tree["Count"]?.integer == pageNumbers.count, Set(pageNumbers).count == pageNumbers.count else {
            throw JoinError.layout("/Count is not the number of pages")
        }
        let dropped: Set<Int> = Set([root, treeNumber] + (infoNumber.map { [$0] } ?? []))
        // New numbers for every object kept, before any is written: references may point forward.
        var numbers: [Int: Int] = [:]
        for number in objects.keys.sorted() where !dropped.contains(number) {
            numbers[number] = state.offsets.count
            state.offsets.append(nil)
        }
        var tags: [[UInt8]: [UInt8]] = [:]
        let firstPage = state.pages.count
        for number in objects.keys.sorted() where !dropped.contains(number) {
            guard let object = objects[number], let new = numbers[number] else { continue }
            var value = object.value
            if let pageIndex = pageNumbers.firstIndex(of: number) {
                let sourceIndex = firstPage + pageIndex
                guard sourceIndex < rotations.count else { throw JoinError.layout("more pages than the source") }
                value = try page(value, tree: tree, rotation: rotations[sourceIndex])
            }
            let written = try rewrite(
                value, numbers: numbers, tree: treeNumber, dropped: dropped, tags: &tags, nextTag: &state.nextTag,
                isPageRoot: pageNumbers.contains(number))
            var line = "\(new) 0 obj\n"
            line += written
            state.offsets[new] = writer.position
            if let stream = object.stream {
                try writer.write(Data((line + "\nstream\n").utf8))
                try writer.write(UnsafeRawBufferPointer(rebasing: file.bytes[stream]))
                try writer.write(Data("\nendstream\nendobj\n".utf8))
            } else {
                try writer.write(Data((line + "\nendobj\n").utf8))
            }
        }
        state.pages += pageNumbers.compactMap { numbers[$0] }
    }

    /// A page dictionary with the keys its tree node gives by inheritance and the source's rotation.
    private func page(_ value: Value, tree: Value, rotation: Int) throws -> Value {
        guard case .dictionary(var entries) = value else { throw JoinError.layout("a page that is no dictionary") }
        for key in Self.inheritedKeys where value[key] == nil {
            if let inherited = tree[key] { entries.append((Array(key.utf8), inherited)) }
        }
        entries.removeAll { $0.key == Array("Rotate".utf8) }
        let normalised = ((rotation % 360) + 360) % 360
        if normalised != 0 { entries.append((Array("Rotate".utf8), .number(Array(String(normalised).utf8)))) }
        return .dictionary(entries)
    }

    /// `value` as one line in the joiner's layout: references renumbered (a page's `/Parent` to the new tree), subset
    /// tags mapped, strings in hex.
    private func rewrite(
        _ value: Value, numbers: [Int: Int], tree: Int, dropped: Set<Int>, tags: inout [[UInt8]: [UInt8]],
        nextTag: inout Int, isPageRoot: Bool
    ) throws -> String {
        func serialise(_ value: Value, key: [UInt8]?, isPage: Bool) throws -> String {
            switch value {
            case .dictionary(let entries):
                var text = "<<"
                for (entryKey, entryValue) in entries {
                    text += " " + TextLayer.serializedName(entryKey) + " "
                    if isPage, entryKey == Array("Parent".utf8) {
                        guard entryValue.reference == tree else { throw JoinError.layout("a /Parent outside the tree") }
                        text += "1 0 R"
                    } else {
                        text += try serialise(entryValue, key: entryKey, isPage: false)
                    }
                }
                return text + " >>"
            case .array(let elements):
                return "[" + (try elements.map { try serialise($0, key: nil, isPage: false) }).joined(separator: " ")
                    + "]"
            case .name(let bytes):
                if let key, key == Array("BaseFont".utf8) || key == Array("FontName".utf8), Self.hasSubsetTag(bytes) {
                    let old = Array(bytes[0..<6])
                    let new: [UInt8]
                    if let mapped = tags[old] {
                        new = mapped
                    } else {
                        new = Self.tag(nextTag)
                        nextTag += 1
                        tags[old] = new
                    }
                    return TextLayer.serializedName(new + bytes[6...])
                }
                return TextLayer.serializedName(bytes)
            case .number(let text):
                return String(decoding: text, as: UTF8.self)
            case .string(let bytes):
                return "<" + bytes.map { String(format: "%02X", $0) }.joined() + ">"
            case .boolean(let flag):
                return flag ? "true" : "false"
            case .null:
                return "null"
            case .reference(let number):
                if number == tree { throw JoinError.layout("a reference to the page tree node") }
                guard !dropped.contains(number), let new = numbers[number] else {
                    throw JoinError.layout("a reference to no object it keeps")
                }
                return "\(new) 0 R"
            }
        }
        return try serialise(value, key: nil, isPage: isPageRoot)
    }

    /// Six capitals and `+`.
    static func hasSubsetTag(_ name: [UInt8]) -> Bool {
        name.count > 7 && name[0..<6].allSatisfy { (0x41...0x5A).contains($0) } && name[6] == 0x2B
    }

    /// The `index`-th tag: six capitals, `AAAAAA`, `AAAAAB`, …, unique for 26⁶ indices.
    static func tag(_ index: Int) -> [UInt8] {
        var value = index
        var letters = [UInt8](repeating: 0x41, count: 6)
        for position in (0..<6).reversed() {
            letters[position] = 0x41 + UInt8(value % 26)
            value /= 26
        }
        return letters
    }

    static func randomID() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    // MARK: - Writing

    /// The output file, unbuffered, with its position.
    final class Output {
        private let handle: FileHandle
        private(set) var position = 0
        private var closed = false

        init(handle: FileHandle) {
            self.handle = handle
        }

        func write(_ data: Data) throws {
            try handle.write(contentsOf: data)
            position += data.count
        }

        func write(_ bytes: UnsafeRawBufferPointer) throws {
            guard bytes.count > 0, let base = bytes.baseAddress else { return }
            // Without a copy: the bytes stay the mapped chunk file's.
            try handle.write(
                contentsOf: Data(
                    bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count, deallocator: .none))
            position += bytes.count
        }

        func object(_ number: Int, _ body: String, offsets: inout [Int?]) throws {
            offsets[number] = position
            try write(Data("\(number) 0 obj\n\(body)\nendobj\n".utf8))
        }

        func close() throws {
            closed = true
            try handle.close()
        }

        func closeIfOpen() {
            if !closed { try? handle.close() }
        }
    }

    // MARK: - Reading a chunk file

    /// A PDF value as the joiner reads it. Dictionaries keep their order; names and strings are their bytes (names
    /// with `#xx` decoded, strings with their escapes decoded); numbers their text, normalised.
    indirect enum Value {
        case dictionary([(key: [UInt8], value: Value)])
        case array([Value])
        case name([UInt8])
        case number([UInt8])
        case string([UInt8])
        case boolean(Bool)
        case null
        case reference(Int)

        subscript(key: String) -> Value? {
            guard case .dictionary(let entries) = self else { return nil }
            let bytes = Array(key.utf8)
            return entries.last { $0.key == bytes }?.value
        }

        var reference: Int? { if case .reference(let number) = self { number } else { nil } }
        var name: String? { if case .name(let bytes) = self { String(decoding: bytes, as: UTF8.self) } else { nil } }
        var integer: Int? {
            guard case .number(let text) = self, !text.contains(0x2E) else { return nil }
            return Int(String(decoding: text, as: UTF8.self))
        }
    }

    struct ChunkObject {
        var value: Value
        /// The stream's bytes in the chunk file.
        var stream: Range<Int>?
    }

    struct Table {
        var offsets: [Int: Int]
        var trailer: Value
    }

    /// One mapped chunk file, read in place.
    struct ChunkFile {
        let bytes: UnsafeRawBufferPointer

        /// The header (at most 1.4), then the table and trailer that `startxref` names.
        func table() throws -> Table {
            let header = Array("%PDF-1.".utf8)
            guard bytes.count > header.count + 1, bytes.starts(with: header),
                let minor = Self.digit(bytes[header.count]), minor <= 4
            else { throw JoinError.layout("a header other than %PDF-1.0 to 1.4") }
            let tailStart = max(0, bytes.count - 1024)
            guard let marker = lastRange(of: Array("startxref".utf8), from: tailStart) else {
                throw JoinError.layout("no startxref")
            }
            var reader = Reader(bytes: bytes, position: marker.upperBound)
            guard case .regular(let digits)? = try reader.nextToken(),
                let xref = Int(String(decoding: digits, as: UTF8.self)), xref >= 0, xref < bytes.count
            else { throw JoinError.layout("startxref names no offset") }
            reader = Reader(bytes: bytes, position: xref)
            guard try reader.nextToken() == .keyword(Array("xref".utf8)) else {
                throw JoinError.layout("no classic cross-reference table")
            }
            var offsets: [Int: Int] = [:]
            while true {
                let token = try reader.nextToken()
                if token == .keyword(Array("trailer".utf8)) { break }
                guard case .regular(let startText)? = token,
                    let start = Int(String(decoding: startText, as: UTF8.self)),
                    case .regular(let countText)? = try reader.nextToken(),
                    let count = Int(String(decoding: countText, as: UTF8.self)), start >= 0, count >= 0
                else { throw JoinError.layout("a cross-reference subsection it cannot read") }
                reader.skipWhitespace()
                // A count past `Int.max` throws, never traps (second review, finding 1).
                let (end, overflow) = start.addingReportingOverflow(count)
                guard !overflow else { throw JoinError.layout("a cross-reference subsection past the largest number") }
                for number in start..<end {
                    let position = reader.position
                    guard position + 18 <= bytes.count else { throw JoinError.layout("a short cross-reference table") }
                    let entry = String(
                        decoding: UnsafeRawBufferPointer(rebasing: bytes[position..<position + 18]), as: UTF8.self)
                    let parts = entry.split(separator: " ")
                    guard parts.count == 3, parts[0].count == 10, parts[1].count == 5,
                        let offset = Int(parts[0]), let generation = Int(parts[1])
                    else { throw JoinError.layout("a cross-reference entry it cannot read") }
                    reader.position = position + 18
                    reader.skipWhitespace()
                    switch parts[2] {
                    case "n" where offset == 0:
                        // Quartz marks a number it never wrote as in use at offset 0: no object.
                        continue
                    case "n":
                        guard generation == 0 else { throw JoinError.layout("an object of a later generation") }
                        offsets[number] = offset
                    case "f":
                        continue
                    default:
                        throw JoinError.layout("a cross-reference entry neither in use nor free")
                    }
                }
            }
            let trailer = try reader.value()
            guard case .dictionary = trailer else { throw JoinError.layout("a trailer that is no dictionary") }
            if trailer["Prev"] != nil || trailer["XRefStm"] != nil || trailer["Encrypt"] != nil {
                throw JoinError.layout("an incremental update, a hybrid table or encryption")
            }
            return Table(offsets: offsets, trailer: trailer)
        }

        /// The object `number` at `offset`: `number 0 obj`, one value, then `endobj`, or `stream` with the bytes its
        /// direct `/Length` gives, then `endstream` and `endobj`.
        func object(_ number: Int, at offset: Int) throws -> ChunkObject {
            guard offset >= 0, offset < bytes.count else { throw JoinError.layout("an offset past the end") }
            var reader = Reader(bytes: bytes, position: offset)
            guard case .regular(let numberText)? = try reader.nextToken(),
                Int(String(decoding: numberText, as: UTF8.self)) == number,
                case .regular(let generationText)? = try reader.nextToken(),
                Int(String(decoding: generationText, as: UTF8.self)) == 0,
                try reader.nextToken() == .keyword(Array("obj".utf8))
            else { throw JoinError.layout("no `\(number) 0 obj` at its offset") }
            let value = try reader.value()
            let after = try reader.nextToken()
            if after == .keyword(Array("endobj".utf8)) { return ChunkObject(value: value, stream: nil) }
            guard after == .keyword(Array("stream".utf8)) else { throw JoinError.layout("no endobj after a value") }
            guard case .dictionary = value, let lengthValue = value["Length"] else {
                throw JoinError.layout("a stream without /Length")
            }
            guard let length = lengthValue.integer, length >= 0 else {
                throw JoinError.layout("a stream whose /Length is not direct")
            }
            // `stream` is followed by CRLF or LF (ISO 32000-1, 7.3.8.1).
            var start = reader.position
            if start < bytes.count, bytes[start] == 0x0D { start += 1 }
            guard start < bytes.count, bytes[start] == 0x0A else { throw JoinError.layout("no EOL after stream") }
            start += 1
            // Compared before the addition, so a `/Length` near `Int.max` throws, never traps.
            guard length <= bytes.count - start else { throw JoinError.layout("a stream past the end") }
            let end = start + length
            reader.position = end
            guard try reader.nextToken() == .keyword(Array("endstream".utf8)),
                try reader.nextToken() == .keyword(Array("endobj".utf8))
            else { throw JoinError.layout("/Length does not end at endstream") }
            return ChunkObject(value: value, stream: start..<end)
        }

        func lastRange(of needle: [UInt8], from start: Int) -> Range<Int>? {
            guard bytes.count >= needle.count else { return nil }
            var index = bytes.count - needle.count
            while index >= start {
                if (0..<needle.count).allSatisfy({ bytes[index + $0] == needle[$0] }) {
                    return index..<(index + needle.count)
                }
                index -= 1
            }
            return nil
        }

        static func digit(_ byte: UInt8) -> Int? {
            (0x30...0x39).contains(byte) ? Int(byte - 0x30) : nil
        }
    }

    /// The tokeniser and value reader over a chunk file's bytes.
    struct Reader {
        let bytes: UnsafeRawBufferPointer
        var position: Int

        enum Token: Equatable {
            case dictionaryStart, dictionaryEnd, arrayStart, arrayEnd
            case name([UInt8])
            case string([UInt8])
            /// A run of regular characters: a number or a keyword.
            case regular([UInt8])
            case keyword([UInt8])
        }

        static let maxDepth = 64

        static func isWhitespace(_ byte: UInt8) -> Bool {
            byte == 0x00 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D || byte == 0x20
        }

        static func isDelimiter(_ byte: UInt8) -> Bool {
            switch byte {
            case 0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25: true
            default: false
            }
        }

        mutating func skipWhitespace() {
            while position < bytes.count {
                let byte = bytes[position]
                if Self.isWhitespace(byte) {
                    position += 1
                } else if byte == 0x25 {
                    // A comment, to the end of its line.
                    while position < bytes.count, bytes[position] != 0x0A, bytes[position] != 0x0D { position += 1 }
                } else {
                    return
                }
            }
        }

        /// The next token; `nil` at the end. Numbers and keywords come as `regular` and `keyword`.
        mutating func nextToken() throws -> Token? {
            skipWhitespace()
            guard position < bytes.count else { return nil }
            let byte = bytes[position]
            switch byte {
            case 0x3C:
                if position + 1 < bytes.count, bytes[position + 1] == 0x3C {
                    position += 2
                    return .dictionaryStart
                }
                return .string(try hexString())
            case 0x3E:
                guard position + 1 < bytes.count, bytes[position + 1] == 0x3E else {
                    throw JoinError.layout("a single >")
                }
                position += 2
                return .dictionaryEnd
            case 0x5B:
                position += 1
                return .arrayStart
            case 0x5D:
                position += 1
                return .arrayEnd
            case 0x28:
                return .string(try literalString())
            case 0x2F:
                return .name(try name())
            case 0x29, 0x7B, 0x7D:
                throw JoinError.layout("a token it does not read")
            default:
                let start = position
                while position < bytes.count, !Self.isWhitespace(bytes[position]), !Self.isDelimiter(bytes[position]) {
                    position += 1
                }
                let text = Array(bytes[start..<position])
                if text.first.map({ (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }) == true {
                    return .keyword(text)
                }
                return .regular(text)
            }
        }

        mutating func name() throws -> [UInt8] {
            position += 1
            var result: [UInt8] = []
            while position < bytes.count, !Self.isWhitespace(bytes[position]), !Self.isDelimiter(bytes[position]) {
                let byte = bytes[position]
                if byte == 0x23 {
                    guard position + 2 < bytes.count, let high = Self.hexValue(bytes[position + 1]),
                        let low = Self.hexValue(bytes[position + 2])
                    else { throw JoinError.layout("a name with a broken #xx") }
                    result.append(high << 4 | low)
                    position += 3
                } else {
                    result.append(byte)
                    position += 1
                }
            }
            return result
        }

        mutating func hexString() throws -> [UInt8] {
            position += 1
            var digits: [UInt8] = []
            while position < bytes.count, bytes[position] != 0x3E {
                let byte = bytes[position]
                position += 1
                if Self.isWhitespace(byte) { continue }
                guard let value = Self.hexValue(byte) else {
                    throw JoinError.layout("a hex string with a non-hex byte")
                }
                digits.append(value)
            }
            guard position < bytes.count else { throw JoinError.layout("an unterminated hex string") }
            position += 1
            if digits.count % 2 == 1 { digits.append(0) }
            return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
        }

        /// A literal string's bytes, decoded as ISO 32000-1, 7.3.4.2 says.
        mutating func literalString() throws -> [UInt8] {
            position += 1
            var depth = 1
            var result: [UInt8] = []
            while position < bytes.count {
                let byte = bytes[position]
                position += 1
                switch byte {
                case 0x5C:
                    guard position < bytes.count else { throw JoinError.layout("an unterminated string") }
                    let escaped = bytes[position]
                    position += 1
                    switch escaped {
                    case 0x6E: result.append(0x0A)
                    case 0x72: result.append(0x0D)
                    case 0x74: result.append(0x09)
                    case 0x62: result.append(0x08)
                    case 0x66: result.append(0x0C)
                    case 0x28, 0x29, 0x5C: result.append(escaped)
                    case 0x0D:
                        // A line continuation: the EOL is no part of the string.
                        if position < bytes.count, bytes[position] == 0x0A { position += 1 }
                    case 0x0A:
                        break
                    case 0x30...0x37:
                        var value = Int(escaped - 0x30)
                        for _ in 0..<2 {
                            guard position < bytes.count, (0x30...0x37).contains(bytes[position]) else { break }
                            value = value * 8 + Int(bytes[position] - 0x30)
                            position += 1
                        }
                        result.append(UInt8(truncatingIfNeeded: value))
                    default:
                        // An unknown escape: the backslash is ignored.
                        result.append(escaped)
                    }
                case 0x28:
                    depth += 1
                    result.append(byte)
                case 0x29:
                    depth -= 1
                    if depth == 0 { return result }
                    result.append(byte)
                case 0x0D:
                    // An unescaped CR or CRLF is read as LF.
                    if position < bytes.count, bytes[position] == 0x0A { position += 1 }
                    result.append(0x0A)
                default:
                    result.append(byte)
                }
            }
            throw JoinError.layout("an unterminated string")
        }

        /// One value; a reference `n g R` is read with its two following tokens.
        mutating func value(depth: Int = 0) throws -> Value {
            guard depth < Self.maxDepth else { throw JoinError.layout("values nested too deep") }
            guard let token = try nextToken() else { throw JoinError.layout("a value missing at the end") }
            switch token {
            case .dictionaryStart:
                var entries: [(key: [UInt8], value: Value)] = []
                while true {
                    let saved = position
                    let next = try nextToken()
                    if next == .dictionaryEnd { return .dictionary(entries) }
                    guard case .name(let key)? = next else {
                        position = saved
                        throw JoinError.layout("a dictionary key that is not a name")
                    }
                    entries.append((key, try value(depth: depth + 1)))
                }
            case .arrayStart:
                var elements: [Value] = []
                while true {
                    let saved = position
                    if try nextToken() == .arrayEnd { return .array(elements) }
                    position = saved
                    elements.append(try value(depth: depth + 1))
                }
            case .name(let bytes):
                return .name(bytes)
            case .string(let bytes):
                return .string(bytes)
            case .keyword(let word):
                switch String(decoding: word, as: UTF8.self) {
                case "true": return .boolean(true)
                case "false": return .boolean(false)
                case "null": return .null
                default: throw JoinError.layout("a keyword where a value belongs")
                }
            case .regular(let text):
                guard let number = Self.normalisedNumber(text) else {
                    throw JoinError.layout("a token it does not read")
                }
                // `n g R`: a reference, when two more tokens follow as such.
                if !number.contains(0x2E), !number.contains(0x2D),
                    let objectNumber = Int(String(decoding: number, as: UTF8.self))
                {
                    let saved = position
                    if case .regular(let generation)? = try? nextToken(),
                        Int(String(decoding: generation, as: UTF8.self)) != nil,
                        (try? nextToken()) == .keyword([0x52])
                    {
                        guard Int(String(decoding: generation, as: UTF8.self)) == 0, objectNumber > 0 else {
                            throw JoinError.layout("a reference to a later generation")
                        }
                        return .reference(objectNumber)
                    }
                    position = saved
                }
                return .number(number)
            case .dictionaryEnd, .arrayEnd:
                throw JoinError.layout("a closing delimiter where a value belongs")
            }
        }

        /// `text` as a number in the layout's form (`-`, digits, and `.` digits), or `nil` when it is none.
        static func normalisedNumber(_ text: [UInt8]) -> [UInt8]? {
            var body = text[...]
            var negative = false
            if body.first == 0x2B {
                body = body.dropFirst()
            } else if body.first == 0x2D {
                negative = true
                body = body.dropFirst()
            }
            guard !body.isEmpty, body.filter({ $0 == 0x2E }).count <= 1,
                body.allSatisfy({ (0x30...0x39).contains($0) || $0 == 0x2E }), body.contains(where: { $0 != 0x2E })
            else { return nil }
            var digits = Array(body)
            if digits.first == 0x2E { digits.insert(0x30, at: 0) }
            if digits.last == 0x2E { digits.append(0x30) }
            return (negative ? [0x2D] : []) + digits
        }

        static func hexValue(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: byte - 0x30
            case 0x41...0x46: byte - 0x41 + 10
            case 0x61...0x66: byte - 0x61 + 10
            default: nil
            }
        }
    }
}
