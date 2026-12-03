import Foundation

/// An archive folder read back (format 1.x, `ArchiveFormat`): the records of every file, with the references it
/// cannot resolve reported instead of refused. The import is `ArchiveImportPlan` (pklnx/dokumentum-legacy#268; the dedupe by `id` is #32);
/// this reader only reads.
///
/// **What is refused** (`ReadError`): a folder named `….partial`, one without `manifest.json` or whose manifest is
/// not `complete: true` (an export that was stopped); a manifest of another format; a major version other than 1
/// (`newerVersion` for a higher one); a JSON file that does not decode.
///
/// **What is tolerated and reported** (`unresolved`): a document's correspondent, document type or tag, or a tag's
/// parent, whose `instanceID` no record of the folder has; and a tombstone whose `mergedIntoID` chain ends at an `id`
/// no record of its kind has. An export writes every record of the store, tombstones included, so a folder an export
/// wrote reports none unless the store itself held such a reference.
public struct ArchiveFolder: Sendable {
    /// One document folder.
    public struct Document: Sendable, Equatable {
        /// The folder's name in `documents/` or `trash/`.
        public var folderName: String
        /// In `trash/`.
        public var isInTrash: Bool
        public var record: ArchiveDocumentRecord
        /// `document.pdf`, when the folder has one.
        public var pdf: URL?
        /// `text.txt`, when the folder has one (only a text that is not empty is written).
        public var text: URL?

        public init(folderName: String, isInTrash: Bool, record: ArchiveDocumentRecord, pdf: URL?, text: URL?) {
            self.folderName = folderName
            self.isInTrash = isInTrash
            self.record = record
            self.pdf = pdf
            self.text = text
        }

        /// The folder's path in the archive, `documents/<name>` or `trash/<name>`.
        public var path: String {
            "\(isInTrash ? ArchiveFormat.trashFolder : ArchiveFormat.documentsFolder)/\(folderName)"
        }
    }

    /// A reference the folder cannot resolve. Records are named by their `instanceID`.
    public enum Reference: Hashable, Sendable {
        case correspondent(document: UUID, target: UUID)
        case documentType(document: UUID, target: UUID)
        case tag(document: UUID, target: UUID)
        case parent(tag: UUID, target: UUID)
        /// The last tombstone of a chain names an `id` (`targetID`) that no record of its kind has.
        case mergedInto(kind: MetadataKind, tombstone: UUID, targetID: UUID)
    }

    public enum ReadError: Error, Equatable {
        /// No archive of this format: the manifest's `format` or `version` is not one.
        case notAnArchive
        /// A `….partial` folder, no manifest, or a manifest that is not `complete: true`.
        case incomplete
        /// A higher major version than this build reads.
        case newerVersion(String)
        /// A file of the folder (its path in the folder) does not decode.
        case unreadable(String)
    }

    public let url: URL
    public let manifest: ArchiveManifest
    /// `documents/` and then `trash/`, each by folder name.
    public let documents: [Document]
    public let tags: [ArchiveTagRecord]
    public let correspondents: [ArchiveMetadataRecord]
    public let documentTypes: [ArchiveMetadataRecord]
    public let savedViews: [ArchiveSavedViewRecord]
    public let unresolved: [Reference]
    private let chains: MetadataChains

    /// Reads the folder at `url`.
    public static func read(at url: URL) throws -> ArchiveFolder {
        guard !url.lastPathComponent.hasSuffix(ArchiveFormat.partialSuffix) else { throw ReadError.incomplete }
        let manifestURL = url.appending(path: ArchiveFormat.manifestFile)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { throw ReadError.incomplete }
        let manifestData = try data(at: manifestURL, name: ArchiveFormat.manifestFile)
        guard let header = try? JSONDecoder().decode(Header.self, from: manifestData),
            header.format == ArchiveFormat.name, let version = header.version,
            let major = version.split(separator: ".", omittingEmptySubsequences: false).first.flatMap({ Int($0) }),
            major >= 1
        else { throw ReadError.notAnArchive }
        guard major == ArchiveFormat.majorVersion else { throw ReadError.newerVersion(version) }
        guard header.complete == true else { throw ReadError.incomplete }
        let manifest: ArchiveManifest = try decode(manifestData, name: ArchiveFormat.manifestFile)

        let tags: [ArchiveTagRecord] = try decodeFile(ArchiveFormat.tagsFile, in: url)
        let correspondents: [ArchiveMetadataRecord] = try decodeFile(ArchiveFormat.correspondentsFile, in: url)
        let documentTypes: [ArchiveMetadataRecord] = try decodeFile(ArchiveFormat.documentTypesFile, in: url)
        let savedViews: [ArchiveSavedViewRecord] = try decodeFile(ArchiveFormat.savedViewsFile, in: url)
        let documents =
            try readDocuments(in: url, folder: ArchiveFormat.documentsFolder, isInTrash: false)
            + readDocuments(in: url, folder: ArchiveFormat.trashFolder, isInTrash: true)

        let metadata =
            snapshots(tags) + snapshots(correspondents, kind: .correspondent)
            + snapshots(documentTypes, kind: .documentType)
        let chains = MetadataChains(RepairSnapshot(metadata: metadata))
        return ArchiveFolder(
            url: url, manifest: manifest, documents: documents, tags: tags, correspondents: correspondents,
            documentTypes: documentTypes, savedViews: savedViews,
            unresolved: unresolvedReferences(documents: documents, metadata: metadata, chains: chains),
            chains: chains)
    }

