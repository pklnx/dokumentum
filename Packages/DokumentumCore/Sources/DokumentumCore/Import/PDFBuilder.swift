import CoreGraphics
import Foundation
import ImageIO

/// Builds a compact PDF from images (image files, photos), one page per image and one per frame of a
/// multi-page TIFF (plan of pklnx/dokumentum-legacy#4, part 3; pklnx/dokumentum-legacy#90). The images are scaled down and embedded as JPEG, so the files
/// stay small and sync quickly through iCloud.
/// Ported from the predecessor's `PDFBuilder`; the photo cleanup path,
/// `makePDF(fromEditedImages:into:)`, is step 4's (pklnx/dokumentum-legacy#5).
///
/// **Into a file, page by page** (pklnx/dokumentum-legacy#451): the PDF is written into the file at `url` by the app's own writer
/// (`PDFWriter`), each page as it is built, so the pages of a large pick are never in memory together. Quartz's PDF
/// context kept every drawn image until it closed the PDF (`capture.md`, "Picked photos wait on disk").
public enum PDFBuilder {
    /// Page width in PDF points (A4 width). The height follows from the image's aspect ratio.
    public static let pageWidth: CGFloat = 595
    /// The longest side of an embedded image, in pixels.
    public static let maxPixelSize = 2400
    /// The JPEG quality of an embedded image.
    public static let jpegQuality: CGFloat = 0.72

    /// A built PDF, in its file.
    public struct Result: Sendable {
        /// The file the PDF was written into.
        public let url: URL
        /// The file's length.
        public let byteCount: Int
        /// The pages drawn: one per image, and one per frame of a multi-page TIFF, that could be decoded.
        public let pageCount: Int
        /// The images or TIFF frames that could not be decoded, or whose page could not be encoded, and were left
        /// out.
        public let leftOut: Int
    }

    /// One page per item of `items`, in their order, and for a multi-page TIFF one page per frame, in frame
    /// order at the item's place (pklnx/dokumentum-legacy#90); other formats with several images (GIF, APNG, HEIC) give their first
    /// image. Each page is decoded with its EXIF orientation only when it is drawn, so one full-size image is
    /// in memory at a time. An item or frame ImageIO cannot decode is left out and counted. `nil` when nothing
    /// could be decoded (or there is no item). The PDF is written into a new file at `url`; a write error throws.
    public static func makePDF(fromImageData items: [Data], into url: URL) throws -> Result? {
        try makePDF(fromImageData: items, into: url, open: PDFWriter.createFile)
    }

    /// `makePDF(fromImageData:into:)` with the file opened by `open` and the pages encoded by `encode` (test seams).
    static func makePDF(
        fromImageData items: [Data], into url: URL, open: PDFWriter.Opener,
        encode: (CGImage) -> EncodedPage? = PDFBuilder.encode(_:)
    ) throws -> Result? {
        // A page per (item, frame), in order. An item ImageIO cannot read keeps one page, left out when drawn.
        let pages = items.indices.flatMap { item in
            let frames = ImageCoding.imageSource(for: items[item]).map(ImageCoding.pageCount(of:)) ?? 1
            return (0..<frames).map { (item: item, frame: $0) }
        }
        // One source per item, shared by its frames (ImageIO finds a frame faster in a source it already has),
        // and only the current item's source alive.
        var current: (item: Int, source: CGImageSource?)?
        var leftOut = 0
        let built = try makePDF(
            pageCount: pages.count, into: url, open: open,
            page: { index in
                let page = pages[index]
                if current?.item != page.item { current = (page.item, ImageCoding.imageSource(for: items[page.item])) }
                guard let source = current?.source,
                    let image = ImageCoding.orientedImage(from: source, at: page.frame, maxPixelSize: maxPixelSize)
                else {
                    leftOut += 1
                    return nil
                }
                return image
            },
            encode: encode)
        return built.map {
            Result(url: url, byteCount: $0.byteCount, pageCount: $0.pageCount, leftOut: leftOut + $0.leftOut)
        }
    }

    /// The edited photos (pklnx/dokumentum-legacy#5, step 4): one page per `EditedPage`, in order, each decoded only when it is drawn
    /// and cleaned with its edit (`PageCleanup`), so one full-size page is in memory at a time. An image's bytes are
    /// read when its first page is reached, kept for its frames, and let go before the next image is read (pklnx/dokumentum-legacy#73,
    /// item 2), so one photo's bytes are in memory at a time. A page whose image cannot be read, or whose image or
    /// frame cannot be decoded, or whose edit cannot be rendered, is left out and counted. `nil` when no page was
    /// drawn. The PDF is written into a new file at `url`; a write error throws.
    public static func makePDF(fromEditedImages items: [EditedImage], into url: URL) throws -> Result? {
        try makePDF(fromEditedImages: items, into: url, trace: nil)
    }

