import CoreGraphics
import DokumentumKit
import Foundation
import PDFKit

/// What the stages found in a document's PDF: the fields the result write sets when they differ.
public struct ProcessingResult: Equatable, Sendable {
    public var pageCount: Int
    /// The document's text and its source; `nil` leaves the text record and `textSource` as they are (a test's
    /// stage that only counts pages).
    public var text: ExtractedText?
    /// The PDF with the invisible text layer (pklnx/dokumentum-legacy#6, part 3), which replaces the stored file: a file in the stage's
    /// work folder, mapped (#44); `nil` keeps the stored bytes as they are.
    public var layeredFile: LayeredFile?
    /// The thumbnail to insert when the document has none (`Thumbnail`): set by the queue, only for a document the
    /// re-queue pass recorded for the backfill (pklnx/dokumentum-legacy#6, part 4, N3); `nil` otherwise.
    public var thumbnail: Data?
    /// Where the lines of the first page with text are (pklnx/dokumentum-legacy#11, part 2; `PageLayoutReader`), for sender detection in
    /// the result write; `nil` when no page has text, or from a test's stage that gives none.
    public var firstPageLayout: PageLayout?

    /// The layered file's bytes, mapped.
    public var layeredPDF: Data? { layeredFile?.data }

    public init(
        pageCount: Int, text: ExtractedText? = nil, layeredFile: LayeredFile? = nil, thumbnail: Data? = nil,
        firstPageLayout: PageLayout? = nil
    ) {
        self.pageCount = pageCount
        self.text = text
        self.layeredFile = layeredFile
        self.thumbnail = thumbnail
        self.firstPageLayout = firstPageLayout
    }
}

/// The layered file of one stage run (#44, part 1): `layered.pdf` in the run's work folder, and its bytes mapped
/// (`.alwaysMapped`), so the result write hands the store a file-backed `Data`, never a heap copy. The file is never
/// written while it is mapped. It holds its folder: the queue removes the folder once it has handled the result
/// (`ProcessingQueue`), and a result dropped unhandled (a stage that returned after the queue let it go) removes it
/// with its last reference (`StagingFolder`'s `deinit`). On iOS the mapping relies on the temporary folder having no
/// complete file protection, as the import's build file does (pklnx/dokumentum-legacy#461): a mapped file with
/// complete protection would fail on its first read after the device locks. Equality compares the bytes.
public final class LayeredFile: Equatable, Sendable {
    public let url: URL
    public let data: Data
    public let folder: StagingFolder

    public init(url: URL, data: Data, folder: StagingFolder) {
        self.url = url
        self.data = data
        self.folder = folder
    }

    public static func == (lhs: LayeredFile, rhs: LayeredFile) -> Bool {
        lhs.data == rhs.data
    }
}

/// How many pages the stage reads from one opened document and Quartz draws into one file (#44, part 1):
/// CoreGraphics keeps each drawn page's image stream while its document lives, and Quartz what it draws until the
/// file is closed, so both grow with the chunk, never with the document. Measured bounded at 8 (the plan's probe:
/// 63 MiB on the Mac, 43 MiB on the iOS simulator at 500 pages), with no cost in time for an intact file.
public enum ProcessingChunk {
    public static let pages = 8
}

/// A stage that cannot finish its document now and is not a failure (#44, the maintainer's option B): the queue
/// gives the attempt back and the document waits (`ProcessingQueue`, "Room").
public enum ProcessingDeferral: Error, Equatable {
    /// Too little room for the layered file: `need` bytes must be free before the next attempt.
    case noRoom(need: Int64)
}

/// What a stage reports as it goes: `completed` of `total` steps (pages). Each call tells the queue's stall
/// watchdog that the stage is alive (pklnx/dokumentum-legacy#97 point 3).
public typealias ProcessingProgress = @Sendable (_ completed: Int, _ total: Int) -> Void

/// The work on one document's PDF (plan of pklnx/dokumentum-legacy#4, part 5): it runs off the main actor, with no context open, and
/// throws when the document cannot be processed. The app's stage is `DocumentStage`; tests pass their own.
///
/// A stage reports `progress` at least once per page, and checks for cancellation between pages: the queue cancels
/// it after an interruption or when no progress came for the stall timeout (300 s), and never waits for a cancelled
/// stage before it moves on (`ProcessingQueue`).
public protocol ProcessingStage: Sendable {
    func process(pdfData: Data, progress: @escaping ProcessingProgress) async throws -> ProcessingResult
    /// The free space the stage's work needs, read by the queue before it retries a document that waits for room
    /// (#44, option B); `nil` when unknown (then the queue goes on).
    func availableRoom() -> Int64?
    /// Both figures of the free space (#61), read by the result write's room check and by a room wait that has a
    /// plain need; `nil` when unknown. By default `availableRoom()` as both figures.
    func availableFree() -> TextLayer.Free?
}

