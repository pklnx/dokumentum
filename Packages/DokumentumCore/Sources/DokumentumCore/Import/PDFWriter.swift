import CoreGraphics
import Foundation
import ImageIO

/// One page's image as the PDF embeds it (pklnx/dokumentum-legacy#451): the JPEG bytes and what they hold. Width, height and colour space
/// are read back from the JPEG bytes themselves (`CGImageSourceCreateImageAtIndex`, which does not decode), never
/// taken from the image that was encoded, so the image dictionary describes exactly what is embedded.
struct EncodedPage {
    let jpeg: Data
    let pixelWidth: Int
    let pixelHeight: Int
    let colorSpace: CGColorSpace

    init(jpeg: Data, pixelWidth: Int, pixelHeight: Int, colorSpace: CGColorSpace) {
        self.jpeg = jpeg
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.colorSpace = colorSpace
    }

    /// `nil` when `jpeg` is not a JPEG ImageIO can read, or not 8-bit gray or RGB (the writer embeds nothing else).
    init?(jpeg: Data) {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
            CGImageSourceGetType(source) as String? == "public.jpeg",
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let colorSpace = image.colorSpace,
            image.bitsPerComponent == 8,
            [1, 3].contains(colorSpace.numberOfComponents),
            image.width > 0, image.height > 0
        else { return nil }
        self.jpeg = jpeg
        pixelWidth = image.width
        pixelHeight = image.height
        self.colorSpace = colorSpace
    }
}

/// The app's own PDF writer (pklnx/dokumentum-legacy#451): writes each page straight to a file as it comes, so building a PDF of many photos
/// does not hold the pages in memory. Quartz's PDF context keeps every drawn image until it closes the PDF, whether it
/// writes into memory or into a file (`capture.md`, "Picked photos wait on disk").
///
/// **What it writes.** PDF 1.4, a page per `addPage`: the JPEG as an image XObject (`/DCTDecode`, the bytes as they
/// are, the keys Quartz writes for an image it draws with `interpolationQuality = .high`: `/Interpolate true`,
/// `/Intent /Perceptual`), a one-line content stream that draws it over the media box, and the page. The colour space
/// is the JPEG's ICC profile (`/ICCBased`, each distinct profile written once), or `/DeviceGray` or `/DeviceRGB` by
/// the number of components when the JPEG has none. `close()` writes the page tree, a catalog with only `/Type` and
/// `/Pages`, an Info dictionary with `/CreationDate` and `/ModDate` in Quartz's form, the cross-reference table and the
/// trailer. So the catalog and page keys stay within `TextLayer`'s allow-lists.
///
/// **Layout** (`PDFStructureCheck` in the tests reads exactly this): every dictionary on one line; every `/Length` a
/// direct integer; a stream's bytes follow `stream` and an EOL and are followed by an EOL, `endstream`, an EOL,
/// `endobj` and an EOL; one cross-reference subsection `0 N` with 20-byte entries (`xrefEntry`: an offset of more
/// than 10 digits throws in `close()`). Objects 1, 2 and 3 are the page tree, the catalog and the Info dictionary,
/// written last.
///
/// **Writes.** Unbuffered, through the throwing `FileHandle.write(contentsOf:)` (never `write(_:)`, which raises an
/// Objective-C exception on a full disk): an object is in the file when `addPage` returns. Only the objects' offsets,
/// the pages' object numbers and the profiles written so far stay in memory. Any write error throws; the file is
/// then incomplete, and its caller removes it. A final class used from one thread.
final class PDFWriter {
    /// Opens the file to write to; tests pass their own.
    typealias Opener = @Sendable (URL) throws -> FileHandle

    /// Creates the file (it must not exist yet) and opens it for writing.
    static let createFile: Opener = { url in
        try Data().write(to: url, options: .withoutOverwriting)
        return try FileHandle(forWritingTo: url)
    }

    private static let pageTree = 1
    private static let catalog = 2
    private static let info = 3

    private let handle: FileHandle
    private let date: Date
    private var position = 0
    /// The offset of each object, by its number (index 0 is unused).
    private var offsets: [Int?] = [nil, nil, nil, nil]
    private var pages: [Int] = []
    /// The profile object of each ICC profile written so far.
    private var profiles: [Data: Int] = [:]
    private var closed = false

    /// Creates the file at `url` and writes the header. `date` becomes the Info dictionary's dates.
    init(url: URL, date: Date = Date(), open: Opener = PDFWriter.createFile) throws {
        handle = try open(url)
        self.date = date
        // A binary comment line, so a transfer treats the file as binary (PDF 1.7, 7.5.2).
        try write(Data("%PDF-1.4\n%".utf8) + Data([0xE2, 0xE3, 0xCF, 0xD3, 0x0A]))
    }

    deinit {
        if !closed { try? handle.close() }
    }

    /// The bytes written so far.
    var byteCount: Int { position }

