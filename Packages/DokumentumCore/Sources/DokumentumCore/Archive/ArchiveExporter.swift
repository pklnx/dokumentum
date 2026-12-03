import DokumentumKit
import Foundation
import SwiftData

/// How far an export is: documents handled (written or found gone) of all.
public struct ArchiveExportProgress: Sendable, Equatable {
    public var done: Int
    public var total: Int

    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }
}

/// What one export wrote.
public struct ArchiveExportReport: Sendable, Equatable {
    /// Why a document was written without its PDF or its text.
    public enum MissingReason: String, Sendable, Equatable {
        /// No record: none linked, none the repair's assignment gives it, none on a younger copy.
        case noRecord
        /// A file record without data (still downloading).
        case noData
    }

    /// A document written without its PDF or its text.
    public struct Missing: Sendable, Equatable {
        public var instanceID: UUID
        /// The document's folder in the archive, `documents/<name>` or `trash/<name>`.
        public var path: String
        public var reason: MissingReason

        public init(instanceID: UUID, path: String, reason: MissingReason) {
            self.instanceID = instanceID
            self.path = path
            self.reason = reason
        }
    }

    /// The finished archive folder.
    public var folder: URL
    /// Folders written to `documents/` and to `trash/`.
    public var documents = 0
    public var trashed = 0
    /// Documents deleted during the export, before their turn: skipped.
    public var gone = 0
    /// Documents written without `document.pdf`, and without `text.txt` for want of a text record.
    public var withoutPDF: [Missing] = []
    public var withoutText: [Missing] = []
    public var tags = 0
    public var correspondents = 0
    public var documentTypes = 0
    public var savedViews = 0

    public init(folder: URL) {
        self.folder = folder
    }
}

/// The backup export (pklnx/dokumentum-legacy#17, part 1): writes the archive folder format 1.0 (`ArchiveFormat`,
/// `docs/development/archive-format.md`) into a folder the user chose. Reads only; it never saves the store.
///
/// - **Writing:** it creates `<name>.partial` (never reusing an existing folder: ` 2`, ` 3` when that name exists),
///   writes the documents, then the metadata files, `README.txt`, and `manifest.json` last, then renames the folder to
///   `<name>` without replacing anything there (`renamex_np` with `RENAME_EXCL`; where the volume does not support it,
///   a check of the name and then `moveItem`, which never replaces either); an existing name gets ` 2`, ` 3`. Every
///   write and the rename go through `NSFileCoordinator` (iCloud Drive). **On an error or a cancellation it removes
///   only the folder it created**, and nothing else. A killed process leaves `<name>.partial`.
/// - **Memory:** a first read takes the documents' `instanceID`s and the repair's assignment of unlinked files and
///   texts; then each document is loaded with its file and text in a fresh `ModelContext` (never saved) and written,
///   inside one `autoreleasepool` with nothing awaited, so one PDF is in memory at a time.
/// - **Copies sharing an `instanceID`** are one record. For **documents** the pick is written (`DocumentCopies`,
///   `CopyOrder.pick`, pklnx/dokumentum-legacy#339: the last modified copy), and the folders are in keeper order (`createdAt`, then
///   `instanceID`) of the picks. For tags, correspondents, types, saved views and unlinked blobs the copy with the oldest
///   `createdAt` is written (`oldestPerInstance`; on a tie, the first the store returns). Records that share only an
///   `id` are all written.
/// - **A PDF or text the document does not link:** the repair's assignment (`RepairPlanner.relinkBlobs`: documents in
///   keeper order, each without a linked record, get one unlinked record whose `documentID` names them), else the
///   record a younger copy of the document links; else the document is written without it and listed in the report.
///   The export assigns at once, without pass 4's wait on a store that syncs (pklnx/dokumentum-legacy#408): a backup written while a blob waits
///   can hold a copy's PDF or text under its sibling. It writes nothing to the store.
/// - **Deletes during the export:** a document gone when its turn comes is skipped and counted (`gone`).
/// - **Consistency:** the metadata files are written after the documents and hold every tag, correspondent and
///   document type of the store, tombstones included, and every saved view, so every reference a document wrote
///   resolves inside the folder.
/// - **Cancellation** is checked between documents and before the rename: the export then throws
///   `CancellationError` and removes its folder.
public struct ArchiveExporter: Sendable {
    /// Test seams; empty in the app.
    public struct Hooks: Sendable {
        /// Writes one file in place of the live write (a test fails it).
        public var write: (@Sendable (Data, URL) throws -> Void)?
        /// Before each document's read, with its `instanceID` (a test deletes it there).
        public var beforeDocument: (@Sendable (UUID) -> Void)?
        /// Takes the path of a volume without `RENAME_EXCL` (the check and `moveItem`).
        public var exclusiveRenameUnsupported = false
        /// The fallback take-over captures its linked-only fingerprint from this exact export read.
        var documentRead: (@Sendable (Document, ModelContext) throws -> Void)?

