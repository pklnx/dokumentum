import CoreGraphics
import DokumentumCoreTestSupport
import DokumentumTestSupport
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers

@testable import DokumentumCore

/// The app's own PDF writer (pklnx/dokumentum-legacy#451): pages go to the file as they come, the file looks like the one Quartz wrote for the
/// same JPEGs, and its structure holds without PDFKit's repairs. Every image is generated in the test.
struct PDFWriterTests {
    /// A new file's URL in a temporary folder of the test.
    static func newFile() throws -> URL {
        try TestSupport.makeTemporaryDirectory().appending(path: "document.pdf")
    }

    static func fileSize(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.size] as? Int) ?? 0
    }

    /// Plan test 1: after each `addPage` returns, the file holds at least the JPEG bytes written so far, and the
    /// page's JPEG (tracked bytes) has been let go. Counter-proof: a writer that keeps the pages and writes them in
    /// `close()`.
    @Test func pagesAreWrittenAsTheyCome() throws {
        let url = try Self.newFile()
        let tracker = ByteTracker()
        let jpegs = (0..<3).map { TestImage.make(width: 400 + 40 * $0, height: 300, shade: 250 - $0) }
        let writer = try PDFWriter(url: url)
        var written = 0

        for (index, jpeg) in jpegs.enumerated() {
            try autoreleasepool {
                let page = try #require(EncodedPage(jpeg: tracker.tracked(jpeg, index: index)))
                try writer.addPage(page, mediaBox: CGRect(x: 0, y: 0, width: 595, height: 446))
            }
            written += jpeg.count
            #expect(Self.fileSize(url) >= written, "page \(index) is in the file")
            #expect(tracker.live == 0, "page \(index)'s JPEG was let go: \(tracker.log)")
        }
        try writer.close()

        #expect(tracker.mostLive == 1)
        #expect(PDFStructureCheck.problems(in: try Data(contentsOf: url), pages: 3) == [])
    }

    // MARK: Plan test 2: it looks like Quartz's

    /// The pages of test 2. Each gives the page images the builder is handed on its path; the large Display P3 one is
    /// handed straight to the builder (delta review note 1), so the encoder scales it into sRGB.
    enum Look: String, CaseIterable, CustomTestStringConvertible {
        case sRGBLandscape, portrait, displayP3, largeDisplayP3, largeDisplayP3Edited, grayscale, cmyk

        var testDescription: String { rawValue }

        func images() throws -> [CGImage] {
            switch self {
            case .sRGBLandscape:
                return [try #require(Self.decoded(TestImage.make(width: 1200, height: 900)))]
            case .portrait:
                return [try #require(Self.decoded(TestImage.make(width: 900, height: 1200, exifOrientation: 6)))]
            case .displayP3:
                return [try #require(PDFWriterTests.saturated(width: 800, height: 600, space: CGColorSpace.displayP3))]
            case .largeDisplayP3:
                return [
                    try #require(PDFWriterTests.saturated(width: 3200, height: 2400, space: CGColorSpace.displayP3))
                ]
            case .largeDisplayP3Edited:
                let photo = try #require(
                    PDFWriterTests.saturated(width: 3200, height: 2400, space: CGColorSpace.displayP3))
                let jpeg = try #require(ImageCoding.jpegData(from: photo, quality: 0.9))
                let source = try #require(ImageCoding.imageSource(for: jpeg))
                return [try #require(PDFBuilder.editedPage(source, EditedPage()))]
            case .grayscale:
                return [
                    try #require(
                        PDFWriterTests.saturated(width: 600, height: 800, space: CGColorSpace.genericGrayGamma2_2))
                ]
            case .cmyk:
                return [
                    try #require(PDFWriterTests.saturated(width: 800, height: 600, space: CGColorSpace.genericCMYK))
                ]
            }
        }

        private static func decoded(_ data: Data) -> CGImage? {
            ImageCoding.orientedImage(from: data, maxPixelSize: PDFBuilder.maxPixelSize)
        }
    }

    /// Plan test 2: built by `PDFBuilder` and drawn by Quartz from the same JPEGs (the builder's code before pklnx/dokumentum-legacy#451),
    /// PDFKit opens the built file with the same page count, the media boxes are the same, every page renders at
    /// 300 px with a channel difference of at most 1, the catalog has only `/Type /Pages` and the pages only keys of
    /// `TextLayer.pageKeys`. Counter-proofs: `/DeviceRGB` instead of the JPEG's profile (fails `displayP3`), the
    /// profile of the image handed in instead of the JPEG's (fails `largeDisplayP3`), a media box one point off
    /// (fails every case).
    @Test(arguments: Look.allCases)
    func theWrittenPDFLooksLikeQuartzs(_ look: Look) throws {
        let images = try look.images()
        let url = try Self.newFile()
        var jpegs: [Data] = []

        let built = try #require(
            try PDFBuilder.makePDF(
                pageCount: images.count, into: url, page: { images[$0] },
                encode: { image in
                    let page = PDFBuilder.encode(image)
                    if let page { jpegs.append(page.jpeg) }
                    return page
                }))

        let data = try Data(contentsOf: url)
        let reference = try #require(Self.quartzPDF(jpegs: jpegs))
        #expect(built.pageCount == images.count)
        #expect(PDFDocument(url: url)?.pageCount == images.count, "PDFKit opens the file")
        let ours = try #require(Self.document(data))
        let theirs = try #require(Self.document(reference))
        #expect(ours.numberOfPages == theirs.numberOfPages)
        #expect(Self.mediaBoxes(ours) == Self.mediaBoxes(theirs))
        for page in 1...max(ours.numberOfPages, 1) {
            let difference = Self.maxDifference(Self.render(ours, page: page), Self.render(theirs, page: page))
            #expect(
                difference.map { $0 <= 1 } == true, "page \(page): channel difference \(String(describing: difference))"
            )
        }
        let catalog = try #require(ours.catalog)
        #expect(TextLayer.keys(of: catalog) == ["Type", "Pages"])
        for page in 1...ours.numberOfPages {
            let dictionary = try #require(ours.page(at: page)?.dictionary)
            #expect(TextLayer.keys(of: dictionary).isSubset(of: TextLayer.pageKeys), "page \(page)")
        }
        if look == .largeDisplayP3 || look == .largeDisplayP3Edited {
            let source = try #require(jpegs.first.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) })
            let embedded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(max(embedded.width, embedded.height) == PDFBuilder.maxPixelSize, "scaled to 2400 px")
            // Straight into the builder, the encoder scales it into sRGB. The edited path decodes the full page at
            // 2400 px already, so its page keeps Display P3; it is here to show that page comes out right.
            #expect(
                embedded.colorSpace?.name == (look == .largeDisplayP3 ? CGColorSpace.sRGB : CGColorSpace.displayP3))
        }
        #expect(PDFStructureCheck.problems(in: data, pages: images.count) == [])
    }

    /// The reference: each JPEG drawn into a Quartz PDF context, as `PDFBuilder` did before pklnx/dokumentum-legacy#451 (a page `pageWidth`
    /// wide with the image's aspect, `interpolationQuality = .high`).
    static func quartzPDF(jpegs: [Data]) -> Data? {
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else { return nil }
        var mediaBox = CGRect(x: 0, y: 0, width: PDFBuilder.pageWidth, height: PDFBuilder.pageWidth * 1.414)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }
        for jpeg in jpegs {
            guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            let aspect = CGFloat(image.height) / CGFloat(max(image.width, 1))
            var pageBox = CGRect(
                x: 0, y: 0, width: PDFBuilder.pageWidth, height: (PDFBuilder.pageWidth * aspect).rounded())
            let boxData = Data(bytes: &pageBox, count: MemoryLayout<CGRect>.size) as CFData
            context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            context.interpolationQuality = .high
            context.draw(image, in: pageBox)
            context.endPDFPage()
        }
        context.closePDF()
        return output as Data
    }

    /// An image in `space` (8 bits per component, no alpha): four bands of saturated colours, outside sRGB where the
    /// space has them, and a gradient, so a wrong colour space or a misplaced image shows in the render.
    static func saturated(width: Int, height: Int, space name: CFString) -> CGImage? {
        guard let space = CGColorSpace(name: name) else { return nil }
        let info = space.model == .cmyk ? CGImageAlphaInfo.none : CGImageAlphaInfo.noneSkipLast
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: info.rawValue)
        else { return nil }
        let colors: [[CGFloat]] =
            switch space.model {
            case .cmyk: [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]]
            case .monochrome: [[0.1], [0.4], [0.7], [0.95]]
            default: [[1, 0, 0], [0, 1, 0], [0, 0, 1], [1, 1, 0]]
            }
        let band = CGFloat(height) / 5
        for (index, components) in colors.enumerated() {
            guard let color = CGColor(colorSpace: space, components: components + [1]) else { return nil }
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: CGFloat(index) * band, width: CGFloat(width), height: band))
        }
        for column in 0..<16 {
            let level = CGFloat(column) / 15
            let components: [CGFloat] =
                switch space.model {
                case .cmyk: [level, 0, 1 - level, 0]
                case .monochrome: [level]
                default: [level, 1 - level, level / 2]
                }
            guard let color = CGColor(colorSpace: space, components: components + [1]) else { return nil }
            context.setFillColor(color)
            let width = CGFloat(width) / 16
            context.fill(CGRect(x: CGFloat(column) * width, y: 4 * band, width: width, height: band))
        }
        return context.makeImage()
    }

    static func document(_ data: Data) -> CGPDFDocument? {
        CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init)
    }

    static func mediaBoxes(_ document: CGPDFDocument) -> [CGRect] {
        (0..<document.numberOfPages).compactMap { document.page(at: $0 + 1)?.getBoxRect(.mediaBox) }
    }

    /// Page `page` (from 1) rendered on white at 300 px on its long side, in 8-bit sRGB: the bytes, row by row.
    static func render(_ document: CGPDFDocument, page index: Int) -> [UInt8]? {
        guard let page = document.page(at: index) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        let scale = CGFloat(TextLayer.guardLongSide) / max(box.width, box.height)
        let width = max(Int((box.width * scale).rounded()), 1)
        let height = max(Int((box.height * scale).rounded()), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        guard let pixels = context.data else { return nil }
        return Array(UnsafeBufferPointer(start: pixels.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }

    /// The largest difference of one channel between two renders of the same size; `nil` when either is missing or
    /// their sizes differ.
    static func maxDifference(_ a: [UInt8]?, _ b: [UInt8]?) -> Int? {
        guard let a, let b, a.count == b.count else { return nil }
        return zip(a, b).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
    }

    // MARK: Plan test 8: the structure

    /// Plan test 8 (B1 of the plan review): three pages, with an sRGB profile, a gray profile and no profile
    /// (`/DeviceRGB`), and the sRGB profile again, checked by `PDFStructureCheck` and never through PDFKit, which
    /// repairs broken offsets and lengths. Counter-proofs, each in the writer: one xref offset +1 and −1, the image
    /// stream's `/Length` +1, the content stream's `/Length` −1, `startxref` +1, no `/Info`, a profile written twice.
    @Test func theFileIsStructurallyValid() throws {
        let url = try Self.newFile()
        let srgb = try #require(Self.saturated(width: 400, height: 300, space: CGColorSpace.sRGB))
        let gray = try #require(Self.saturated(width: 300, height: 400, space: CGColorSpace.genericGrayGamma2_2))
        let first = try #require(PDFBuilder.encode(srgb))
        let second = try #require(PDFBuilder.encode(gray))
        try #require(first.colorSpace.copyICCData() != nil && second.colorSpace.copyICCData() != nil)
        let device = CGColorSpaceCreateDeviceRGB()
        try #require(device.copyICCData() == nil, "a colour space without a profile")
        let third = EncodedPage(
            jpeg: first.jpeg, pixelWidth: first.pixelWidth, pixelHeight: first.pixelHeight, colorSpace: device)
        let writer = try PDFWriter(url: url, date: Date(timeIntervalSinceReferenceDate: 820_000_000))

        for page in [first, second, third, first] {
            try writer.addPage(page, mediaBox: CGRect(x: 0, y: 0, width: 595, height: 446))
        }
        let length = try writer.close()

        let data = try Data(contentsOf: url)
        #expect(length == data.count)
        #expect(PDFStructureCheck.problems(in: data, pages: 4) == [])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.components(separatedBy: "/ICCBased").count - 1 == 3, "three pages name a profile")
        #expect(text.components(separatedBy: "/Alternate").count - 1 == 2, "two profiles, each written once")
        #expect(text.contains("/ColorSpace /DeviceRGB"))
        #expect(text.contains("/CreationDate (D:20261226174640Z00'00') /ModDate (D:20261226174640Z00'00')"))
    }

    /// The checker itself rejects what PDFKit repairs (review P4 on pklnx/dokumentum-legacy#451): a file with a broken offset, a broken
    /// length, no table, and Quartz's own layout (multi-line dictionaries, so a Quartz builder fails it).
    @Test func theCheckerRejectsBrokenFiles() throws {
        let url = try Self.newFile()
        let writer = try PDFWriter(url: url)
        let image = try #require(Self.saturated(width: 40, height: 30, space: CGColorSpace.sRGB))
        let page = try #require(PDFBuilder.encode(image))
        try writer.addPage(page, mediaBox: CGRect(x: 0, y: 0, width: 595, height: 446))
        try writer.close()
        let good = try Data(contentsOf: url)
        try #require(PDFStructureCheck.problems(in: good, pages: 1) == [])

        func changed(_ old: String, _ new: String) throws -> Data {
            let range = try #require(good.range(of: Data(old.utf8)))
            var data = good
            data.replaceSubrange(range, with: Data(new.utf8))
            return data
        }
        let length = "/Length \(page.jpeg.count) "
        #expect(
            !PDFStructureCheck.problems(in: try changed(length, "/Length \(page.jpeg.count + 1) "), pages: 1).isEmpty)
        let xref = try #require(good.range(of: Data("xref\n".utf8)))
        #expect(!PDFStructureCheck.problems(in: good[..<xref.lowerBound], pages: 1).isEmpty, "no table")
        // The first object, the sRGB profile, follows the 15-byte header.
        #expect(
            !PDFStructureCheck.problems(in: try changed("0000000015 00000 n", "0000000016 00000 n"), pages: 1).isEmpty)
        let quartz = try #require(Self.quartzPDF(jpegs: [page.jpeg]))
        #expect(!PDFStructureCheck.problems(in: quartz, pages: 1).isEmpty, "Quartz's layout")
        #expect(!PDFStructureCheck.problems(in: good.dropLast(), pages: 1).isEmpty, "no EOL after %%EOF")
        #expect(!PDFStructureCheck.problems(in: good, pages: 2).isEmpty, "another page count")
    }

    /// Finding 1 of the review on pklnx/dokumentum-legacy#461: a cross-reference entry holds the whole 64-bit offset, 10 digits zero-padded
    /// and 20 bytes, at and past 2 GiB and 4 GiB too; past 10 digits it throws. Counter-proof: `%010d` (32 bits).
    @Test func anXrefEntryHoldsOffsetsOf2GiBAndMore() throws {
        #expect(try PDFWriter.xrefEntry(offset: 15) == "0000000015 00000 n \n")
        #expect(try PDFWriter.xrefEntry(offset: 2_147_483_647) == "2147483647 00000 n \n")
        #expect(try PDFWriter.xrefEntry(offset: 2_147_483_648) == "2147483648 00000 n \n")
        #expect(try PDFWriter.xrefEntry(offset: 3_000_000_000) == "3000000000 00000 n \n")
        #expect(try PDFWriter.xrefEntry(offset: 5_000_000_000) == "5000000000 00000 n \n")
        #expect(try PDFWriter.xrefEntry(offset: 9_999_999_999) == "9999999999 00000 n \n")
        #expect(try PDFWriter.xrefEntry(offset: 3_000_000_000).utf8.count == 20)
        #expect(throws: PDFWriter.WriteError.self) { try PDFWriter.xrefEntry(offset: 10_000_000_000) }
        #expect(throws: PDFWriter.WriteError.self) { try PDFWriter.xrefEntry(offset: -1) }
    }

    /// Finding 1 of the review on pklnx/dokumentum-legacy#461, through the real `close()`: 140 pages of 16 MiB each (zero bytes as the
    /// "JPEG": the writer does not read them) into a pipe (no disk), about 2.2 GiB. A reader thread keeps the count
    /// and the last MiB; the test waits for its end of file. The table's entries are 20 bytes of 10 digits each,
    /// increasing in writing order, the last page's objects and objects 1–3 lie past 2 GiB, and each entry and
    /// `startxref` within the kept tail point at their object or table. Counter-proof: `%010d` in `xrefEntry`.
    @Test func theTablePast2GiBPointsAtItsObjects() throws {
        let pipe = Pipe()
        let reader = PipeTail(pipe.fileHandleForReading, keeping: 1 << 20)
        let blob = Data(count: 16 << 20)
        let page = EncodedPage(jpeg: blob, pixelWidth: 1, pixelHeight: 1, colorSpace: CGColorSpaceCreateDeviceRGB())
        let writer = try PDFWriter(url: URL(filePath: "/unused.pdf"), open: { _ in pipe.fileHandleForWriting })
        let pageCount = 140
        for _ in 0..<pageCount { try writer.addPage(page, mediaBox: CGRect(x: 0, y: 0, width: 595, height: 595)) }
        let length = try writer.close()
        let (total, tail) = reader.waitForEnd()

        #expect(total == length)
        try #require(length > Int(Int32.max) + (16 << 20))
        let tailStart = total - tail.count
        let text = String(decoding: tail, as: UTF8.self)
        let afterStartxref = try #require(text.range(of: "startxref\n", options: .backwards)).upperBound
        let xref = try #require(Int(text[afterStartxref...].prefix { $0.isNumber }))
        try #require(xref >= tailStart)
        let table = tail[(xref - tailStart)...]
        let header = "xref\n0 \(3 * pageCount + 4)\n0000000000 65535 f \n"
        #expect(table.starts(with: Data(header.utf8)))
        let entries = table.dropFirst(header.utf8.count).prefix(20 * (3 * pageCount + 3))
        var offsets: [Int] = [0]
        for start in stride(from: entries.startIndex, to: entries.endIndex, by: 20) {
            let entry = String(decoding: entries[start..<min(start + 20, entries.endIndex)], as: UTF8.self)
            let digits = entry.prefix(10)
            #expect(digits.allSatisfy(\.isASCII) && digits.allSatisfy(\.isNumber), "\(entry)")
            #expect(entry.dropFirst(10) == " 00000 n \n", "\(entry)")
            offsets.append(Int(digits) ?? -1)
        }
        try #require(offsets.count == 3 * pageCount + 4)
        let pageObjects = offsets[4...]
        #expect(zip(pageObjects, pageObjects.dropFirst()).allSatisfy { $0 < $1 }, "pages in writing order")
        #expect(offsets[1] > offsets.last! && offsets[1] < offsets[2] && offsets[2] < offsets[3])
        #expect(offsets[(offsets.count - 3)...].allSatisfy { $0 > Int(Int32.max) }, "the last page's objects")
        #expect(offsets[1...3].allSatisfy { $0 > Int(Int32.max) }, "page tree, catalog and Info")
        for (number, offset) in offsets.enumerated().dropFirst() where offset >= tailStart {
            #expect(tail[(offset - tailStart)...].starts(with: Data("\(number) 0 obj\n".utf8)), "object \(number)")
        }
    }
}

/// Reads a pipe to its end on a thread of its own, keeping the byte count and the last bytes.
final class PipeTail: @unchecked Sendable {
    private let handle: FileHandle
    private let limit: Int
    private let ended = DispatchSemaphore(value: 0)
    private var total = 0
    private var kept = Data()

    init(_ handle: FileHandle, keeping limit: Int) {
        self.handle = handle
        self.limit = limit
        Thread.detachNewThread { [self] in read() }
    }

    private func read() {
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            total += chunk.count
            kept.append(chunk)
            if kept.count > 2 * limit { kept = Data(kept.suffix(limit)) }
        }
        ended.signal()
    }

    /// Waits for the end of file; the bytes read and the last `limit` or more of them, indexed from 0.
    func waitForEnd() -> (total: Int, tail: Data) {
        ended.wait()
        return (total, Data([UInt8](kept)))
    }
}