    /// What `makePDF(fromEditedImages:trace:)` does, for the test that pins one page at a time.
    enum PageEvent: Equatable {
        case decoded(Int)
        case drawn(Int)
    }

    static func makePDF(
        fromEditedImages items: [EditedImage], into url: URL, trace: ((PageEvent) -> Void)?,
        open: PDFWriter.Opener = PDFWriter.createFile, encode: (CGImage) -> EncodedPage? = PDFBuilder.encode(_:)
    ) throws -> Result? {
        let pages = items.indices.flatMap { item in items[item].pages.map { (item: item, page: $0) } }
        var current: (item: Int, source: CGImageSource?)?
        var leftOut = 0
        let built = try makePDF(
            pageCount: pages.count, into: url, open: open,
            page: { index in
                let page = pages[index]
                if current?.item != page.item {
                    // The old image goes before the next is read: one photo's bytes at a time.
                    current = nil
                    current = (page.item, imageSource(of: items[page.item]))
                }
                trace?(.decoded(index))
                guard let source = current?.source, let image = editedPage(source, page.page) else {
                    leftOut += 1
                    return nil
                }
                return image
            },
            encode: encode,
            drawn: { trace?(.drawn($0)) })
        return built.map {
            Result(url: url, byteCount: $0.byteCount, pageCount: $0.pageCount, leftOut: leftOut + $0.leftOut)
        }
    }

    /// The ImageIO source of an edited image's bytes, read now; `nil` when they cannot be read or decoded. A read
    /// that fails leaves the image's pages out: its bytes are already in the hash (the rule since pklnx/dokumentum-legacy#71).
    private static func imageSource(of item: EditedImage) -> CGImageSource? {
        do {
            return ImageCoding.imageSource(for: try item.bytes.read())
        } catch {
            Log.importing.error("Photo not read for the PDF: \(Log.code(of: error), privacy: .public)")
            return nil
        }
    }

    /// One edited page: frame `page.frame` of `source`, decoded large enough that the cropped page keeps up to
    /// `maxPixelSize` on its longer side (finding 4 of the plan review on pklnx/dokumentum-legacy#5), cleaned, and scaled down to at
    /// most `maxPixelSize`. `nil` when the frame does not exist or cannot be decoded or rendered.
    static func editedPage(_ source: CGImageSource, _ page: EditedPage) -> CGImage? {
        guard page.frame >= 0, page.frame < ImageCoding.pageCount(of: source) else { return nil }
        let size = decodeSize(for: page.edit.corners, of: ImageCoding.displayedSize(of: source, at: page.frame))
        guard let image = ImageCoding.orientedImage(from: source, at: page.frame, maxPixelSize: size),
            let edited = PageCleanup.render(image, edit: page.edit)
        else { return nil }
        guard max(edited.width, edited.height) > maxPixelSize else { return edited }
        return ImageCoding.scaled(edited, maxPixelSize: maxPixelSize)
    }

    /// The most pixels a photo is decoded at in full for its crop (finding N1 of a review of pklnx/dokumentum-legacy#118): about a 24 MP photo
    /// (5712 × 4284 px, 24.5 MP). ImageIO decodes a JPEG or HEIC at its full size, a half, a quarter or an eighth and
    /// scales from there, so a decode just above half the photo costs a full decode. Measured on the build machine
    /// (macOS 27, pklnx/dokumentum-legacy#112), peak footprint for a small crop of a 48 MP (8000 × 6000) JPEG: 551 MiB at full size, 460 MiB
    /// at 5656 px (24 MP), 139 MiB at 4000 px (half); HEIC 200, 189 and 56 MiB. A 24.5 MP JPEG at full size: 282 MiB,
    /// HEIC 106 MiB. So a larger photo is decoded at most at the largest of these fractions with at most this many
    /// pixels, and its small crops have fewer than 2400 px.
    static let maxDecodePixels: CGFloat = 25_000_000

    /// The longer side to decode an image of `size` (displayed) at, so that the page inside `quad` keeps
    /// `maxPixelSize` on its longer side once it is straightened: `min(original, maxPixelSize / extent)`, capped at
    /// `decodeCap`. The extent is the straightened page's, the longer of the quad's opposite edges
    /// (`CIPerspectiveCorrection` gives about that size), not its bounding box: a tilted page's box is larger than
    /// the page (finding N2 of a review of pklnx/dokumentum-legacy#118). The full page gives `maxPixelSize`, as `makePDF(fromImageData:)`;
    /// an unknown size too.
    static func decodeSize(for quad: PageQuad, of size: CGSize?) -> Int {
        guard let size, size.width >= 1, size.height >= 1 else { return maxPixelSize }
        let longer = max(size.width, size.height)
        let extent = straightenedExtent(of: quad, in: size)
        let needed = extent >= 1 ? (CGFloat(maxPixelSize) * longer / extent).rounded(.up) : longer
        let decode = min(longer, max(min(needed, decodeCap(for: size)), CGFloat(maxPixelSize)))
        return Int(decode.rounded(.up))
    }