        public init(
            write: (@Sendable (Data, URL) throws -> Void)? = nil, beforeDocument: (@Sendable (UUID) -> Void)? = nil,
            exclusiveRenameUnsupported: Bool = false
        ) {
            self.write = write
            self.beforeDocument = beforeDocument
            self.exclusiveRenameUnsupported = exclusiveRenameUnsupported
        }
    }

    /// The highest ` n` tried for a free folder name.
    static let maximumNameAttempts = 1_000

    private let app: ArchiveManifest.App
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone
    private let hooks: Hooks

    /// - Parameters:
    ///   - appVersion, appBuild: the exporting app's, for the manifest.
    ///   - timeZone: the one the app shows dates in, for the folder names.
    public init(
        appVersion: String, appBuild: String, now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current, hooks: Hooks = Hooks()
    ) {
        self.app = ArchiveManifest.App(version: appVersion, build: appBuild)
        self.now = now
        self.timeZone = timeZone
        self.hooks = hooks
    }

    /// Exports the store into a new folder inside `folder`, off the caller's actor. Throws the error that stopped it,
    /// or `CancellationError`; either way the folder it created is gone.
    @concurrent
    public func export(
        from container: ModelContainer, into folder: URL,
        progress: @escaping @Sendable (ArchiveExportProgress) -> Void = { _ in }
    ) async throws -> ArchiveExportReport {
        let exportedAt = now()
        let name = ArchiveFormat.folderName(exportedAt: exportedAt, timeZone: timeZone)
        let partial: URL
        do {
            partial = try Self.createPartialFolder(in: folder, name: name)
        } catch {
            Log.archive.error("Archive export could not create its folder: \(Log.code(of: error), privacy: .public)")
            throw error
        }
        do {
            var report = try await writeContents(
                from: container, into: partial, exportedAt: exportedAt, progress: progress)
            try Task.checkCancellation()
            report.folder = try Self.moveIntoPlace(
                partial, in: folder, name: name, exclusiveRenameUnsupported: hooks.exclusiveRenameUnsupported)
            Log.archive.notice(
                """
                Archive export: documents \(report.documents, privacy: .public), trash \(report.trashed, privacy: .public), \
                gone \(report.gone, privacy: .public), without PDF \(report.withoutPDF.count, privacy: .public), \
                without text \(report.withoutText.count, privacy: .public), tags \(report.tags, privacy: .public), \
                correspondents \(report.correspondents, privacy: .public), types \(report.documentTypes, privacy: .public), \
                views \(report.savedViews, privacy: .public); \(report.folder.path, privacy: .private)
                """)
            return report
        } catch {
            if error is CancellationError {
                Log.archive.notice("Archive export cancelled")
            } else {
                Log.archive.error("Archive export failed: \(Log.code(of: error), privacy: .public)")
            }
            Self.remove(partial)
            throw error
        }
    }