extension ProcessingStage {
    public func availableRoom() -> Int64? { nil }

    public func availableFree() -> TextLayer.Free? {
        availableRoom().map { TextLayer.Free(important: $0, plain: $0) }
    }
}

/// The app's stage (pklnx/dokumentum-legacy#6, part 2): PDFKit opens the PDF (unreadable, locked or page-less throws, as step 3's inspect
/// did) and each page gives its text:
/// - a page whose own text has at least 16 non-whitespace characters is a text page (T2), its text trimmed;
/// - every other page is rendered in grayscale at 2400 px on the long side (T3) and recognised (T1,
///   `VisionTextRecognizer`), its lines joined by newlines.
///
/// The text is the pages' texts in page order, joined with a form feed (`ExtractedText`); the source is `.pdfText`
/// when every page was a text page, else `.vision`, also when nothing was found. When pages were recognised, the
/// stage then builds the invisible text layer (`TextLayer`, part 3) in a work folder of its own
/// (`<workRoot>/<UUID>/`): a PDF that passes its rules and its guard is returned as `layeredFile`; otherwise the
/// folder goes, the stored bytes stay as they are, and the reason is logged.
///
/// **In chunks** (#44, part 1): the stage opens the PDF once for its checks and lets it go, then opens it again for
/// each chunk of `ProcessingChunk.pages` pages and keeps that document alive while the chunk's pages are read and
/// rendered, because PDFKit cannot draw a page whose document was released (P-h). The same `Data` serves every
/// chunk, so a mapped source is never copied. A PDF whose cross-reference table must be rebuilt pays that rebuild at
/// each open (about 0.5 s per 274 MiB, plan review N1).
///
/// **Room before the text** (option B addendum, section 3): at the first page that needs recognition the stage runs
/// `TextLayer.precheck` once: the rules over all pages, and, when they refuse nothing, the free space on the work
/// root. Below 2 × the source + 64 MiB it throws `ProcessingDeferral.noRoom` before any page is recognised. A refused
/// PDF reads no room and gets no layer; a PDF with text on every page needs no layer and never reads the room. An
/// image PDF in which recognition would find no line is deferred too (E4): that is only known after the OCR. A
/// `Kept.noRoom` of the layer is thrown the same way.
///
/// The **layout of the first page with text** (pklnx/dokumentum-legacy#11, part 2) comes with the result (`PageLayoutReader`): PDFKit's
/// lines split at column gaps for a text page, Vision's lines for a recognised one. Only that one page is read.
///
/// Before each page the stage checks for cancellation, after it reports progress (page k of n; during the layer,
/// n of n per page or chunk). One page image is alive at a time (an autorelease pool per render).
public struct DocumentStage: ProcessingStage {
    public enum Failure: Error, Equatable {
        /// PDFKit cannot open it, it is locked, or it has no page.
        case unreadablePDF
        /// A page that needs recognition could not be rendered.
        case renderFailed
    }

    /// Opens the PDF for the checks and for each chunk; tests count the documents.
    typealias Opener = @Sendable (Data) -> PDFDocument?
    /// Makes a run's work folder under the work root; tests pass their own.
    typealias FolderMaker = @Sendable (URL) throws -> StagingFolder

    public let recognizer: any TextRecognizing
    public let textLayer: TextLayer
    /// Where each run that builds a layer makes its work folder; `defaultWorkRoot` in the app.
    public let workRoot: URL
    let open: Opener
    let makeFolder: FolderMaker
    let chunkPages: Int

    /// `<tmp>/ProcessingWork`, the app's work root. The launch removes leftovers there where the temporary folder is
    /// the app's own (`StagingFolder.removesLeftoversAtLaunch`).
    public static var defaultWorkRoot: URL {
        FileManager.default.temporaryDirectory.appending(path: "ProcessingWork", directoryHint: .isDirectory)
    }

    public init(
        recognizer: any TextRecognizing = VisionTextRecognizer(), textLayer: TextLayer = TextLayer(),
        workRoot: URL = DocumentStage.defaultWorkRoot
    ) {
        self.init(recognizer: recognizer, textLayer: textLayer, workRoot: workRoot, open: { PDFDocument(data: $0) })
    }

