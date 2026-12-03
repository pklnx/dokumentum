import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image decoding and encoding for `PDFBuilder` (plan of pklnx/dokumentum-legacy#4, part 3). Ported from the predecessor's
/// `ImageCoding`. The photo
/// cleanup (step 4) decodes through it too, at its own size (`PDFBuilder.decodeSize`). A multi-page TIFF is a
/// page per frame (pklnx/dokumentum-legacy#90);
/// other formats with several images (GIF, APNG, HEIC collections) are their first image.
public enum ImageCoding {
    /// Runs `work`, which decodes or encodes images, on a thread at the default quality of service, and suspends
    /// the caller until it is done. ImageIO waits on threads of its own that run at the default class or none; a
    /// task started from a tap, or a test, runs at user-initiated, so a decode on its thread waits on a lower class,
    /// which the Thread Performance Checker reports as a priority inversion (pklnx/dokumentum-legacy#73, #16). The caller is suspended,
    /// not blocked, so nothing waits across classes; the result is the same.
    public static func atDefaultQuality<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .default).async(qos: .default, flags: .enforceQoS) {
                continuation.resume(returning: work())
            }
        }
    }

    /// Decodes the first image in `data` with its EXIF orientation applied (a phone stores a portrait photo as
    /// landscape pixels and an orientation tag), scaled down so its longer side is at most `maxPixelSize`.
    /// Smaller images keep their size. `nil` when ImageIO cannot decode it, and `nil` for a PDF (`imageSource`).
    public static func orientedImage(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = imageSource(for: data) else { return nil }
        return orientedImage(from: source, at: 0, maxPixelSize: maxPixelSize)
    }

    /// An ImageIO source for `data`; `nil` when ImageIO cannot read it, and `nil` for a PDF: ImageIO decodes a
    /// PDF's first page as an image, and the image path never rasterizes a PDF, whatever reached it (pklnx/dokumentum-legacy#86, T3).
    /// A PDF stays a PDF only on the PDF path.
    public static func imageSource(for data: Data) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type.conforms(to: .pdf) {
            return nil
        }
        return source
    }

    /// The pages `source` gives (pklnx/dokumentum-legacy#90): a TIFF, decided by ImageIO's type of the bytes and not by a label, gives
    /// one per frame ImageIO counts (it does not count a reduced-resolution preview or a frame it cannot
    /// read); every other image, including GIF, APNG and HEIC with several images, gives one.
    public static func pageCount(of source: CGImageSource) -> Int {
        guard let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type.conforms(to: .tiff)
        else { return 1 }
        return max(CGImageSourceGetCount(source), 1)
    }

    /// Decodes image `index` of `source` like `orientedImage(from:maxPixelSize:)`, with that image's own
    /// orientation applied. `nil` when it cannot be decoded.
    public static func orientedImage(from source: CGImageSource, at index: Int, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
    }

    /// The size image `index` of `source` displays, in pixels: its stored size, width and height swapped for
    /// an EXIF orientation that turns it a quarter (5–8). `nil` when ImageIO gives no size.
    public static func displayedSize(of source: CGImageSource, at index: Int) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// The image as JPEG with `quality`, first scaled down to `maxPixelSize` on its longer side if it is
    /// larger.
    public static func jpegData(from image: CGImage, maxPixelSize: Int? = nil, quality: CGFloat) -> Data? {
        var image = image
        if let maxPixelSize, max(image.width, image.height) > maxPixelSize {
            image = scaled(image, maxPixelSize: maxPixelSize) ?? image
        }
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// The image scaled so its longer side is `maxPixelSize`, in 8-bit sRGB.
    public static func scaled(_ image: CGImage, maxPixelSize: Int) -> CGImage? {
        let scale = CGFloat(maxPixelSize) / CGFloat(max(image.width, image.height, 1))
        let width = max(Int(CGFloat(image.width) * scale), 1)
        let height = max(Int(CGFloat(image.height) * scale), 1)
        return drawnInSRGB(image, width: width, height: height)
    }

    /// The image itself when it is 8-bit gray or RGB, the kinds a PDF page embeds as JPEG (pklnx/dokumentum-legacy#451); anything else
    /// (CMYK, 16-bit, float, indexed) drawn into 8-bit sRGB at its size. `nil` when that drawing fails.
    public static func normalized(_ image: CGImage) -> CGImage? {
        let model = image.colorSpace?.model
        if image.bitsPerComponent == 8, model == .monochrome || model == .rgb { return image }
        return drawnInSRGB(image)
    }

    /// The image drawn into 8-bit sRGB at `width` × `height` (its own size by default).
    public static func drawnInSRGB(_ image: CGImage, width: Int? = nil, height: Int? = nil) -> CGImage? {
        let width = width ?? image.width
        let height = height ?? image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