    // MARK: - The steps

    private func writeContents(
        from container: ModelContainer, into partial: URL, exportedAt: Date,
        progress: @Sendable (ArchiveExportProgress) -> Void
    ) async throws -> ArchiveExportReport {
        let write = hooks.write ?? { data, url in try data.write(to: url, options: .withoutOverwriting) }
        var report = ArchiveExportReport(folder: partial)
        for subfolder in [ArchiveFormat.documentsFolder, ArchiveFormat.trashFolder] {
            try Self.coordinatedWrite(at: partial.appending(path: subfolder, directoryHint: .isDirectory)) {
                try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false)
            }
        }
        let plan = try autoreleasepool { try Self.plan(in: container) }
        var taken = Taken()
        var done = 0
        progress(ArchiveExportProgress(done: 0, total: plan.documents.count))
        for instanceID in plan.documents {
            try Task.checkCancellation()
            hooks.beforeDocument?(instanceID)
            let outcome = try autoreleasepool {
                try Self.writeDocument(
                    instanceID, assigned: plan.assigned[instanceID] ?? [:], from: container, into: partial,
                    timeZone: timeZone, taken: &taken, write: write, documentRead: hooks.documentRead)
            }
            switch outcome {
            case .gone:
                report.gone += 1
            case .written(let isInTrash, let path, let withoutPDF, let withoutText):
                if isInTrash { report.trashed += 1 } else { report.documents += 1 }
                if let withoutPDF {
                    report.withoutPDF.append(.init(instanceID: instanceID, path: path, reason: withoutPDF))
                }
                if withoutText {
                    report.withoutText.append(.init(instanceID: instanceID, path: path, reason: .noRecord))
                }
            }
            done += 1
            progress(ArchiveExportProgress(done: done, total: plan.documents.count))
            await Task.yield()
        }
        try Task.checkCancellation()
        try autoreleasepool { try Self.writeMetadata(from: container, into: partial, report: &report, write: write) }
        try Self.coordinatedWrite(at: partial.appending(path: ArchiveFormat.readmeFile)) {
            try write(Data((ArchiveFormat.readme + "\n").utf8), $0)
        }
        let manifest = ArchiveManifest(
            exportedAt: exportedAt, app: app,
            counts: .init(
                documents: report.documents, trash: report.trashed, tags: report.tags,
                correspondents: report.correspondents, documentTypes: report.documentTypes,
                savedViews: report.savedViews))
        let manifestData = try ArchiveFormat.encoder().encode(manifest)
        try Self.coordinatedWrite(at: partial.appending(path: ArchiveFormat.manifestFile)) {
            try write(manifestData, $0)
        }
        return report
    }

    struct Plan {
        /// One `instanceID` per document, in keeper order (`createdAt`, then `instanceID`).
        var documents: [UUID] = []
        /// The unlinked record the repair's assignment gives a document, by kind (`.file`, `.text`).
        var assigned: [UUID: [BlobKind: UUID]] = [:]
    }

    /// The documents' `instanceID`s and the repair's assignment of unlinked files and texts, from one fresh context.
    /// Only `Document` rows and unlinked file and text rows are read (`!= nil` reads a link from the document row).
    static func plan(in container: ModelContainer) throws -> Plan {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var documents: [DocumentSnapshot] = []
        for document in DocumentCopies.picks(try context.fetch(FetchDescriptor<Document>())) {
            var linked: Set<BlobKind> = []
            if document.file != nil { linked.insert(.file) }
            if document.text != nil { linked.insert(.text) }
            documents.append(
                DocumentSnapshot(
                    instanceID: document.instanceID, id: document.id, createdAt: document.createdAt,
                    modifiedAt: document.modifiedAt, linkedBlobs: linked))
        }
        let files = oldestPerInstance(
            try context.fetch(FetchDescriptor<DocumentFile>(predicate: #Predicate { $0.document == nil })),
            instanceID: \.instanceID, createdAt: \.createdAt
        ).map {
            BlobSnapshot(kind: .file, instanceID: $0.instanceID, createdAt: $0.createdAt, documentID: $0.documentID)
        }
        let texts = oldestPerInstance(
            try context.fetch(FetchDescriptor<DocumentText>(predicate: #Predicate { $0.document == nil })),
            instanceID: \.instanceID, createdAt: \.createdAt
        ).map {
            BlobSnapshot(kind: .text, instanceID: $0.instanceID, createdAt: $0.createdAt, documentID: $0.documentID)
        }
        var plan = Plan(documents: RepairPlanner.keeperOrder(documents).map(\.instanceID))
        for (kind, blobs) in [(BlobKind.file, files), (.text, texts)] {
            let relinks = RepairPlanner.relinkBlobs(in: RepairSnapshot(documents: documents, blobs: blobs))
            for case .relink(let blob, let document) in relinks.operations {
                plan.assigned[document, default: [:]][kind] = blob
            }
        }
        return plan
    }

    /// The folder names taken so far, folded (`ArchiveFolderNames.folded`), per folder.
    struct Taken {
        var documents: Set<String> = []
        var trash: Set<String> = []
    }

    enum Outcome {
        case gone
        case written(isInTrash: Bool, path: String, withoutPDF: ArchiveExportReport.MissingReason?, withoutText: Bool)
    }

    /// One document in a fresh context: its pick, its file and text (linked, else assigned, else another copy's, in
    /// pick order), written into its own folder. Synchronous: nothing is awaited between the read and the write.
    static func writeDocument(
        _ instanceID: UUID, assigned: [BlobKind: UUID], from container: ModelContainer, into partial: URL,
        timeZone: TimeZone, taken: inout Taken, write: (Data, URL) throws -> Void,
        documentRead: (@Sendable (Document, ModelContext) throws -> Void)? = nil
    ) throws -> Outcome {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        // The accepted window: a delete another context saves between the fetch below and the fault of `file` and
        // `text` (and their data) is not caught as `.gone`; the reads are short, nothing is awaited between them,
        // and part 2 (pklnx/dokumentum-legacy#270) handles it if it shows up.
        var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instanceID })
        descriptor.relationshipKeyPathsForPrefetching = [\.correspondent, \.documentType, \.tags]
        let copies = DocumentCopies.ordered(try context.fetch(descriptor))
        guard let document = copies.first else { return .gone }
        try documentRead?(document, context)

        let file =
            try document.file ?? assigned[.file].flatMap { try unlinkedFile($0, in: context) }
            ?? copies.dropFirst().lazy.compactMap(\.file).first
        let text =
            try document.text ?? assigned[.text].flatMap { try unlinkedText($0, in: context) }
            ?? copies.dropFirst().lazy.compactMap(\.text).first
        let pdfData = file?.pdfData
        let record = documentRecord(document, file: file, text: text, pdfData: pdfData)

        let isInTrash = document.deletedAt != nil
        func folderName(_ taken: inout Set<String>) -> String {
            ArchiveFolderNames.name(
                documentDate: document.documentDate, title: document.title,
                originalFileName: document.originalFileName, instanceID: document.instanceID, timeZone: timeZone,
                taken: &taken)
        }
        let name = isInTrash ? folderName(&taken.trash) : folderName(&taken.documents)
        let subfolder = isInTrash ? ArchiveFormat.trashFolder : ArchiveFormat.documentsFolder
        let json = try ArchiveFormat.encoder().encode(record)
        let extractedText = text?.extractedText ?? ""
        try coordinatedWrite(at: partial.appending(path: subfolder).appending(path: name, directoryHint: .isDirectory))
        { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            if let pdfData { try write(pdfData, folder.appending(path: ArchiveFormat.pdfFile)) }
            try write(json, folder.appending(path: ArchiveFormat.documentFile))
            if !extractedText.isEmpty {
                try write(Data(extractedText.utf8), folder.appending(path: ArchiveFormat.textFile))
            }
        }
        return .written(
            isInTrash: isInTrash, path: "\(subfolder)/\(name)",
            withoutPDF: file == nil ? .noRecord : pdfData == nil ? .noData : nil, withoutText: text == nil)
    }

    /// Shared by export and fingerprinting. Blob selection belongs to the caller.
    static func documentRecord(
        _ document: Document, file: DocumentFile?, text: DocumentText?, pdfData: Data?
    ) -> ArchiveDocumentRecord {
        let tagIDs = Set((document.tags ?? []).map(\.instanceID))
        return ArchiveDocumentRecord(
            id: document.id, instanceID: document.instanceID, title: document.title, createdAt: document.createdAt,
            modifiedAt: document.modifiedAt, documentDate: document.documentDate, isInbox: document.isInbox,
            pageCount: document.pageCount, fileSize: document.fileSize, textSourceRaw: document.textSourceRaw,
            processingStateRaw: document.processingStateRaw, contentHash: document.contentHash,
            originalFileName: document.originalFileName, sourceRaw: document.sourceRaw, deletedAt: document.deletedAt,
            deadlineDay: document.deadlineDay, deadlineLabel: document.deadlineLabel,
            deadlineSetAt: document.deadlineSetAt, deadlineDoneAt: document.deadlineDoneAt,
            deadlineDismissedDay: document.deadlineDismissedDay, notes: document.notes,
            isFavorite: document.isFavorite,
            archiveSerialNumber: ArchiveDocumentRecord.archiveSerialNumber(stored: document.archiveSerialNumber),
            correspondent: document.correspondent?.instanceID, documentType: document.documentType?.instanceID,
            tags: tagIDs.sorted { $0.uuidString < $1.uuidString },
            file: file.map { ArchiveBlobRecord(id: $0.id, instanceID: $0.instanceID, createdAt: $0.createdAt) },
            text: text.map { ArchiveBlobRecord(id: $0.id, instanceID: $0.instanceID, createdAt: $0.createdAt) },
            pdfSHA256: pdfData.map(ContentHash.sha256), pdfByteCount: pdfData?.count)
    }

    private static func unlinkedFile(_ instanceID: UUID, in context: ModelContext) throws -> DocumentFile? {
        oldestPerInstance(
            try context.fetch(
                FetchDescriptor<DocumentFile>(
                    predicate: #Predicate { $0.document == nil && $0.instanceID == instanceID })),
            instanceID: \.instanceID, createdAt: \.createdAt
        ).first
    }

    private static func unlinkedText(_ instanceID: UUID, in context: ModelContext) throws -> DocumentText? {
        oldestPerInstance(
            try context.fetch(
                FetchDescriptor<DocumentText>(
                    predicate: #Predicate { $0.document == nil && $0.instanceID == instanceID })),
            instanceID: \.instanceID, createdAt: \.createdAt
        ).first
    }

    /// Every tag, correspondent, document type and saved view of the store, tombstones included, one per
    /// `instanceID`, in keeper order: of tags, correspondents and types the pick (`MetadataCopies.picks`, pklnx/dokumentum-legacy#331), the
    /// copy every reader shows, so both orders of a fetch give the same bytes; of saved views the oldest copy (not
    /// picked yet).
    static func writeMetadata(
        from container: ModelContainer, into partial: URL, report: inout ArchiveExportReport,
        write: (Data, URL) throws -> Void
    ) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var tagDescriptor = FetchDescriptor<Tag>()
        tagDescriptor.relationshipKeyPathsForPrefetching = [\.parent]
        let tags = keeperOrdered(
            MetadataCopies.picks(try context.fetch(tagDescriptor)), instanceID: \.instanceID, createdAt: \.createdAt
        ).map {
            ArchiveTagRecord(
                id: $0.id, instanceID: $0.instanceID, name: $0.name, colorHex: $0.colorHex, createdAt: $0.createdAt,
                mergedIntoID: $0.mergedIntoID, mergedAt: $0.mergedAt, matchModeRaw: $0.matchModeRaw,
                matchPattern: $0.matchPattern, parent: $0.parent?.instanceID)
        }
        let correspondents = keeperOrdered(
            MetadataCopies.picks(try context.fetch(FetchDescriptor<Correspondent>())), instanceID: \.instanceID,
            createdAt: \.createdAt
        ).map {
            ArchiveMetadataRecord(
                id: $0.id, instanceID: $0.instanceID, name: $0.name, createdAt: $0.createdAt,
                mergedIntoID: $0.mergedIntoID, mergedAt: $0.mergedAt, matchModeRaw: $0.matchModeRaw,
                matchPattern: $0.matchPattern)
        }
        let documentTypes = keeperOrdered(
            MetadataCopies.picks(try context.fetch(FetchDescriptor<DocumentType>())), instanceID: \.instanceID,
            createdAt: \.createdAt
        ).map {
            ArchiveMetadataRecord(
                id: $0.id, instanceID: $0.instanceID, name: $0.name, createdAt: $0.createdAt,
                mergedIntoID: $0.mergedIntoID, mergedAt: $0.mergedAt, matchModeRaw: $0.matchModeRaw,
                matchPattern: $0.matchPattern)
        }
        let savedViews = keeperOrdered(
            oldestPerInstance(
                try context.fetch(FetchDescriptor<SavedView>()), instanceID: \.instanceID, createdAt: \.createdAt),
            instanceID: \.instanceID, createdAt: \.createdAt
        ).map {
            ArchiveSavedViewRecord(
                id: $0.id, instanceID: $0.instanceID, createdAt: $0.createdAt, name: $0.name, sortOrder: $0.sortOrder,
                filter: $0.filter)
        }
        let encoder = ArchiveFormat.encoder()
        let files: [(String, Data)] = [
            (ArchiveFormat.tagsFile, try encoder.encode(tags)),
            (ArchiveFormat.correspondentsFile, try encoder.encode(correspondents)),
            (ArchiveFormat.documentTypesFile, try encoder.encode(documentTypes)),
            (ArchiveFormat.savedViewsFile, try encoder.encode(savedViews)),
        ]
        for (name, data) in files {
            try coordinatedWrite(at: partial.appending(path: name)) { try write(data, $0) }
        }
        report.tags = tags.count
        report.correspondents = correspondents.count
        report.documentTypes = documentTypes.count
        report.savedViews = savedViews.count
    }

    /// Of records sharing an `instanceID`, the one with the oldest `createdAt`; on a tie the first given. In the order
    /// given.
    static func oldestPerInstance<Record>(
        _ records: [Record], instanceID: (Record) -> UUID, createdAt: (Record) -> Date
    ) -> [Record] {
        var kept: [UUID: (offset: Int, record: Record)] = [:]
        for (offset, record) in records.enumerated() {
            let key = instanceID(record)
            if let current = kept[key], createdAt(current.record) <= createdAt(record) { continue }
            kept[key] = (offset, record)
        }
        return kept.values.sorted { $0.offset < $1.offset }.map(\.record)
    }

    /// Oldest `createdAt` first, then the smallest `instanceID.uuidString` (`RepairPlanner.keeperOrder`).
    static func keeperOrdered<Record>(
        _ records: [Record], instanceID: (Record) -> UUID, createdAt: (Record) -> Date
    ) -> [Record] {
        records.sorted {
            createdAt($0) != createdAt($1)
                ? createdAt($0) < createdAt($1) : instanceID($0).uuidString < instanceID($1).uuidString
        }
    }

    // MARK: - Files

    /// `<name>.partial` in `folder`, created here: an existing one is never reused (` 2`, ` 3`, … instead).
    static func createPartialFolder(in folder: URL, name: String) throws -> URL {
        for attempt in 1...maximumNameAttempts {
            let url = folder.appending(
                path: candidate(name, attempt) + ArchiveFormat.partialSuffix, directoryHint: .isDirectory)
            do {
                try coordinatedWrite(at: url) {
                    try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false)
                }
                return url
            } catch  where isExists(error) {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Renames `partial` to `<name>`, ` 2`, ` 3`, …: the first that does not exist, never replacing one.
    static func moveIntoPlace(
        _ partial: URL, in folder: URL, name: String, exclusiveRenameUnsupported: Bool
    ) throws -> URL {
        for attempt in 1...maximumNameAttempts {
            let target = folder.appending(path: candidate(name, attempt), directoryHint: .isDirectory)
            if try coordinatedMove(partial, to: target, exclusiveRenameUnsupported: exclusiveRenameUnsupported) {
                return target
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    static func candidate(_ name: String, _ attempt: Int) -> String {
        attempt == 1 ? name : "\(name) \(attempt)"
    }

    /// `true` when moved; `false` when `target` exists.
    private static func coordinatedMove(_ source: URL, to target: URL, exclusiveRenameUnsupported: Bool) throws -> Bool
    {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<Bool, any Error> = .success(false)
        coordinator.coordinate(
            writingItemAt: source, options: .forMoving, writingItemAt: target, options: [], error: &coordinationError
        ) { from, to in
            result = Result {
                try renameExclusively(from, to: to, exclusiveRenameUnsupported: exclusiveRenameUnsupported)
            }
            if case .success(true) = result { coordinator.item(at: from, didMoveTo: to) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    /// `rename` that never replaces: `RENAME_EXCL`, or on a volume that answers `ENOTSUP` (SMB, exFAT can) a check of
    /// the name and then `moveItem`, which fails on an existing target. `false` when the target exists.
    private static func renameExclusively(_ source: URL, to target: URL, exclusiveRenameUnsupported: Bool) throws
        -> Bool
    {
        if !exclusiveRenameUnsupported {
            let failure: Int32 = source.withUnsafeFileSystemRepresentation { from in
                target.withUnsafeFileSystemRepresentation { to in
                    guard let from, let to else { return EINVAL }
                    return renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                }
            }
            switch failure {
            case 0: return true
            case EEXIST: return false
            case ENOTSUP: break
            default: throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
            }
        }
        guard !FileManager.default.fileExists(atPath: target.path) else { return false }
        do {
            try FileManager.default.moveItem(at: source, to: target)
            return true
        } catch  where isExists(error) {
            return false
        }
    }

    /// Runs `body` with the coordinated URL of a write at `url`; throws the coordinator's error or the body's.
    static func coordinatedWrite(at url: URL, _ body: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var result: Result<Void, any Error> = .success(())
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: &coordinationError) {
            coordinated in
            result = Result { try body(coordinated) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }

    /// Removes the folder this export created, and nothing else; a failure is logged.
    static func remove(_ url: URL) {
        do {
            var coordinationError: NSError?
            var result: Result<Void, any Error> = .success(())
            NSFileCoordinator(filePresenter: nil).coordinate(
                writingItemAt: url, options: .forDeleting, error: &coordinationError
            ) { coordinated in result = Result { try FileManager.default.removeItem(at: coordinated) } }
            if let coordinationError { throw coordinationError }
            try result.get()
        } catch {
            Log.archive.error(
                """
                Archive export could not remove its partial folder: \(Log.code(of: error), privacy: .public); \
                \(url.path, privacy: .private)
                """)
        }
    }

    static func isExists(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteFileExists.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(EEXIST) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EEXIST)
        }
        return false
    }
}