    init(
        recognizer: any TextRecognizing, textLayer: TextLayer = TextLayer(), workRoot: URL,
        open: @escaping Opener, chunkPages: Int = ProcessingChunk.pages,
        makeFolder: @escaping FolderMaker = { try StagingFolder(root: $0) }
    ) {
        self.recognizer = recognizer
        self.textLayer = textLayer
        self.workRoot = workRoot
        self.open = open
        self.makeFolder = makeFolder
        self.chunkPages = max(1, chunkPages)
    }

    public func availableRoom() -> Int64? {
        textLayer.availableCapacity(workRoot)
    }

    public func availableFree() -> TextLayer.Free? {
        textLayer.availableFree(workRoot)
    }

    @concurrent
    public func process(pdfData: Data, progress: @escaping ProcessingProgress) async throws -> ProcessingResult {
        // The checks, on a document that is let go before the pages are read.
        let total = try {
            guard let document = open(pdfData), !document.isLocked, document.pageCount > 0 else {
                throw Failure.unreadablePDF
            }
            return document.pageCount
        }()
        progress(0, total)
        var pages: [String] = []
        var recognised = false
        var recognisedLines: [Int: [RecognizedLine]] = [:]
        var layout: PageLayout?
        var prechecked = false
        var refusal: TextLayer.Kept?
        for first in stride(from: 0, to: total, by: chunkPages) {
            try Task.checkCancellation()
            // Held while its pages are read and rendered: a page is drawn only while its document lives (P-h).
            guard let document = open(pdfData), document.pageCount == total else { throw Failure.unreadablePDF }
            defer { withExtendedLifetime(document) {} }
            for index in first..<min(first + chunkPages, total) {
                try Task.checkCancellation()
                guard let page = document.page(at: index) else { throw Failure.unreadablePDF }
                if let text = PageText.embeddedText(of: page) {
                    pages.append(text)
                    // The first page with text only (pklnx/dokumentum-legacy#11): a 20-page PDF costs what a one-page PDF costs.
                    if layout == nil { layout = PageLayoutReader.layout(ofTextPage: page) }
                } else {
                    if !prechecked {
                        prechecked = true
                        switch textLayer.precheck(source: pdfData, in: workRoot) {
                        case .refused(let reason): refusal = reason
                        case .noRoom(let need): throw ProcessingDeferral.noRoom(need: need)
                        case .ok: break
                        }
                    }
                    // The image goes when the page is recognised: one page image at a time.
                    let image = autoreleasepool { PageText.render(page) }
                    guard let image else { throw Failure.renderFailed }
                    let lines = try await recognizer.recognizeText(in: image)
                    let text = lines.map(\.text).joined(separator: "\n")
                    pages.append(text)
                    recognisedLines[index] = lines
                    recognised = true
                    if layout == nil, !text.allSatisfy(\.isWhitespace) {
                        layout = PageLayoutReader.layout(recognized: lines, on: page)
                    }
                }
                progress(index + 1, total)
            }
        }
        var layered: LayeredFile?
        if recognised, let refusal {
            Log.processing.notice("No text layer; the file is kept as it is: \(refusal.code, privacy: .public)")
        } else if recognised {
            try Task.checkCancellation()
            layered = try buildLayer(pdfData, lines: recognisedLines) { progress(total, total) }
        }
        return ProcessingResult(
            pageCount: total, text: ExtractedText(pages: pages, source: recognised ? .vision : .pdfText),
            layeredFile: layered, firstPageLayout: layout)
    }

    /// The layer in a work folder of its own. Any outcome but a layer removes the folder; `noRoom` defers the
    /// document, `cancelled` throws as a cancelled stage does.
    private func buildLayer(
        _ pdfData: Data, lines: [Int: [RecognizedLine]], progress: () -> Void
    ) throws -> LayeredFile? {
        let folder: StagingFolder
        do {
            folder = try makeFolder(workRoot)
        } catch let error where TextLayer.isOutOfSpace(error) {
            // A full disk defers, never a document finished without its layer (first review N4).
            throw ProcessingDeferral.noRoom(need: TextLayer.need(source: pdfData.count))
        } catch {
            Log.processing.error("No text layer; no work folder: \(Log.code(of: error), privacy: .public)")
            return nil
        }
        // Progress during the layer too, so a large rewrite never looks like a stall (N1).
        switch textLayer.apply(to: pdfData, lines: lines, in: folder, progress: progress) {
        case .layered(let file):
            return file
        case .kept(let reason):
            folder.remove()
            switch reason {
            case .cancelled:
                throw CancellationError()
            case .noRoom(let need):
                throw ProcessingDeferral.noRoom(need: need)
            default:
                Log.processing.notice("No text layer; the file is kept as it is: \(reason.code, privacy: .public)")
                return nil
            }
        }
    }
}
