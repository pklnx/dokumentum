import DokumentumKit
import Foundation
import PDFKit
import SwiftData
import UniformTypeIdentifiers

/// What an import source needs from the importer; the app's tests stub it.
public protocol DocumentImporting: Sendable {
    /// Imports one file whose bytes were already read: a PDF as it is, an image as a one-page PDF (part 3), a
    /// multi-page TIFF as a PDF with a page per frame (pklnx/dokumentum-legacy#90; GIF, APNG and HEIC with several images give their
    /// first).
    /// **PDF bytes are a PDF whatever the label** (pklnx/dokumentum-legacy#86): a sender can declare a PDF as an image, and the image
    /// path would keep only its first page. Never throws: every way it can end is an outcome.
    /// - Parameters:
    ///   - fileName: the file's name with its extension; it becomes the title (`importTitle`).
    ///   - contentType: the type a provider declared; `nil` takes it from the name's extension. Bytes that are
    ///     not a PDF go by it.
    ///   - source: the source of a PDF; an image is always `.image`.
    func importFile(data: Data, fileName: String, contentType: UTType?, source: DocumentSource) async
        -> ImportOutcome

    /// Imports images as one document, one page per image in their order (part 3): photos picked together. A
    /// multi-page TIFF gives a page per frame at its place (pklnx/dokumentum-legacy#90); other formats with several images their first.
    /// - Parameters:
    ///   - fileName: the `originalFileName` (empty for photos); the title when `title` is `nil`.
    ///   - title: the document's title, such as "Photo <date, time>" (PQ2); `nil` takes it from `fileName`.
    func importImages(_ items: [Data], fileName: String, title: String?, source: DocumentSource) async
        -> ImageImportResult

    /// Imports edited photos as one document (pklnx/dokumentum-legacy#5, step 4): a page per `EditedPage`, in order, each cleaned with
    /// its edit (`PageCleanup`). The duplicate hash is today's rule for photos: the original bytes of each
    /// image that keeps at least one page, once per image, in order; the edits do not enter it. So identity
    /// edits, and any other edits, of the same photos are a duplicate of `importImages` of them.
    /// **One photo at a time** (pklnx/dokumentum-legacy#73, item 2): each image's bytes are read when needed (`EditedImage.bytes`) and let
    /// go before the next is read, once for the hash and once for the build. An image that cannot be read for the
    /// hash fails the import (`.couldNotRead`); one that cannot be read for the build is left out and counted.
    /// - Parameters:
    ///   - title: the document's title, such as "Photo <date, time>"; `originalFileName` stays empty.
    func importEditedImages(_ items: [EditedImage], title: String, source: DocumentSource) async
        -> ImageImportResult
}

