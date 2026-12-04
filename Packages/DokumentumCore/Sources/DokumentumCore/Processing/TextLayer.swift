import CoreGraphics
import CoreText
import Foundation
import PDFKit

/// The invisible text layer (pklnx/dokumentum-legacy#6, part 3; plan Approach 2 with Revision 1, B1, N5, R1-N1): the recognised lines
/// drawn invisibly into a copy of the PDF, so the stored file itself becomes searchable. The rewrite replaces the
/// stored PDF and no original is kept (the maintainer's P4), so **it happens only when every rule below holds**;
/// otherwise the stored bytes stay exactly as they are and the text goes only into `DocumentText`. When a case is
/// unclear, the answer is "no rewrite".
///
/// A rewrite needs (`refusal`):
/// - at least one recognised line to add (a page that gave no lines is no reason to rewrite);
/// - a PDF that is not encrypted and has no `DokumentumTextLayer` key in its Info dictionary (an earlier layer, N5:
///   a layered PDF is never layered again);
/// - a catalog with no keys beyond `/Type` and `/Pages` (what a `CGContext` writes, P-l): embedded files (`/Names`,
///   `/AF`, e-invoices), `/PageLabels`, XMP `/Metadata`, `/StructTreeRoot`, `/Outlines`, `/AcroForm`, and anything
///   else mean no rewrite;
/// - page dictionaries with no keys beyond `/Type /Parent /Contents /Resources /MediaBox /CropBox /Rotate`:
///   annotations, extra boxes, `/StructParents` and anything else mean no rewrite;
/// - no font without an embedded font program (`/FontFile`, `/FontFile2`, `/FontFile3`) in any page's resources,
///   their form XObjects, patterns or Type 3 fonts (R1-N1): a redraw substitutes such a font (P-m).
///
/// **Without a whole copy in memory** (#44, part 1; plan revisions 1 and 2 and the option B addendum). `apply` writes
/// into a work folder (`StagingFolder` under `DocumentStage.workRoot`) and opens what it needs itself, per chunk of
/// `ProcessingChunk.pages` pages:
/// 1. **the rules**, once, on one `CGPDFDocument` and one `PDFDocument` of the source, which are then let go (N12):
///    a refusal comes before any file is written;
/// 2. **the room** (`availableCapacity` on the work folder): at least 2 × the source + `roomMargin` (the layered
///    file, then the store's copy at the save), else `Kept.noRoom`;
/// 3. **the redraw**, each chunk into a Quartz file of its own (`chunk-<k>.pdf`, `CGContext(url:)`, `closePDF()`
///    after the chunk), from a `CGPDFDocument` and a `PDFDocument` opened for that chunk: every page with
///    `drawPDFPage` into a page with the source's media and crop box, each recognised line drawn invisibly into its
///    bounding box (font size the box height, scaled to the box width). Quartz keeps what it draws until
///    `closePDF()`, so closing every 8 pages bounds it;
/// 4. **the join** (`PDFChunkJoiner`) into `layered.pdf`: the chunks' objects re-serialised into one layout of the
///    app's own, subset tags unique, each page's rotation from the source, and an Info dictionary with the source's
///    entries, each with its type and exact value, plus `DokumentumTextLayer` = `1` (`TextLayerInfo.swift`; PDFKit's
///    own Info changes values, B1 of PR pklnx/dokumentum-legacy#134). An Info entry that cannot be carried exactly
///    (a stream) means no rewrite. A chunk file is removed once it is joined;
/// 5. **the room while writing** (D1): after each chunk is drawn, after each chunk is joined and once more on the
///    whole file, the free space must stay at least the work folder's bytes (chunk files plus `layered.pdf`) +
///    `roomMargin`, else `Kept.noRoom`. A write that fails for lack of room (`ENOSPC`, `NSFileWriteOutOfSpaceError`)
///    is `Kept.noRoom` too; any other write error is `rewriteFailed`. **A silent Quartz failure** (`closePDF()`
///    reports none, and leaves a short chunk file; E2): when the join or the guard refuses a layer and the free space
///    is then below `roomMargin` + the last chunk file's size, the outcome is `Kept.noRoom`, not the refusal;
/// 6. **the guard** on the mapped layered file.
///
/// `Kept.noRoom` carries the room the next attempt needs: before the redraw 2 × the source + `roomMargin`; while
/// writing 2 × max(source, W × n ÷ k) + `roomMargin`, W the work folder's bytes at the stop, k the pages drawn so far
/// of n. The stage turns it into `ProcessingDeferral.noRoom`: the document waits for room (`ProcessingQueue`). The
/// redraw, the join, the walk and the guard stop between pages, chunks or 256 objects when the stage is cancelled
/// (`Kept.cancelled`).
///
/// **The guard** (`verify`, all must hold, else the original stays), in this order: the layout walk
/// (`PDFLayoutCheck`, without PDFKit or CoreGraphics, B1, B3); the new PDF opens, unencrypted; the same page count;
/// its catalog and pages within the allow-lists; the same Info attributes (PDFKit) and every Info entry with its
/// type and exact value (CoreGraphics: a string's bytes, so a date keeps its text and time zone) plus the marker;
/// then a pass over the chunks, both documents opened again per chunk: per page the same media box, crop box and
/// rotation, every line of the source page's own text still in the page's text, every drawn line in its page's
/// text; then a second pass: every page rendered pixel-identical to the source at 300 px on the long side (crop box,
/// rotation applied, RGB). So the order of failures is today's, with the layout first (N2).
public struct TextLayer: Sendable {
    /// The Info key that marks a layered PDF (N5).
    public static let markerKey = "DokumentumTextLayer"
    /// The catalog keys a rewrite carries: what a `CGContext` writes.
    public static let catalogKeys: Set<String> = ["Type", "Pages"]
    /// The page keys a rewrite carries.
    public static let pageKeys: Set<String> = [
        "Type", "Parent", "Contents", "Resources", "MediaBox", "CropBox", "Rotate",
    ]
    /// The long side of the guard's renders, in pixels.
    public static let guardLongSide = 300
    /// How deep the font check follows resources (form XObjects in form XObjects, patterns, Type 3 fonts). Deeper
    /// counts as a font that is not embedded: no rewrite.
    static let resourceDepth = 8
    /// What the room checks leave free beyond what they count: 64 MiB.
    public static let roomMargin: Int64 = 64 << 20