    /// Where the `mergedIntoID` chain of the tombstone `instanceID` ends, by the rule of `MetadataChains`: among the
    /// records of its kind that share the target `id` (the tombstone itself left out), the first live one in keeper
    /// order (`createdAt`, then `instanceID`), else the first tombstone; a chain that runs in a circle ends at the
    /// circle's keeper-order minimum; a missing end is `.missing`. `nil` for a live record or one not in the folder.
    public func chainEnd(of instanceID: UUID) -> RepairChainEnd? {
        chains.end(of: instanceID)
    }

    /// The folder's records of `kind` as the repair's snapshots, tombstones included, in the file's order: what the
    /// import's plan reads (`ArchiveImportPlan.metadata`).
    public func metadata(_ kind: MetadataKind) -> [MetadataSnapshot] {
        switch kind {
        case .tag: Self.snapshots(tags)
        case .correspondent: Self.snapshots(correspondents, kind: .correspondent)
        case .documentType: Self.snapshots(documentTypes, kind: .documentType)
        }
    }

    // MARK: Reading

    private struct Header: Decodable {
        var format: String?
        var version: String?
        var complete: Bool?
    }

    private static func data(at url: URL, name: String) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw ReadError.unreadable(name)
        }
    }

    private static func decode<T: Decodable>(_ data: Data, name: String) throws -> T {
        do {
            return try ArchiveFormat.decoder().decode(T.self, from: data)
        } catch {
            throw ReadError.unreadable(name)
        }
    }

    private static func decodeFile<T: Decodable>(_ name: String, in url: URL) throws -> T {
        try decode(data(at: url.appending(path: name), name: name), name: name)
    }

    private static func readDocuments(in url: URL, folder: String, isInTrash: Bool) throws -> [Document] {
        let parent = url.appending(path: folder, directoryHint: .isDirectory)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: parent.path) else { return [] }
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: parent.path).filter { !$0.hasPrefix(".") }.sorted()
        } catch {
            throw ReadError.unreadable(folder)
        }
        var documents: [Document] = []
        for name in names {
            let documentFolder = parent.appending(path: name, directoryHint: .isDirectory)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: documentFolder.path, isDirectory: &isDirectory), isDirectory.boolValue
            else { continue }
            let path = "\(folder)/\(name)/\(ArchiveFormat.documentFile)"
            let record: ArchiveDocumentRecord = try decode(
                data(at: documentFolder.appending(path: ArchiveFormat.documentFile), name: path), name: path)
            let pdf = documentFolder.appending(path: ArchiveFormat.pdfFile)
            let text = documentFolder.appending(path: ArchiveFormat.textFile)
            documents.append(
                Document(
                    folderName: name, isInTrash: isInTrash, record: record,
                    pdf: fileManager.fileExists(atPath: pdf.path) ? pdf : nil,
                    text: fileManager.fileExists(atPath: text.path) ? text : nil))
        }
        return documents
    }

    private static func snapshots(_ tags: [ArchiveTagRecord]) -> [MetadataSnapshot] {
        tags.map {
            MetadataSnapshot(
                kind: .tag, instanceID: $0.instanceID, id: $0.id, createdAt: $0.createdAt, mergedAt: $0.mergedAt,
                name: $0.name, parentInstanceID: $0.parent, mergedIntoID: $0.mergedIntoID)
        }
    }

    private static func snapshots(_ records: [ArchiveMetadataRecord], kind: MetadataKind) -> [MetadataSnapshot] {
        records.map {
            MetadataSnapshot(
                kind: kind, instanceID: $0.instanceID, id: $0.id, createdAt: $0.createdAt, mergedAt: $0.mergedAt,
                name: $0.name, mergedIntoID: $0.mergedIntoID)
        }
    }

    private static func unresolvedReferences(
        documents: [Document], metadata: [MetadataSnapshot], chains: MetadataChains
    ) -> [Reference] {
        func present(_ kind: MetadataKind) -> Set<UUID> {
            Set(metadata.filter { $0.kind == kind }.map(\.instanceID))
        }
        let (tags, correspondents, documentTypes) = (present(.tag), present(.correspondent), present(.documentType))
        var found: [Reference] = []
        for document in documents {
            let record = document.record
            if let target = record.correspondent, !correspondents.contains(target) {
                found.append(.correspondent(document: record.instanceID, target: target))
            }
            if let target = record.documentType, !documentTypes.contains(target) {
                found.append(.documentType(document: record.instanceID, target: target))
            }
            for target in record.tags where !tags.contains(target) {
                found.append(.tag(document: record.instanceID, target: target))
            }
        }
        for tag in RepairPlanner.keeperOrder(metadata.filter { $0.kind == .tag }) {
            if let target = tag.parentInstanceID, !tags.contains(target) {
                found.append(.parent(tag: tag.instanceID, target: target))
            }
        }
        var reported: Set<UUID> = []
        for record in RepairPlanner.keeperOrder(metadata) where !record.isLive {
            guard case .missing(let last)? = chains.end(of: record.instanceID), reported.insert(last).inserted,
                let lastRecord = metadata.first(where: { $0.instanceID == last }),
                let targetID = lastRecord.mergedIntoID
            else { continue }
            found.append(.mergedInto(kind: lastRecord.kind, tombstone: last, targetID: targetID))
        }
        return found
    }
}