/// The one import pipeline (plan of pklnx/dokumentum-legacy#4, parts 2 and 3). **One instance for the whole app**, created next to
/// the container in `DokumentumApp`, so every window and every later source (Photos, the share queue) goes
/// through the same actor.
///
/// **It only inserts.** A new `Document` with its `DocumentFile`, `DocumentText` and `DocumentThumbnail`, in one
/// save, in a fresh context. The thumbnail (`Thumbnail`, pklnx/dokumentum-legacy#6 T5) is rendered from page 1 during PDFKit's check; when
/// it cannot be rendered the document is imported without one, and processing never makes one later (N3). It never writes to an existing row: a duplicate is reported, not touched (SwiftData writes whole
/// rows and has no merge policy).
///
/// **Order of one import:** the type (PDF or image: PDF bytes, `%PDF-` within the first KB, are a PDF whatever
/// the label, pklnx/dokumentum-legacy#86; anything else by its label), not empty, the hash (off the actor), the first duplicate
/// check (a short-lived context), for images building the PDF into a file (`PDFBuilder`, off the actor), PDFKit's
/// check (off the actor: it opens, is not locked, has a page; for images from the built file; bytes that only look
/// like a PDF and do not open go on as an image when their label says image, as before pklnx/dokumentum-legacy#86), for images the built
/// file mapped into memory, then `commit`: one synchronous call that opens a fresh context, checks for a duplicate
/// again, inserts and saves. **No `await` while a context is in use** (plan review N3): the contexts live inside
/// synchronous calls only.
///
/// **Concurrent imports.** The awaits for hashing, building and PDFKit let other imports run meanwhile, so
/// large files do not wait for each other. The step that touches the store, `commit`, runs to its end on the
/// actor without a suspension, so two imports of the same bytes can never both pass its duplicate check: one
/// document, one duplicate. That second check is what holds it; the first only saves the work before it.
///
/// **Images (part 3, T3).** The hash is taken over the original bytes, never over the built PDF: an image
/// file's bytes; photos picked together, their bytes concatenated in selection order (the predecessor's
/// `PendingImport.make`). So the same image or the same selection is a duplicate the next time, and the same
/// photos in another order are not. An image that cannot be decoded is left out of the document and counted
/// (`ImageImportResult.leftOut`); the hash still covers its bytes. Edited photos (`importEditedImages`) are read one
/// at a time, for the hash and again for the build, so one photo's bytes are in memory at a time (pklnx/dokumentum-legacy#73, item 2).
///
/// **The PDF of images is built into a file** (pklnx/dokumentum-legacy#451): `<build root>/<UUID>/document.pdf`, one folder per import
/// (`StagingFolder`), written page by page (`PDFWriter`), checked by PDFKit from the file, and handed to the store as
/// a `Data` mapped from the file (`.alwaysMapped`), so the pages are never in memory together at Save. Core Data
/// writes its own copy of the bytes for the external storage. The folder is removed when the import ends, whatever
/// its outcome; the launch removes what a crash left (`defaultBuildRoot`). A build, write or map error is
/// `.storeFailed`: nothing is stored. The file is never rewritten while it is mapped, only removed after the commit.
/// The mapped file relies on the temporary folder having no complete file protection (`NSFileProtectionComplete`):
/// a page read after the device locks would otherwise crash; the app has no data-protection entitlement.
///
/// **The hand-off to processing** (#44, part 2; `ProcessingHandOff`). Every import into a store on disk leaves the
/// stored bytes as a file of their own, so processing maps them instead of reading the store's blob into memory:
/// - an image import hard-links its build file as `<document>.<file>.pdf` inside `commit`, after the insert and
///   **before the save** (the save starts a queue run at once, which must find it);
/// - a PDF import writes its bytes as `incoming-<UUID>.pdf` **after the first duplicate check and PDFKit's check**,
///   off the actor and outside `commit`, and `commit` renames it to its final name before the save (D2 of #44);
/// - the name is registered (`ProcessingHandOff.inFlight`) before anything is written under it and unregistered after
///   the save returned; one `defer` removes the file on every path that does not save it (a duplicate in `commit`, a
///   refused save, any other end after the write);
/// - the `incoming-` file, and an image import's copy when its link fails, are written only when they leave the
///   commit's save its room (`ProcessingHandOff.hasRoom`, #61): a save that finds the disk full ends the app;
/// - a hand-off that cannot be made (no room, the folder, the write, the link, the rename) is logged and the import
///   goes on without one: processing then reads the store. It never fails an import.
///
/// **Room before the save** (#61, part 1; `StoreRoom`): the commit's save writes the PDF and the thumbnail as
/// external files, and a save that finds the disk full ends the app. So `commit`, after its duplicate check (a
/// duplicate needs no room) and before the insert, reserves the PDF's and the thumbnail's bytes on the store, the free
/// space read on the store file's folder, and holds the reservation through the save. Without room the import is
/// `.failed(.noRoom)`: nothing is inserted, and the hand-off, its registration and the build folder go as on every
/// other path that does not save. A store in memory is not checked.
public actor DocumentImporter: DocumentImporting {
    public let container: ModelContainer
    /// This device's `processingDeviceID` (`DeviceIdentity`): the importing device claims the document (T4).
    public let deviceID: String
    private let now: @Sendable () -> Date
    private let makeThumbnail: ThumbnailMaker
    private let retention: TrashRetention
    private let moment: @Sendable () -> TrashRetention.Moment
    /// The folder under which each image import builds its PDF.
    public let buildRoot: URL
    /// Where the import hands its file to processing; `nil` for a store in memory.
    public let handOff: ProcessingHandOff?
    /// The store file, whose room the commit reserves (`StoreRoom`); `nil` for a store in memory.
    let storeURL: URL?
    private let seams: Seams
    /// Both figures of the free space: `seams.free`, or derived from `seams.capacity`, or `TextLayer.volumeFree`.
    private let free: StoreRoom.Reader

    /// `<tmp>/PDFBuild`, the app's build root. The launch removes leftovers there where the temporary folder is the
    /// app's own (`StagingFolder.removesLeftoversAtLaunch`).
    public static var defaultBuildRoot: URL {
        FileManager.default.temporaryDirectory.appending(path: "PDFBuild", directoryHint: .isDirectory)
    }

    /// What tests replace (pklnx/dokumentum-legacy#451); the app uses the defaults.
    struct Seams: Sendable {
        /// Called with the `Data` handed to `DocumentFile`, before the insert.
        var commitWillStore: (@Sendable (Data) -> Void)?
        /// Opens the build file for the writer.
        var openBuildFile: PDFWriter.Opener = PDFWriter.createFile
        /// Saves the commit's context.
        var save: @Sendable (ModelContext) throws -> Void = { try $0.save() }
        /// Writes a PDF import's `incoming-` hand-off (#44, part 2).
        var writeHandOff: ProcessingHandOff.Writer = ProcessingHandOff.newFileWriter
        /// Hard-links an image import's build file as its hand-off (#44, part 2).
        var linkHandOff: ProcessingHandOff.Linker = ProcessingHandOff.hardLinker
        /// The free space before a hand-off takes room on disk and before the commit's save (part 1's seam; first
        /// review of #60, B1): one figure, for plain and important alike. `nil` with `free` `nil` reads
        /// `TextLayer.volumeFree`.
        var capacity: TextLayer.Capacity?
        /// Both figures of the free space (#61); `nil` derives them from `capacity`.
        var free: StoreRoom.Reader?

        /// The reader the importer uses.
        var reader: StoreRoom.Reader {
            free ?? capacity.map(StoreRoom.reader(from:)) ?? TextLayer.volumeFree
        }
    }

    /// Renders a document's thumbnail from its opened PDF; `Thumbnail.make(from:)` in the app, a failing one in
    /// tests.
    public typealias ThumbnailMaker = @Sendable (PDFDocument) -> Data?

    /// - Parameters:
    ///   - retention: the Trash's rule (`TrashRetention.standard`): a document past its expiry is no duplicate (Q8).
    ///   - moment: when the rule is read. It runs off the main actor, so it computes the day itself: in the app
    ///     `AppDay`'s (`-UITestToday` honoured), the day the library and the restore cutoff use. `nil` reads it from
    ///     `now` in the device's current time zone.
    ///   - buildRoot: where image imports build their PDF (`defaultBuildRoot`); tests pass a temporary folder.
    public init(
        container: ModelContainer, deviceID: String, now: @escaping @Sendable () -> Date = { Date() },
        makeThumbnail: @escaping ThumbnailMaker = { Thumbnail.make(from: $0) },
        retention: TrashRetention = .standard, moment: (@Sendable () -> TrashRetention.Moment)? = nil,
        buildRoot: URL = DocumentImporter.defaultBuildRoot
    ) {
        self.init(
            container: container, deviceID: deviceID, now: now, makeThumbnail: makeThumbnail, retention: retention,
            moment: moment, buildRoot: buildRoot, seams: Seams())
    }

    /// The importer with test seams.
    init(
        container: ModelContainer, deviceID: String, now: @escaping @Sendable () -> Date = { Date() },
        makeThumbnail: @escaping ThumbnailMaker = { Thumbnail.make(from: $0) },
        retention: TrashRetention = .standard, moment: (@Sendable () -> TrashRetention.Moment)? = nil,
        buildRoot: URL, seams: Seams
    ) {
        self.container = container
        self.deviceID = deviceID
        self.now = now
        self.makeThumbnail = makeThumbnail
        self.retention = retention
        self.moment = moment ?? { TrashRetention.Moment.system(now: now()) }
        self.buildRoot = buildRoot
        self.handOff = ProcessingHandOff(container: container)
        self.storeURL = StoreRoom.storeURL(of: container)
        self.seams = seams
        self.free = seams.reader
    }

    public func importFile(
        data: Data, fileName: String, contentType: UTType? = nil, source: DocumentSource = .file
    ) async -> ImportOutcome {
        let outcome = await run(data: data, fileName: fileName, contentType: contentType, source: source)
        Self.log(outcome, items: 1, bytes: data.count, leftOut: 0, fileName: fileName)
        return outcome
    }

    public func importImages(
        _ items: [Data], fileName: String, title: String? = nil, source: DocumentSource = .image
    ) async -> ImageImportResult {
        let result = await runImages(items, fileName: fileName, title: title, source: source)
        Self.log(
            result.outcome, items: items.count, bytes: items.reduce(0) { $0 + $1.count }, leftOut: result.leftOut,
            fileName: fileName)
        return result
    }

    public func importEditedImages(_ items: [EditedImage], title: String, source: DocumentSource = .image) async
        -> ImageImportResult
    {
        let kept = items.filter { !$0.pages.isEmpty }
        let (result, bytes) = await runEditedImages(kept, title: title, source: source)
        Self.log(result.outcome, items: kept.count, bytes: bytes, leftOut: result.leftOut, fileName: "")
        return result
    }

    private static func log(_ outcome: ImportOutcome, items: Int, bytes: Int, leftOut: Int, fileName: String) {
        switch outcome {
        case .imported:
            Log.importing.notice(
                """
                Imported: \(items, privacy: .public) items, \(leftOut, privacy: .public) left out, \
                \(bytes, privacy: .public) bytes, \(fileName, privacy: .private)
                """)
        case .duplicate(_, _, let isTrashed):
            Log.importing.notice(
                """
                Duplicate skipped: \(items, privacy: .public) items, \(bytes, privacy: .public) bytes, trashed \
                \(isTrashed, privacy: .public), \(fileName, privacy: .private)
                """)
        case .failed(let failure):
            Log.importing.error(
                """
                Not imported: \(String(describing: failure), privacy: .public), \(items, privacy: .public) items, \
                \(bytes, privacy: .public) bytes, \(fileName, privacy: .private)
                """)
        }
    }

    private func run(data: Data, fileName: String, contentType: UTType?, source: DocumentSource) async
        -> ImportOutcome
    {
        switch Self.kind(of: data, fileName: fileName, contentType: contentType) {
        case nil:
            return .failed(.unsupportedType)
        case .image?:
            return await runImages([data], fileName: fileName, title: nil, source: .image).outcome
        case .pdf?:
            break
        }
        guard !data.isEmpty else { return .failed(.empty) }
        let hash = await Self.hash(data)
        // One moment for both duplicate checks of this import (pklnx/dokumentum-legacy#16, part 1a).
        let moment = self.moment()
        if let duplicate = firstDuplicateCheck(hash, at: moment) { return duplicate }
        let checked: Checked
        switch await Self.validate(data, thumbnail: makeThumbnail) {
        case .failure(.unreadablePDF) where Self.kind(fileName: fileName, contentType: contentType) == .image:
            // Bytes that look like a PDF but do not open as one, under an image label: an image with `%PDF-` in
            // its metadata. It goes on as an image, as before pklnx/dokumentum-legacy#86; a real PDF is never rasterized (`ImageCoding`).
            return await runImages([data], fileName: fileName, title: nil, source: .image).outcome
        case .failure(let failure): return .failed(failure)
        case .success(let result): checked = result
        }
        // The hand-off after both checks, so a duplicate or bytes PDFKit does not open never write one (D2 of #44).
        // The `defer` removes it on every path that does not reach a saved commit.
        let incoming = await Self.writeIncoming(
            data, thumbnail: checked.thumbnail?.count ?? 0, to: handOff, write: seams.writeHandOff, free: free)
        defer { incoming?.end() }
        guard await Self.willCommit() else { return .failed(.storeFailed) }
        return commit(
            pdfData: data, hash: hash, title: importTitle(fromFileName: fileName), fileName: fileName,
            source: source, checked: checked, at: moment, handOff: incoming.map { .incoming($0) })
    }

    /// Writes a PDF import's hand-off off the actor (up to the PDF's size): `nil` without a hand-off folder, without
    /// room for it and the commit's save (`ProcessingHandOff.hasRoom`: 2 × the PDF + the `thumbnail`'s bytes) or when
    /// it cannot be written.
    @concurrent
    static func writeIncoming(
        _ data: Data, thumbnail: Int, to handOff: ProcessingHandOff?, write: @escaping ProcessingHandOff.Writer,
        free: @escaping StoreRoom.Reader
    ) async -> ProcessingHandOff.File? {
        handOff?.writeIncoming(data, thumbnail: thumbnail, write: write, free: free)
    }

    /// The test hook before the commit (`ProcessingEnvironment.importWillCommit`); `false` when it threw, which ends the
    /// import as the store refusing it (a test's stand-in for an import that ends between its work and its commit).
    private static func willCommit() async -> Bool {
        guard let hook = ProcessingEnvironment.current.importWillCommit else { return true }
        do {
            try await hook()
            return true
        } catch {
            Log.importing.error("Import ended before its commit: \(Log.code(of: error), privacy: .public)")
            return false
        }
    }

    /// Images to one PDF: the hash over the original bytes, the first duplicate check, the PDF built into the
    /// import's build folder (that takes time, so the commit checks again), PDFKit's check of the built file, the
    /// file mapped, then `commit`. The folder goes when this returns.
    private func runImages(_ items: [Data], fileName: String, title: String?, source: DocumentSource) async
        -> ImageImportResult
    {
        guard items.contains(where: { !$0.isEmpty }) else { return ImageImportResult(outcome: .failed(.empty)) }
        let hash = await Self.hash(concatenating: items)
        let moment = self.moment()
        if let duplicate = firstDuplicateCheck(hash, at: moment) { return ImageImportResult(outcome: duplicate) }
        guard let folder = await Self.makeBuildFolder(in: buildRoot) else {
            return ImageImportResult(outcome: .failed(.storeFailed))
        }
        defer { await Self.remove(folder) }
        let built: PDFBuilder.Result
        switch await Self.buildPDF(items, into: Self.buildFile(in: folder), open: seams.openBuildFile) {
        case .written(let result): built = result
        case .noPage: return ImageImportResult(outcome: .failed(.unreadableImage))
        case .writeFailed: return ImageImportResult(outcome: .failed(.storeFailed))
        }
        let checked: Checked
        switch await Self.validate(url: built.url, thumbnail: makeThumbnail) {
        case .failure: return ImageImportResult(outcome: .failed(.unreadableImage))
        case .success(let result): checked = result
        }
        guard await Self.willCommit() else { return ImageImportResult(outcome: .failed(.storeFailed)) }
        guard let pdfData = Self.mapped(built.url) else { return ImageImportResult(outcome: .failed(.storeFailed)) }
        let outcome = commit(
            pdfData: pdfData, hash: hash, title: title ?? importTitle(fromFileName: fileName),
            fileName: fileName, source: source, checked: checked, at: moment, handOff: .link(built.url))
        // Left out counts only for the document saved here.
        guard case .imported = outcome else { return ImageImportResult(outcome: outcome) }
        return ImageImportResult(outcome: outcome, leftOut: built.leftOut)
    }

    /// Edited photos to one PDF, in the order of `runImages`: the hash over the kept images' original bytes
    /// (each image once, finding 2 of the plan review on pklnx/dokumentum-legacy#5), read one image at a time (pklnx/dokumentum-legacy#73, item 2), the first
    /// duplicate check, the PDF built with the edits into the import's build folder (each image read again, one at a
    /// time), PDFKit's check of the built file, the file mapped, then `commit`. `items` are the images that keep a
    /// page. The folder goes when this returns.
    /// - Returns: the result and the number of bytes hashed (0 when the hash pass failed), for the log.
    private func runEditedImages(_ items: [EditedImage], title: String, source: DocumentSource) async
        -> (ImageImportResult, bytes: Int)
    {
        let hashed: (hash: String, bytes: Int)
        do {
            hashed = try await Self.hash(concatenating: items.map(\.bytes))
        } catch {
            Log.importing.error("Photo not read for the hash: \(Log.code(of: error), privacy: .public)")
            return (ImageImportResult(outcome: .failed(.couldNotRead)), 0)
        }
        guard hashed.bytes > 0 else { return (ImageImportResult(outcome: .failed(.empty)), 0) }
        let hash = hashed.hash
        let moment = self.moment()
        if let duplicate = firstDuplicateCheck(hash, at: moment) {
            return (ImageImportResult(outcome: duplicate), hashed.bytes)
        }
        guard let folder = await Self.makeBuildFolder(in: buildRoot) else {
            return (ImageImportResult(outcome: .failed(.storeFailed)), hashed.bytes)
        }
        defer { await Self.remove(folder) }
        let built: PDFBuilder.Result
        switch await Self.buildPDF(edited: items, into: Self.buildFile(in: folder), open: seams.openBuildFile) {
        case .written(let result): built = result
        case .noPage: return (ImageImportResult(outcome: .failed(.unreadableImage)), hashed.bytes)
        case .writeFailed: return (ImageImportResult(outcome: .failed(.storeFailed)), hashed.bytes)
        }
        let checked: Checked
        switch await Self.validate(url: built.url, thumbnail: makeThumbnail) {
        case .failure: return (ImageImportResult(outcome: .failed(.unreadableImage)), hashed.bytes)
        case .success(let result): checked = result
        }
        guard await Self.willCommit() else { return (ImageImportResult(outcome: .failed(.storeFailed)), hashed.bytes) }
        guard let pdfData = Self.mapped(built.url) else {
            return (ImageImportResult(outcome: .failed(.storeFailed)), hashed.bytes)
        }
        let outcome = commit(
            pdfData: pdfData, hash: hash, title: title, fileName: "", source: source, checked: checked, at: moment,
            handOff: .link(built.url))
        guard case .imported = outcome else { return (ImageImportResult(outcome: outcome), hashed.bytes) }
        return (ImageImportResult(outcome: outcome, leftOut: built.leftOut), hashed.bytes)
    }

    /// The duplicate check before the work, in a short-lived context: the existing document, a store failure,
    /// or `nil` to go on.
    private func firstDuplicateCheck(_ hash: String, at moment: TrashRetention.Moment) -> ImportOutcome? {
        do {
            let context = ModelContext(container)
            return try Self.existingDocument(withHash: hash, in: context, retention: retention, at: moment)
        } catch {
            Log.importing.error("Duplicate check failed: \(Log.code(of: error), privacy: .public)")
            return .failed(.storeFailed)
        }
    }

    /// Where a commit's hand-off comes from (#44, part 2).
    enum HandOffSource {
        /// An image import's build file, hard-linked under the final name.
        case link(URL)
        /// A PDF import's `incoming-` file, renamed to the final name.
        case incoming(ProcessingHandOff.File)
    }

    /// The second duplicate check, the room (#61), the insert, the hand-off and the one save, in a fresh context,
    /// without a suspension. `hash` is the input's (T3), `pdfData` what is stored; `moment` is the first check's, so
    /// both agree. The room: the PDF's and the thumbnail's bytes reserved on the store (`StoreRoom`) and held through
    /// the save; without room `.failed(.noRoom)`, nothing inserted. The hand-off is made under the final name after the
    /// insert and before the save, and removed when the save fails; its name is unregistered when `commit` returns.
    private func commit(
        pdfData data: Data, hash: String, title: String, fileName: String, source: DocumentSource, checked: Checked,
        at moment: TrashRetention.Moment, handOff handOffSource: HandOffSource? = nil
    ) -> ImportOutcome {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        do {
            if let duplicate = try Self.existingDocument(
                withHash: hash, in: context, retention: retention, at: moment)
            {
                return duplicate
            }
        } catch {
            Log.importing.error("Duplicate check failed: \(Log.code(of: error), privacy: .public)")
            return .failed(.storeFailed)
        }
        // After the duplicate check (a duplicate needs no room), before anything is inserted or handed off (#61).
        var reservation: StoreRoom.Reservation?
        if let storeURL {
            let bytes = Int64(data.count) + Int64(checked.thumbnail?.count ?? 0)
            let folder = StoreRoom.folder(of: storeURL)
            let free = free
            guard let granted = StoreRoom.reserve(store: storeURL, bytes: bytes, free: { free(folder) }) else {
                return .failed(.noRoom)
            }
            reservation = granted
        }
        // Released when the save returned or threw: the written bytes then count in the free space.
        defer { reservation?.release() }
        let date = now()
        // `documentDate` stays the import time until step 10 detects it (PQ2); `isInbox` keeps its default.
        let document = Document(title: normalizedTitle(title), createdAt: date)
        document.originalFileName = fileName
        document.source = source
        document.contentHash = hash
        document.fileSize = data.count
        document.pageCount = checked.pageCount
        document.processingState = .pending
        document.processingDeviceID = deviceID
        document.processingClaimedAt = date
        seams.commitWillStore?(data)
        let file = DocumentFile(documentID: document.id, pdfData: data, createdAt: date)
        let text = DocumentText(documentID: document.id, createdAt: date)
        context.insert(document)
        context.insert(file)
        context.insert(text)
        document.file = file
        document.text = text
        if let imageData = checked.thumbnail {
            let thumbnail = DocumentThumbnail(documentID: document.id, imageData: imageData, createdAt: date)
            context.insert(thumbnail)
            document.thumbnail = thumbnail
        }
        // Before the save: the save starts a queue run, which must find it (#44, part 2).
        let handed = makeHandOff(handOffSource, size: data.count, document: document.instanceID, file: file.instanceID)
        defer { handed?.end() }
        do {
            try seams.save(context)
        } catch {
            context.rollback()
            Log.importing.error("Import not saved: \(Log.code(of: error), privacy: .public)")
            return .failed(.storeFailed)
        }
        handed?.markSaved()
        return .imported(instanceID: document.instanceID)
    }

    /// The hand-off under its final name, or `nil` without one (logged where it failed).
    private func makeHandOff(
        _ source: HandOffSource?, size: Int, document: UUID, file: UUID
    ) -> ProcessingHandOff.File? {
        guard let handOff, let source else { return nil }
        switch source {
        case .link(let url):
            return handOff.link(url, size: size, document: document, file: file, linker: seams.linkHandOff, free: free)
        case .incoming(let incoming):
            return incoming.rename(to: handOff.url(document: document, file: file)) ? incoming : nil
        }
    }

    /// What the importer does with a file of a type.
    enum Kind: Equatable {
        case pdf, image
    }

    /// PDF bytes are a PDF whatever the label (pklnx/dokumentum-legacy#86, T1): `ImportContent.isPDF`. Anything else by its label.
    static func kind(of data: Data, fileName: String, contentType: UTType?) -> Kind? {
        if ImportContent.isPDF(data) { return .pdf }
        return kind(fileName: fileName, contentType: contentType)
    }

    /// The label's kind: PDF or image by the declared type, else by the name's extension; `nil` for anything
    /// else.
    static func kind(fileName: String, contentType: UTType?) -> Kind? {
        guard let type = contentType ?? UTType(filenameExtension: (fileName as NSString).pathExtension) else {
            return nil
        }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        return nil
    }

    @concurrent
    static func hash(_ data: Data) async -> String {
        ContentHash.sha256(data)
    }

    @concurrent
    static func hash(concatenating items: [Data]) async -> String {
        ContentHash.sha256(concatenating: items)
    }

    /// The hash over sources read one at a time, off the actor (pklnx/dokumentum-legacy#73, item 2).
    @concurrent
    static func hash(concatenating sources: [any ImageBytesSource]) async throws -> (hash: String, bytes: Int) {
        try ContentHash.sha256(concatenating: sources)
    }

    /// What building the PDF gave.
    enum Built: Sendable {
        case written(PDFBuilder.Result)
        /// No page could be decoded or encoded.
        case noPage
        /// The file could not be written (a full disk).
        case writeFailed
    }

    /// `PDFBuilder` into `url`, off the actor: decoding and compressing images takes time. At the default quality of
    /// service (`ImageCoding.atDefaultQuality`).
    @concurrent
    static func buildPDF(_ items: [Data], into url: URL, open: @escaping PDFWriter.Opener) async -> Built {
        await ImageCoding.atDefaultQuality {
            built { try PDFBuilder.makePDF(fromImageData: items, into: url, open: open) }
        }
    }

    /// `PDFBuilder` for edited photos into `url`, off the actor, at the default quality of service.
    @concurrent
    static func buildPDF(edited items: [EditedImage], into url: URL, open: @escaping PDFWriter.Opener) async -> Built {
        await ImageCoding.atDefaultQuality {
            built { try PDFBuilder.makePDF(fromEditedImages: items, into: url, trace: nil, open: open) }
        }
    }

    private static func built(_ build: () throws -> PDFBuilder.Result?) -> Built {
        do {
            return try build().map(Built.written) ?? .noPage
        } catch {
            Log.importing.error("PDF not written: \(Log.code(of: error), privacy: .public)")
            return .writeFailed
        }
    }

    /// A new build folder under `root`, off the actor; `nil` when it cannot be made (the error is logged).
    @concurrent
    static func makeBuildFolder(in root: URL) async -> StagingFolder? {
        do {
            return try StagingFolder(root: root)
        } catch {
            Log.importing.error("PDF build folder not made: \(Log.code(of: error), privacy: .public)")
            return nil
        }
    }

    /// The PDF's file in a build folder.
    static func buildFile(in folder: StagingFolder) -> URL {
        folder.url.appending(path: "document.pdf", directoryHint: .notDirectory)
    }

    /// Removes a build folder, off the actor.
    @concurrent
    static func remove(_ folder: StagingFolder) async {
        folder.remove()
    }

    /// The built file as bytes backed by the file (`.alwaysMapped`): the store reads them from there, and no copy
    /// of the PDF is made in memory. `nil` when it cannot be mapped.
    static func mapped(_ url: URL) -> Data? {
        do {
            return try Data(contentsOf: url, options: .alwaysMapped)
        } catch {
            Log.importing.error("Built PDF not mapped: \(Log.code(of: error), privacy: .public)")
            return nil
        }
    }

    /// What PDFKit's check found: the page count and the thumbnail, `nil` when it could not be rendered.
    struct Checked: Sendable {
        var pageCount: Int
        var thumbnail: Data?
    }

    /// PDFKit's check: the PDF opens, is not locked by a password (PQ9) and has a page. Off the actor. A PDF
    /// without a page counts as unreadable: PDFKit on 27 does not open one (`aFileThatFailsInsertsNothing`).
    /// With the PDF open, `thumbnail` renders page 1 (T5); a render failure leaves the thumbnail out and the
    /// import goes on.
    @concurrent
    static func validate(_ data: Data, thumbnail: ThumbnailMaker) async -> Result<Checked, ImportFailure> {
        check(PDFDocument(data: data), thumbnail: thumbnail)
    }

    /// PDFKit's check of a built PDF, from its file (pklnx/dokumentum-legacy#451).
    @concurrent
    static func validate(url: URL, thumbnail: ThumbnailMaker) async -> Result<Checked, ImportFailure> {
        check(PDFDocument(url: url), thumbnail: thumbnail)
    }

    private static func check(_ document: PDFDocument?, thumbnail: ThumbnailMaker) -> Result<Checked, ImportFailure> {
        guard let document else { return .failure(.unreadablePDF) }
        if document.isLocked { return .failure(.passwordProtected) }
        guard document.pageCount > 0 else { return .failure(.unreadablePDF) }
        let image = withExtendedLifetime(document) { thumbnail(document) }
        if image == nil { Log.importing.notice("No thumbnail: page 1 could not be rendered") }
        return .success(Checked(pageCount: document.pageCount, thumbnail: image))
    }

    /// The document that already holds these bytes, trashed ones included (PQ3): the oldest with this
    /// `contentHash` **that has not left the Trash** (pklnx/dokumentum-legacy#16, part 1a, Q8). A trashed document past its expiry
    /// (`TrashRetention`) cannot be seen, opened or restored, so it is no duplicate: its file imports as a new
    /// document, which shares the hash with it until the purge (part 1b) deletes it. So every document with the hash
    /// is read (few rows) and the oldest one that has not expired is taken. It reads only `Document` rows, never a
    /// file, thumbnail or text (`ImportSQLTests`): every document gets its hash at import, so the predecessor's
    /// fallback that hashed stored PDFs is gone.
    ///
    /// **Copies** (pklnx/dokumentum-legacy#339): the choice **between different documents** stays `createdAt`. Within the `instanceID` it finds,
    /// it reports the title and the trash state of the **pick** among the rows it fetched (`DocumentCopies`), the copy
    /// the list shows. **The edge:** the pick has expired in the Trash and another copy is live. The importer then
    /// reports a duplicate that no list shows, which contradicts the rule above (a document nobody can see is no
    /// duplicate). It is the mixed-trash case, accepted by the maintainer: skipping such a document would import a
    /// second one, which is no better.
    public static func existingDocument(
        withHash hash: String, in context: ModelContext, retention: TrashRetention = .standard,
        at moment: TrashRetention.Moment
    ) throws -> ImportOutcome? {
        let descriptor = FetchDescriptor<Document>(
            predicate: #Predicate { $0.contentHash == hash }, sortBy: [SortDescriptor(\.createdAt)])
        let rows = try context.fetch(descriptor)
        let existing = rows.first { document in
            document.deletedAt.map { !retention.isExpired(deletedAt: $0, at: moment) } ?? true
        }
        guard let existing else { return nil }
        let shown = DocumentCopies.pick(rows.filter { $0.instanceID == existing.instanceID }) ?? existing
        return .duplicate(of: shown.instanceID, title: shown.title, isTrashed: shown.deletedAt != nil)
    }
}