    /// Why the stored PDF was kept as it is.
    public enum Kept: Equatable, Sendable {
        /// No recognised line to add.
        case noLines
        /// CoreGraphics cannot open the PDF.
        case unreadable
        case encrypted
        /// It carries `DokumentumTextLayer` (an earlier layer).
        case marked
        /// A catalog key outside `catalogKeys`.
        case catalogKey(String)
        /// A key outside `pageKeys` on the page at `page` (from 0).
        case pageKey(page: Int, key: String)
        /// A font without an embedded font program on the page at `page`.
        case nonEmbeddedFont(page: Int)
        /// An Info entry that cannot be carried exactly (a stream): the rewrite would change it.
        case infoValue
        /// The redraw, the join or a write gave no PDF (an unknown chunk layout, an I/O error).
        case rewriteFailed
        /// The stage was cancelled during the layer (N-1 of PR pklnx/dokumentum-legacy#134's review B).
        case cancelled
        /// The rewritten PDF did not pass the guard.
        case guardFailed(GuardFailure)
        /// Too little room on the work folder's volume (option B): `need` bytes must be free before the next
        /// attempt. Never final: the stage defers the document.
        case noRoom(need: Int64)

        /// A fixed name for the log (never a key or text from the PDF).
        public var code: String {
            switch self {
            case .noLines: "noLines"
            case .unreadable: "unreadable"
            case .encrypted: "encrypted"
            case .marked: "marked"
            case .catalogKey: "catalogKey"
            case .pageKey: "pageKey"
            case .nonEmbeddedFont: "nonEmbeddedFont"
            case .infoValue: "infoValue"
            case .rewriteFailed: "rewriteFailed"
            case .cancelled: "cancelled"
            case .guardFailed(let failure): "guard.\(failure.code)"
            case .noRoom: "noRoom"
            }
        }
    }

    /// What the guard found different in the rewritten PDF.
    public enum GuardFailure: Equatable, Sendable {
        /// The layout walk found a problem (`PDFLayoutCheck`, B1, B3).
        case layout
        case unreadable
        case pageCount
        /// Its catalog or a page holds a key outside the allow-lists.
        case structure
        case boxes(page: Int)
        case rotation(page: Int)
        case attributes
        /// A line of the source page's own text is not in the page's text any more.
        case sourceText(page: Int)
        /// A drawn line is not in its page's text.
        case line(page: Int)
        case pixels(page: Int)

        var code: String {
            switch self {
            case .layout: "layout"
            case .unreadable: "unreadable"
            case .pageCount: "pageCount"
            case .structure: "structure"
            case .boxes: "boxes"
            case .rotation: "rotation"
            case .attributes: "attributes"
            case .sourceText: "sourceText"
            case .line: "line"
            case .pixels: "pixels"
            }
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// The rewritten PDF, which passed the guard: a file in the work folder, mapped.
        case layered(LayeredFile)
        case kept(Kept)
    }

    /// What the check before the text found (`precheck(source:in:)`, option B addendum section 3).
    public enum Precheck: Equatable, Sendable {
        /// The rules refuse a layer: the text goes on, no layer is built, no room is read.
        case refused(Kept)
        /// Less room than 2 × the source + `roomMargin`.
        case noRoom(need: Int64)
        case ok
    }

