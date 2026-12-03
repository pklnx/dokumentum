import Foundation

/// Where the bytes of one picked image come from (pklnx/dokumentum-legacy#73, item 2). The photo cleanup and the edited import read a photo
/// only when they need it and let it go before they read the next, so the picked photos' bytes in memory do not grow
/// with the selection: between uses, a picked photo waits in a file (`StagedImageFile`).
///
/// `read()` is synchronous: `PDFBuilder` reads inside its synchronous page closure. It runs off the main actor (the
/// hash pass, the build, the cleanup's decodes in `ImageCoding.atDefaultQuality`).
public protocol ImageBytesSource: Sendable {
    /// The bytes exactly as received. Throws when they cannot be read (the file is gone, an I/O error).
    func read() throws -> Data
}

/// Bytes already in memory: a scan's pages, `EditedImage(data:pages:)`, tests.
public struct InMemoryImageBytes: ImageBytesSource {
    public let data: Data

    public init(_ data: Data) {
        self.data = data
    }

    public func read() throws -> Data { data }
}

/// A picked photo written to its pick's `StagingFolder`. It holds the folder, so the folder lives as long as anything
/// can still read from it.
public struct StagedImageFile: ImageBytesSource {
    public let url: URL
    public let folder: StagingFolder

    public init(url: URL, folder: StagingFolder) {
        self.url = url
        self.folder = folder
    }

    public func read() throws -> Data {
        try Data(contentsOf: url)
    }
}