    /// Writes one page: `page`'s JPEG drawn over `mediaBox` (its origin is the page's origin).
    func addPage(_ page: EncodedPage, mediaBox: CGRect) throws {
        let colorSpace = try colorSpaceEntry(for: page.colorSpace)
        let image = newObject()
        try writeStream(
            image,
            dictionary: """
                /Type /XObject /Subtype /Image /Width \(page.pixelWidth) /Height \(page.pixelHeight) \
                /Interpolate true /ColorSpace \(colorSpace) /Intent /Perceptual /BitsPerComponent 8 \
                /Filter /DCTDecode
                """,
            bytes: page.jpeg)
        let width = Self.number(mediaBox.width)
        let height = Self.number(mediaBox.height)
        let contents = newObject()
        try writeStream(contents, dictionary: "", bytes: Data("q \(width) 0 0 \(height) 0 0 cm /Im0 Do Q".utf8))
        let pageObject = newObject()
        let box = [mediaBox.minX, mediaBox.minY, mediaBox.maxX, mediaBox.maxY].map(Self.number).joined(separator: " ")
        try writeObject(
            pageObject,
            """
            << /Type /Page /Parent \(Self.pageTree) 0 R /MediaBox [\(box)] \
            /Resources << /XObject << /Im0 \(image) 0 R >> >> /Contents \(contents) 0 R >>
            """)
        pages.append(pageObject)
    }

    /// Writes the page tree, the catalog, the Info dictionary, the cross-reference table and the trailer, and closes
    /// the file. Returns the file's length.
    @discardableResult
    func close() throws -> Int {
        let kids = pages.map { "\($0) 0 R" }.joined(separator: " ")
        try writeObject(Self.pageTree, "<< /Type /Pages /Kids [\(kids)] /Count \(pages.count) >>")
        try writeObject(Self.catalog, "<< /Type /Catalog /Pages \(Self.pageTree) 0 R >>")
        let date = Self.pdfDate(date)
        try writeObject(Self.info, "<< /CreationDate (\(date)) /ModDate (\(date)) >>")
        let xref = position
        var table = "xref\n0 \(offsets.count)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() {
            // Every object number handed out is written; one that is not would be a bug, and the table says so.
            table += try offset.map { try Self.xrefEntry(offset: $0) } ?? "0000000000 65535 f \n"
        }
        table += """
            trailer
            << /Size \(offsets.count) /Root \(Self.catalog) 0 R /Info \(Self.info) 0 R >>
            startxref
            \(xref)
            %%EOF

            """
        try write(Data(table.utf8))
        closed = true
        try handle.close()
        return position
    }

    /// What the writer itself refuses to write.
    enum WriteError: Error {
        /// An object's offset has more than the 10 digits a cross-reference entry holds.
        case offsetTooLarge(Int)
    }

    /// The largest offset a cross-reference entry's 10 digits hold.
    static let maxOffset = 9_999_999_999

    /// An in-use cross-reference entry, 20 bytes with its EOL: the offset as 10 digits, zero-padded, from the whole
    /// 64-bit integer (`%010d` would take only its low 32 bits, and write offsets of 2 GiB and more wrong). An offset
    /// above `maxOffset` throws `WriteError.offsetTooLarge`.
    static func xrefEntry(offset: Int) throws -> String {
        guard (0...maxOffset).contains(offset) else { throw WriteError.offsetTooLarge(offset) }
        let digits = String(offset)
        return String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n"
    }

    /// `/ICCBased` with the profile's object, written the first time it is seen; `/DeviceGray` or `/DeviceRGB` for a
    /// colour space without ICC data.
    private func colorSpaceEntry(for space: CGColorSpace) throws -> String {
        let components = space.numberOfComponents
        guard let icc = space.copyICCData() as Data? else { return components == 1 ? "/DeviceGray" : "/DeviceRGB" }
        if let existing = profiles[icc] { return "[/ICCBased \(existing) 0 R]" }
        let object = newObject()
        let alternate = components == 1 ? "/DeviceGray" : "/DeviceRGB"
        try writeStream(object, dictionary: "/N \(components) /Alternate \(alternate)", bytes: icc)
        profiles[icc] = object
        return "[/ICCBased \(object) 0 R]"
    }

    private func newObject() -> Int {
        offsets.append(nil)
        return offsets.count - 1
    }

    private func writeObject(_ number: Int, _ body: String) throws {
        offsets[number] = position
        try write(Data("\(number) 0 obj\n\(body)\nendobj\n".utf8))
    }

    private func writeStream(_ number: Int, dictionary: String, bytes: Data) throws {
        offsets[number] = position
        let entries = dictionary.isEmpty ? "" : "\(dictionary) "
        try write(Data("\(number) 0 obj\n<< \(entries)/Length \(bytes.count) >>\nstream\n".utf8))
        try write(bytes)
        try write(Data("\nendstream\nendobj\n".utf8))
    }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        position += data.count
    }

    /// A number as PDF writes it: an integer without a decimal point, else up to four decimals.
    static func number(_ value: CGFloat) -> String {
        if value == value.rounded(), abs(value) < 1e9 { return String(Int(value)) }
        var text = String(format: "%.4f", Double(value))
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// `D:YYYYMMDDHHmmSSZ00'00'`, in UTC, as Quartz writes it.
    static func pdfDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return "D:\(formatter.string(from: date))Z00'00'"
    }
}