    /// The longer side of the largest of the photo's full size, half, quarter or eighth (ImageIO's decode steps)
    /// with at most `maxDecodePixels`; an eighth at least.
    static func decodeCap(for size: CGSize) -> CGFloat {
        let longer = max(size.width, size.height)
        var divisor: CGFloat = 1
        while divisor < 8, size.width * size.height / (divisor * divisor) > maxDecodePixels { divisor *= 2 }
        return (longer / divisor).rounded(.down)
    }

    /// The longer side, in pixels of an image of `size`, of the page `quad` straightens to: the longest of its four
    /// edges' horizontal and vertical counterparts (top and bottom for the width, left and right for the height).
    static func straightenedExtent(of quad: PageQuad, in size: CGSize) -> CGFloat {
        func length(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            hypot((b.x - a.x) * size.width, (b.y - a.y) * size.height)
        }
        let width = max(length(quad.topLeft, quad.topRight), length(quad.bottomLeft, quad.bottomRight))
        let height = max(length(quad.topLeft, quad.bottomLeft), length(quad.topRight, quad.bottomRight))
        return max(width, height)
    }

    /// Builds the PDF one page at a time into a new file at `url`, written by `PDFWriter` as each page comes:
    /// `page(i)` is asked for each page just before it is drawn, in an autorelease pool of its own. Per page:
    /// 1. an image that is not 8-bit gray or RGB (CMYK, 16-bit, float) and is not scaled down by `encode` anyway is
    ///    drawn into 8-bit sRGB first (`ImageCoding.normalized`);
    /// 2. `encode` makes its JPEG (`encode(_:)`: at most `maxPixelSize`, `jpegQuality`);
    /// 3. when that fails, the image is drawn into 8-bit sRGB and encoded once more;
    /// 4. when that fails too, the page is left out and counted (`leftOut`). Quartz drew such a page uncompressed;
    ///    the writer has no raw-image path (pklnx/dokumentum-legacy#451).
    ///
    /// Pages for which `page` returns `nil` are left out and counted by the caller. The page box is `pageWidth`
    /// wide, with the encoded image's aspect. `drawn(i)` follows each page written. `nil` when no page was written
    /// (no file is then made); a write error throws, and the incomplete file stays for the caller to remove.
    static func makePDF(
        pageCount: Int, into url: URL, open: PDFWriter.Opener = PDFWriter.createFile, page: (Int) -> CGImage?,
        encode: (CGImage) -> EncodedPage? = PDFBuilder.encode(_:),
        drawn: (Int) -> Void = { _ in }
    ) throws -> (byteCount: Int, pageCount: Int, leftOut: Int)? {
        guard pageCount > 0 else { return nil }
        var writer: PDFWriter?
        var pagesDrawn = 0
        var leftOut = 0
        for index in 0..<pageCount {
            try autoreleasepool {
                guard let original = page(index) else { return }
                let image =
                    max(original.width, original.height) > maxPixelSize
                    ? original : (ImageCoding.normalized(original) ?? original)
                guard let encoded = encode(image) ?? ImageCoding.drawnInSRGB(image).flatMap(encode) else {
                    Log.importing.error("Page not encoded as JPEG: left out")
                    leftOut += 1
                    return
                }
                let aspect = CGFloat(encoded.pixelHeight) / CGFloat(max(encoded.pixelWidth, 1))
                let pageBox = CGRect(x: 0, y: 0, width: pageWidth, height: (pageWidth * aspect).rounded())
                if writer == nil { writer = try PDFWriter(url: url, open: open) }
                try writer?.addPage(encoded, mediaBox: pageBox)
                pagesDrawn += 1
                drawn(index)
            }
        }
        guard let writer, pagesDrawn > 0 else { return nil }
        return (try writer.close(), pagesDrawn, leftOut)
    }

    /// The image scaled down to at most `maxPixelSize` and compressed as JPEG at `jpegQuality`; its size and colour
    /// space read back from the JPEG. `nil` when ImageIO cannot encode it as an 8-bit gray or RGB JPEG.
    static func encode(_ image: CGImage) -> EncodedPage? {
        ImageCoding.jpegData(from: image, maxPixelSize: maxPixelSize, quality: jpegQuality).flatMap(EncodedPage.init)
    }
}