    /// What the tests see as the layer is written.
    enum Event: Equatable, Sendable {
        /// A chunk's Quartz context was made.
        case contextMade(chunk: Int)
        /// A page was drawn into the context of `chunk`.
        case pageDrawn(chunk: Int)
        /// A chunk's context was closed; its file.
        case contextClosed(chunk: Int, file: URL)
        /// The joiner joined `chunk` and removed its file.
        case joined(chunk: Int)
        /// The walk read `objects` objects.
        case walked(objects: Int)
    }

    /// Reads the free space for a folder; `nil` when it cannot be read (then the checks go on).
    public typealias Capacity = @Sendable (URL) -> Int64?

    /// Tests only: changes the rewritten PDF before the guard sees it, to show the guard rejects it. Its result is
    /// written to `altered.pdf` in the work folder and mapped (N8): no mapped file is ever written.
    let alterRewrite: (@Sendable (Data) -> Data)?
    /// The free space; `volumeCapacity` in the app.
    let availableCapacity: Capacity
    /// Both figures of the free space (#61); `volumeFree` in the app. The queue's result write reads it
    /// (`ProcessingStage.availableFree()`).
    let availableFree: StoreRoom.Reader
    /// Tests only: what happens as the layer is written.
    let events: (@Sendable (Event) -> Void)?
    /// Opens the joined file for writing; tests pass their own.
    let openOutput: PDFWriter.Opener
    /// Pages per chunk file: `ProcessingChunk.pages`.
    let chunkPages: Int

    public init() {
        self.init(alterRewrite: nil)
    }

    /// - Parameters:
    ///   - availableCapacity: the combined figure; `nil` derives it from `availableFree` (its `combined`).
    ///   - availableFree: both figures; `nil` derives them from `availableCapacity` (plain = important = the
    ///     injected figure), and without either the app's `volumeCapacity` and `volumeFree` are read.
    init(
        alterRewrite: (@Sendable (Data) -> Data)? = nil,
        availableCapacity: Capacity? = nil, availableFree: StoreRoom.Reader? = nil,
        events: (@Sendable (Event) -> Void)? = nil, openOutput: @escaping PDFWriter.Opener = PDFWriter.createFile,
        chunkPages: Int = ProcessingChunk.pages
    ) {
        self.alterRewrite = alterRewrite
        switch (availableCapacity, availableFree) {
        case (let capacity?, let free?):
            self.availableCapacity = capacity
            self.availableFree = free
        case (let capacity?, nil):
            self.availableCapacity = capacity
            self.availableFree = StoreRoom.reader(from: capacity)
        case (nil, let free?):
            self.availableCapacity = { free($0)?.combined }
            self.availableFree = free
        case (nil, nil):
            self.availableCapacity = TextLayer.volumeCapacity
            self.availableFree = TextLayer.volumeFree
        }
        self.events = events
        self.openOutput = openOutput
        self.chunkPages = max(1, chunkPages)
    }

    /// Both figures of the free space of a volume (#61), as one resource read gives them: `important` is
    /// `volumeAvailableCapacityForImportantUsage` (what iOS frees for the user's own data, purgeable space included),
    /// `plain` is `volumeAvailableCapacity` (what is free right now). Either can be missing.
    public struct Free: Equatable, Sendable {
        public var important: Int64?
        public var plain: Int64?

        public init(important: Int64?, plain: Int64?) {
            self.important = important
            self.plain = plain
        }

        /// The larger of the two (a disk image reports 0 for `important`): the figure part 1 and #60 read.
        public var combined: Int64 { max(important ?? 0, plain ?? 0) }
    }

    /// The free space of `url`'s volume, both figures (`Free`), read on the nearest folder that exists; `nil` when
    /// neither can be read. The work root (the temporary folder) and the store (Application Support) are both in the
    /// app's container, on one volume (checked on the Mac and the iOS simulator, #44).
    public static let volumeFree: StoreRoom.Reader = { url in
        var folder = url
        while !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)),
            folder.pathComponents.count > 1
        {
            folder = folder.deletingLastPathComponent()
        }
        guard
            let values = try? folder.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
            ])
        else { return nil }
        let important = values.volumeAvailableCapacityForImportantUsage
        let plain = values.volumeAvailableCapacity.map(Int64.init)
        if important == nil, plain == nil { return nil }
        return Free(important: important, plain: plain)
    }

    /// The free space of `url`'s volume for important use, or the plain free space where that figure is not
    /// computed: `volumeFree`'s `combined`, the same read.
    public static let volumeCapacity: Capacity = { volumeFree($0)?.combined }

    /// The room the layer needs before it is drawn: 2 × the source + `roomMargin`.
    static func need(source: Int) -> Int64 {
        2 * Int64(source) + roomMargin
    }

    /// The check before the text (option B addendum section 3): the rules once, then, when they refuse nothing, the
    /// room on `folder` (the work root).
    public func precheck(source: Data, in folder: URL) -> Precheck {
        if let refusal = Self.rules(source).refusal { return .refused(refusal) }
        let need = Self.need(source: source.count)
        if let free = availableCapacity(folder), free < need { return .noRoom(need: need) }
        return .ok
    }

    /// The layered PDF for `source`, written into `folder`, or why it is kept. `lines` are the recognised lines per
    /// page index, their boxes normalised to the page as rendered (crop box, rotation applied, origin bottom left),
    /// as `PageText.render` and Vision give them. `progress` is called once per page of the redraw, once per chunk
    /// of the join and of the guard's first pass, and once per page of its pixel pass (the stall watchdog). On
    /// `.kept` the caller removes `folder`.
    public func apply(
        to source: Data, lines: [Int: [RecognizedLine]], in folder: StagingFolder, progress: () -> Void = {}
    ) -> Outcome {
        let drawable = lines.mapValues(Self.drawable).filter { !$0.value.isEmpty }
        guard !drawable.isEmpty else { return .kept(.noLines) }
        let facts = Self.rules(source)
        if let refusal = facts.refusal { return .kept(refusal) }
        guard let info = facts.info, let infoText = Self.serializedDictionary(Self.markedInfo(info)) else {
            return .kept(.infoValue)
        }
        let need = Self.need(source: source.count)
        if let free = availableCapacity(folder.url), free < need { return .kept(.noRoom(need: need)) }
        var written = Written(source: source.count, pages: facts.pageCount)
        let layered: Data
        do {
            layered = try write(
                source, lines: drawable, info: infoText, pageCount: facts.pageCount, in: folder.url, written: &written,
                progress: progress)
        } catch let stop as Stop {
            guard stop.kept == .rewriteFailed else { return .kept(stop.kept) }
            return .kept(roomAfterRefusal(written, in: folder.url) ?? .rewriteFailed)
        } catch {
            return .kept(roomAfterRefusal(written, in: folder.url) ?? .rewriteFailed)
        }
        let failure = Self.verify(
            layered, source: source, sourceInfo: info, lines: drawable, chunkPages: chunkPages, progress: progress,
            onObjects: { events?(.walked(objects: $0)) })
        if Task.isCancelled { return .kept(.cancelled) }
        if let failure {
            return .kept(roomAfterRefusal(written, in: folder.url) ?? .guardFailed(failure))
        }
        let url = folder.url.appending(path: alterRewrite == nil ? Self.layeredName : Self.alteredName)
        return .layered(LayeredFile(url: url, data: layered, folder: folder))
    }

    // MARK: - The rewrite

    static let layeredName = "layered.pdf"
    static let alteredName = "altered.pdf"

    /// Ends the rewrite with a reason to keep the file.
    struct Stop: Error {
        let kept: Kept
    }

    /// What the rewrite has written so far, for the room checks.
    struct Written {
        let source: Int
        let pages: Int
        var pagesDrawn = 0
        /// The size of the last chunk file Quartz closed (E2).
        var lastChunk: Int64 = 0
    }

    /// The facts of the source the rewrite needs, read once with both documents let go after (N12): the refusal of
    /// the rules, the Info entries, the page count.
    static func rules(_ source: Data) -> (refusal: Kept?, info: [[UInt8]: InfoValue]?, pageCount: Int) {
        guard let cg = cgDocument(source), let document = PDFDocument(data: source) else {
            return (.unreadable, nil, 0)
        }
        if let refusal = refusal(of: cg, document: document) { return (refusal, nil, 0) }
        return (nil, info(of: cg), cg.numberOfPages)
    }

    /// The redraw per chunk and the join, with the room checks (D1) and cancellation; the joined file (or
    /// `altered.pdf`), mapped. Throws `Stop` with the reason, or the write error.
    private func write(
        _ source: Data, lines: [Int: [RecognizedLine]], info: String, pageCount: Int, in folder: URL,
        written: inout Written, progress: () -> Void
    ) throws -> Data {
        var room = written
        defer { written = room }
        let check = { (written: Written) throws in
            if let kept = self.roomWhileWriting(written, in: folder) { throw Stop(kept: kept) }
        }
        let (chunks, rotations) = try Self.redraw(
            source, lines: lines, pageCount: pageCount, chunkPages: chunkPages, in: folder, events: events,
            progress: progress
        ) { chunk, file in
            room.pagesDrawn = min(pageCount, (chunk + 1) * chunkPages)
            room.lastChunk = Self.size(of: file)
            try check(room)
        }
        let output = folder.appending(path: Self.layeredName)
        do {
            try withoutActuallyEscaping(progress) { progress in
                try PDFChunkJoiner(
                    chunks: chunks, rotations: rotations, info: info, output: output, open: openOutput,
                    afterChunk: { chunk in
                        events?(.joined(chunk: chunk))
                        progress()
                        try check(room)
                    }
                ).join()
            }
        } catch PDFChunkJoiner.JoinError.cancelled {
            throw Stop(kept: .cancelled)
        } catch let error where Self.isOutOfSpace(error) {
            throw Stop(kept: .noRoom(need: Self.need(afterStop: room, workBytes: Self.workBytes(in: folder))))
        }
        var file = output
        if let alterRewrite {
            file = folder.appending(path: Self.alteredName)
            let altered = alterRewrite(try Data(contentsOf: output, options: .alwaysMapped))
            do {
                try altered.write(to: file, options: .withoutOverwriting)
            } catch let error where Self.isOutOfSpace(error) {
                throw Stop(kept: .noRoom(need: Self.need(afterStop: room, workBytes: Self.workBytes(in: folder))))
            }
        }
        // The room once more, on the whole file.
        try check(room)
        return try Data(contentsOf: file, options: .alwaysMapped)
    }

    /// The redraw: each chunk of `chunkPages` pages into `chunk-<k>.pdf` in `folder`, from documents opened for that
    /// chunk; after each closed chunk `afterChunk` (the room check) runs. Returns the chunk files and each page's
    /// rotation. Throws `Stop(.cancelled)` between pages when the task is cancelled, and `Stop(.rewriteFailed)` when
    /// a document or a context cannot be made.
    static func redraw(
        _ source: Data, lines: [Int: [RecognizedLine]], pageCount: Int, chunkPages: Int, in folder: URL,
        events: (@Sendable (Event) -> Void)? = nil, progress: () -> Void,
        afterChunk: (Int, URL) throws -> Void = { _, _ in }
    ) throws -> (chunks: [URL], rotations: [Int]) {
        var chunks: [URL] = []
        var rotations: [Int] = []
        for (chunk, first) in stride(from: 0, to: pageCount, by: chunkPages).enumerated() {
            let file = folder.appending(path: "chunk-\(chunk).pdf")
            try autoreleasepool {
                // Opened for this chunk only: Quartz and CoreGraphics keep what a document draws while it lives.
                guard let cg = cgDocument(source), let document = PDFDocument(data: source),
                    cg.numberOfPages == pageCount, let firstPage = cg.page(at: first + 1)
                else { throw Stop(kept: .rewriteFailed) }
                var firstBox = firstPage.getBoxRect(.mediaBox)
                guard let context = CGContext(file as CFURL, mediaBox: &firstBox, nil) else {
                    throw Stop(kept: .rewriteFailed)
                }
                events?(.contextMade(chunk: chunk))
                for index in first..<min(first + chunkPages, pageCount) {
                    guard !Task.isCancelled else {
                        context.closePDF()
                        throw Stop(kept: .cancelled)
                    }
                    guard let page = cg.page(at: index + 1), let original = document.page(at: index) else {
                        context.closePDF()
                        throw Stop(kept: .rewriteFailed)
                    }
                    var mediaBox = page.getBoxRect(.mediaBox)
                    var cropBox = page.getBoxRect(.cropBox)
                    let boxes: [CFString: Any] = [
                        kCGPDFContextMediaBox: Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size),
                        kCGPDFContextCropBox: Data(bytes: &cropBox, count: MemoryLayout<CGRect>.size),
                    ]
                    context.beginPDFPage(boxes as CFDictionary)
                    context.drawPDFPage(page)
                    if let pageLines = lines[index] { drawInvisibly(pageLines, on: original, in: context) }
                    context.endPDFPage()
                    rotations.append(original.rotation)
                    events?(.pageDrawn(chunk: chunk))
                    progress()
                }
                context.closePDF()
                withExtendedLifetime((cg, document)) {}
            }
            chunks.append(file)
            events?(.contextClosed(chunk: chunk, file: file))
            try afterChunk(chunk, file)
        }
        return (chunks, rotations)
    }

    /// The redraw and the join without the room checks and the guard, into `folder`: the layered file a source
    /// gives, mapped; `nil` when a step fails. With `info`, that Info instead of the source's. Tests only (they
    /// alter a layer in the joiner's own layout).
    static func rewrite(
        _ source: Data, lines: [Int: [RecognizedLine]], info: [[UInt8]: InfoValue]? = nil, in folder: URL,
        chunkPages: Int = ProcessingChunk.pages
    ) -> Data? {
        guard let cg = cgDocument(source), let sourceInfo = info ?? Self.info(of: cg),
            let text = serializedDictionary(markedInfo(sourceInfo))
        else { return nil }
        let pageCount = cg.numberOfPages
        let work = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)) != nil,
            let (chunks, rotations) = try? redraw(
                source, lines: lines.mapValues(drawable), pageCount: pageCount, chunkPages: chunkPages, in: work,
                progress: {})
        else { return nil }
        let output = work.appending(path: layeredName)
        guard (try? PDFChunkJoiner(chunks: chunks, rotations: rotations, info: text, output: output).join()) != nil
        else { return nil }
        return try? Data(contentsOf: output, options: .alwaysMapped)
    }

    // MARK: - Room

    /// The running check (D1): `nil` while the free space is at least the work folder's bytes + `roomMargin`.
    func roomWhileWriting(_ written: Written, in folder: URL) -> Kept? {
        guard let free = availableCapacity(folder) else { return nil }
        let work = Self.workBytes(in: folder)
        guard free < work + Self.roomMargin else { return nil }
        return .noRoom(need: Self.need(afterStop: written, workBytes: work))
    }

    /// E2: after the join or the guard refused a layer, `.noRoom` when the free space is below `roomMargin` + the
    /// last chunk file's size: a Quartz write that failed silently on a full disk, never a layer refused for good.
    func roomAfterRefusal(_ written: Written, in folder: URL) -> Kept? {
        guard written.pagesDrawn > 0, let free = availableCapacity(folder),
            free < Self.roomMargin + written.lastChunk
        else { return nil }
        return .noRoom(need: Self.need(afterStop: written, workBytes: Self.workBytes(in: folder)))
    }

    /// The room the next attempt needs after a stop while writing: 2 × max(source, W × n ÷ k) + `roomMargin`.
    static func need(afterStop written: Written, workBytes: Int64) -> Int64 {
        let drawn = max(1, written.pagesDrawn)
        let estimate = workBytes * Int64(max(written.pages, drawn)) / Int64(drawn)
        return 2 * max(Int64(written.source), estimate) + roomMargin
    }

    /// W: the bytes of the files in the work folder (chunk files, `layered.pdf`, `altered.pdf`).
    static func workBytes(in folder: URL) -> Int64 {
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [])) ?? []
        return entries.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func size(of file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// A write error for lack of room: POSIX `ENOSPC` or Cocoa's `NSFileWriteOutOfSpaceError`, also underlying.
    static func isOutOfSpace(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isOutOfSpace(underlying) }
        return false
    }

    /// The lines that can be drawn: with text, and a box of positive size inside the page (clipped to it).
    static func drawable(_ lines: [RecognizedLine]) -> [RecognizedLine] {
        lines.compactMap { line in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let box = line.boundingBox.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !text.isEmpty, !box.isNull, box.width > 0, box.height > 0 else { return nil }
            return RecognizedLine(text: text, boundingBox: box)
        }
    }

    static func cgDocument(_ data: Data) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGPDFDocument(provider)
    }

    // MARK: - The rules before a rewrite

    /// Why `source` must not be rewritten, or `nil` when it may be.
    static func refusal(of source: CGPDFDocument, document: PDFDocument) -> Kept? {
        if source.isEncrypted || document.isEncrypted || document.isLocked { return .encrypted }
        if isMarked(source, document: document) { return .marked }
        guard let catalog = source.catalog else { return .unreadable }
        guard info(of: source) != nil else { return .infoValue }
        if let key = keys(of: catalog).sorted().first(where: { !catalogKeys.contains($0) }) {
            return .catalogKey(key)
        }
        guard source.numberOfPages == document.pageCount, source.numberOfPages > 0 else { return .unreadable }
        for index in 0..<source.numberOfPages {
            guard let page = source.page(at: index + 1), let dictionary = page.dictionary else { return .unreadable }
            if let key = keys(of: dictionary).sorted().first(where: { !pageKeys.contains($0) }) {
                return .pageKey(page: index, key: key)
            }
            if hasFontWithoutProgram(resources(of: dictionary), depth: 0) { return .nonEmbeddedFont(page: index) }
        }
        return nil
    }

    /// Whether the Info dictionary has the marker key, whatever its value.
    static func isMarked(_ source: CGPDFDocument, document: PDFDocument) -> Bool {
        if document.documentAttributes?[markerKey] != nil { return true }
        guard let info = source.info else { return false }
        return keys(of: info).contains(markerKey)
    }

    static func keys(of dictionary: CGPDFDictionaryRef) -> Set<String> {
        var keys: Set<String> = []
        CGPDFDictionaryApplyBlock(
            dictionary,
            { key, _, _ in
                keys.insert(String(cString: key))
                return true
            }, nil)
        return keys
    }

    /// A page's resources, inherited from its page tree nodes when the page has none.
    static func resources(of page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var node: CGPDFDictionaryRef? = page
        for _ in 0..<64 {
            guard let current = node else { return nil }
            if let resources = dictionary(current, "Resources") { return resources }
            node = dictionary(current, "Parent")
        }
        return nil
    }

    /// Whether `resources` (or what they use, `depth` levels down) hold a font without an embedded program, or
    /// something the check cannot read.
    static func hasFontWithoutProgram(_ resources: CGPDFDictionaryRef?, depth: Int) -> Bool {
        guard let resources else { return false }
        guard depth < resourceDepth else { return true }
        if let fonts = dictionary(resources, "Font") {
            var missing = false
            forEachValue(of: fonts) { value in
                guard let font = dictionaryValue(value), isEmbedded(font, depth: depth) else {
                    missing = true
                    return false
                }
                return true
            }
            if missing { return true }
        }
        for name in ["XObject", "Pattern"] {
            guard let entries = dictionary(resources, name) else { continue }
            var missing = false
            forEachValue(of: entries) { value in
                // Images and shading patterns have no resources; forms and tiling patterns may.
                guard let stream = streamValue(value), let streamDictionary = CGPDFStreamGetDictionary(stream),
                    let inner = dictionary(streamDictionary, "Resources")
                else { return true }
                missing = hasFontWithoutProgram(inner, depth: depth + 1)
                return !missing
            }
            if missing { return true }
        }
        return false
    }

    /// Whether `font` carries its program: a Type 3 font is drawn by the PDF itself (its own resources are
    /// checked), a Type 0 font by its descendant, every other one by `/FontFile`, `/FontFile2` or `/FontFile3` in its
    /// descriptor. A font the check cannot read counts as not embedded.
    static func isEmbedded(_ font: CGPDFDictionaryRef, depth: Int) -> Bool {
        switch name(font, "Subtype") {
        case "Type3":
            return !hasFontWithoutProgram(dictionary(font, "Resources"), depth: depth + 1)
        case "Type0":
            var array: CGPDFArrayRef?
            var descendant: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetArray(font, "DescendantFonts", &array), let array, CGPDFArrayGetCount(array) == 1,
                CGPDFArrayGetDictionary(array, 0, &descendant), let descendant
            else { return false }
            return hasProgram(descendant)
        default:
            return hasProgram(font)
        }
    }

    static func hasProgram(_ font: CGPDFDictionaryRef) -> Bool {
        guard let descriptor = dictionary(font, "FontDescriptor") else { return false }
        return ["FontFile", "FontFile2", "FontFile3"].contains { (key: String) -> Bool in
            var stream: CGPDFStreamRef?
            return CGPDFDictionaryGetStream(descriptor, key, &stream)
        }
    }

    static func dictionary(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, key, &value) else { return nil }
        return value
    }

    static func name(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &value), let value else { return nil }
        return String(cString: value)
    }

    static func forEachValue(of dictionary: CGPDFDictionaryRef, _ body: (CGPDFObjectRef) -> Bool) {
        CGPDFDictionaryApplyBlock(dictionary, { _, value, _ in body(value) }, nil)
    }

    static func dictionaryValue(_ object: CGPDFObjectRef) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        guard CGPDFObjectGetValue(object, .dictionary, &value) else { return nil }
        return value
    }

    static func streamValue(_ object: CGPDFObjectRef) -> CGPDFStreamRef? {
        var value: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &value) else { return nil }
        return value
    }

    /// Draws `lines` invisibly in the page's own space: each normalised box is placed on the page as rendered (crop
    /// box, rotation) and mapped back through the inverse of the page's display transform.
    static func drawInvisibly(_ lines: [RecognizedLine], on page: PDFPage, in context: CGContext) {
        var size = page.bounds(for: .cropBox).size
        if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(page.transform(for: .cropBox).inverted())
        context.setTextDrawingMode(.invisible)
        for line in lines {
            let box = CGRect(
                x: line.boundingBox.minX * size.width, y: line.boundingBox.minY * size.height,
                width: line.boundingBox.width * size.width, height: line.boundingBox.height * size.height)
            let font = CTFontCreateWithName("Helvetica" as CFString, box.height, nil)
            let attributed = NSAttributedString(
                string: line.text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let typeset = CTLineCreateWithAttributedString(attributed)
            var descent: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(typeset, nil, &descent, nil))
            guard width > 0 else { continue }
            context.saveGState()
            context.translateBy(x: box.minX, y: box.minY + descent)
            context.scaleBy(x: box.width / width, y: 1)
            context.textPosition = .zero
            CTLineDraw(typeset, context)
            context.restoreGState()
        }
    }

    // MARK: - The guard

    /// What differs between the layered PDF and the source, or `nil` when nothing does (or the task was cancelled:
    /// the caller checks). The order of failures is today's, with the layout walk first (N2).
    static func verify(
        _ layered: Data, source: Data, sourceInfo: [[UInt8]: InfoValue], lines: [Int: [RecognizedLine]],
        chunkPages: Int, progress: () -> Void, onObjects: ((Int) -> Void)? = nil
    ) -> GuardFailure? {
        // 1. The layout, read in place (B1, B3).
        switch PDFLayoutCheck.check(layered, onObjects: onObjects) {
        case .valid: break
        case .problems: return .layout
        case .cancelled: return nil
        }
        // 2. The whole-document checks, each document opened once and let go.
        let pageCount: Int
        do {
            guard let output = PDFDocument(data: layered), !output.isLocked, !output.isEncrypted,
                let outputCG = cgDocument(layered), !outputCG.isEncrypted
            else { return .unreadable }
            guard let document = PDFDocument(data: source) else { return .unreadable }
            pageCount = document.pageCount
            guard output.pageCount == pageCount, outputCG.numberOfPages == pageCount else { return .pageCount }
            guard let catalog = outputCG.catalog, keys(of: catalog).isSubset(of: catalogKeys) else { return .structure }
            for index in 0..<outputCG.numberOfPages {
                guard let dictionary = outputCG.page(at: index + 1)?.dictionary,
                    keys(of: dictionary).isSubset(of: pageKeys)
                else { return .structure }
            }
            guard attributesMatch(output, outputCG, sourceInfo: sourceInfo, document: document) else {
                return .attributes
            }
        }
        // 3. A first pass over the chunks: boxes, rotation, the source page's own text, the drawn lines.
        for first in stride(from: 0, to: pageCount, by: chunkPages) {
            guard !Task.isCancelled else { return nil }
            let failure = autoreleasepool { () -> GuardFailure? in
                guard let document = PDFDocument(data: source), let output = PDFDocument(data: layered) else {
                    return .unreadable
                }
                for index in first..<min(first + chunkPages, pageCount) {
                    guard let before = document.page(at: index), let after = output.page(at: index) else {
                        return .pageCount
                    }
                    guard before.bounds(for: .mediaBox) == after.bounds(for: .mediaBox),
                        before.bounds(for: .cropBox) == after.bounds(for: .cropBox)
                    else { return .boxes(page: index) }
                    guard before.rotation == after.rotation else { return .rotation(page: index) }
                    let text = compact(after.string ?? "")
                    let sourceLines = (before.string ?? "").split(whereSeparator: \.isNewline).map {
                        compact(String($0))
                    }
                    guard sourceLines.allSatisfy({ $0.isEmpty || text.contains($0) }) else {
                        return .sourceText(page: index)
                    }
                    guard (lines[index] ?? []).allSatisfy({ text.contains(compact($0.text)) }) else {
                        return .line(page: index)
                    }
                }
                return nil
            }
            if let failure { return failure }
            progress()
        }
        // 4. A second pass: pixels.
        for first in stride(from: 0, to: pageCount, by: chunkPages) {
            guard let document = PDFDocument(data: source), let output = PDFDocument(data: layered) else {
                return .unreadable
            }
            for index in first..<min(first + chunkPages, pageCount) {
                guard !Task.isCancelled else { return nil }
                let same = autoreleasepool { () -> Bool in
                    guard let before = document.page(at: index), let after = output.page(at: index),
                        let expected = pixels(of: before), let actual = pixels(of: after)
                    else { return false }
                    return expected == actual
                }
                guard same else { return .pixels(page: index) }
                progress()
            }
            withExtendedLifetime((document, output)) {}
        }
        return nil
    }

    /// The same Info attributes as the source plus the marker, as PDFKit reads them, and **every Info entry the same
    /// as the source's plus the marker, as CoreGraphics reads it: its type and its exact value** (a string's bytes,
    /// so a date keeps its text and its time zone; B1 of PR pklnx/dokumentum-legacy#134).
    static func attributesMatch(
        _ output: PDFDocument, _ outputCG: CGPDFDocument, sourceInfo: [[UInt8]: InfoValue], document: PDFDocument
    ) -> Bool {
        var expected = document.documentAttributes ?? [:]
        expected[markerKey] = "1"
        guard NSDictionary(dictionary: expected).isEqual(to: output.documentAttributes ?? [:]) else { return false }
        guard let outputInfo = info(of: outputCG) else { return false }
        return outputInfo == markedInfo(sourceInfo)
    }

    /// `text` without whitespace: the extracted text of a page may break or join lines differently.
    static func compact(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
    }

    /// The page rendered in RGB on white at `guardLongSide` pixels on the long side, crop box and rotation applied:
    /// its bytes, for the guard's compare.
    static func pixels(of page: PDFPage) -> [UInt8]? {
        guard let size = PageText.renderSize(of: page, longSide: guardLongSide),
            let context = CGContext(
                data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: size.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        var bounds = page.bounds(for: .cropBox).size
        if page.rotation % 180 != 0 { bounds = CGSize(width: bounds.height, height: bounds.width) }
        context.scaleBy(x: CGFloat(size.width) / bounds.width, y: CGFloat(size.height) / bounds.height)
        page.draw(with: .cropBox, to: context)
        guard let data = context.data else { return nil }
        return Array(
            UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: size.width * size.height * 4))
    }
}
