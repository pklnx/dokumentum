import Foundation

// The records of the archive folder format 1.0 (`ArchiveFormat`; `docs/development/archive-format.md`). Every stored
// value is written unchanged, in its stored form: the frozen enums as their raw strings, `deadlineDay` as its stored
// string, a saved view's `filter` verbatim. JSON keys are the model's property names. Every record carries `id` and
// `instanceID`; a relationship names its target's `instanceID`, and `mergedIntoID` names the target's `id`, as the
// store holds them. Each record writes every key, an absent optional as `null`; a reader ignores keys it does not know.

/// `manifest.json`: what the folder is. Written last, so a folder without it is incomplete.
public struct ArchiveManifest: Codable, Sendable, Equatable {
    /// The exporting app's version and build.
    public struct App: Codable, Sendable, Equatable {
        public var version: String
        public var build: String

        public init(version: String, build: String) {
            self.version = version
            self.build = build
        }
    }

    /// The records in the folder.
    public struct Counts: Codable, Sendable, Equatable {
        /// Folders in `documents/`.
        public var documents: Int
        /// Folders in `trash/`.
        public var trash: Int
        public var tags: Int
        public var correspondents: Int
        public var documentTypes: Int
        public var savedViews: Int

        public init(documents: Int, trash: Int, tags: Int, correspondents: Int, documentTypes: Int, savedViews: Int) {
            self.documents = documents
            self.trash = trash
            self.tags = tags
            self.correspondents = correspondents
            self.documentTypes = documentTypes
            self.savedViews = savedViews
        }
    }

    /// `ArchiveFormat.name`.
    public var format: String
    /// `ArchiveFormat.version`.
    public var version: String
    public var exportedAt: Date
    public var app: App
    public var counts: Counts
    /// `true` in every manifest an export writes.
    public var complete: Bool

    public init(exportedAt: Date, app: App, counts: Counts) {
        self.format = ArchiveFormat.name
        self.version = ArchiveFormat.version
        self.exportedAt = exportedAt
        self.app = app
        self.counts = counts
        self.complete = true
    }
}

/// The identity of a document's `DocumentFile` or `DocumentText` record, in `document.json`'s `file` and `text`. The
/// bytes are `document.pdf` and `text.txt`; the record's `documentID` is not written (the folder is the link).
public struct ArchiveBlobRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var instanceID: UUID
    public var createdAt: Date

    public init(id: UUID, instanceID: UUID, createdAt: Date) {
        self.id = id
        self.instanceID = instanceID
        self.createdAt = createdAt
    }
}

/// `document.json`: one document, every stored field but the device-local ones (`ArchiveFormat.propertiesNotInJSON`).
public struct ArchiveDocumentRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var instanceID: UUID
    public var title: String
    public var createdAt: Date
    public var modifiedAt: Date
    public var documentDate: Date
    public var isInbox: Bool
    public var pageCount: Int
    public var fileSize: Int
    public var textSourceRaw: String
    public var processingStateRaw: String
    /// SHA-256 of the original imported bytes, not of `document.pdf` (a text layer replaces the PDF).
    public var contentHash: String
    public var originalFileName: String
    public var sourceRaw: String
    /// Set while the document is in the Trash; such a document is in `trash/`.
    public var deletedAt: Date?
    public var deadlineDay: String
    public var deadlineLabel: String
    public var deadlineSetAt: Date?
    public var deadlineDoneAt: Date?
    public var deadlineDismissedDay: String
    public var notes: String
    public var isFavorite: Bool
    /// The stored number; `0` (none) is written as `null`, every other value as it is, also outside 1…999,999.
    public var archiveSerialNumber: Int?
    /// The correspondent's `instanceID`.
    public var correspondent: UUID?
    /// The document type's `instanceID`.
    public var documentType: UUID?
    /// The tags' `instanceID`s, sorted.
    public var tags: [UUID]
    /// The file record the PDF comes from; `nil` when the document is written without one.
    public var file: ArchiveBlobRecord?
    /// The text record `text.txt` comes from; `nil` when the document is written without one.
    public var text: ArchiveBlobRecord?
    /// SHA-256 of `document.pdf` as written, 64 lowercase hex characters; `nil` without `document.pdf`.
    public var pdfSHA256: String?
    /// The size of `document.pdf` in bytes; `nil` without `document.pdf`.
    public var pdfByteCount: Int?

    public init(
        id: UUID, instanceID: UUID, title: String, createdAt: Date, modifiedAt: Date, documentDate: Date,
        isInbox: Bool, pageCount: Int, fileSize: Int, textSourceRaw: String, processingStateRaw: String,
        contentHash: String, originalFileName: String, sourceRaw: String, deletedAt: Date?, deadlineDay: String,
        deadlineLabel: String, deadlineSetAt: Date?, deadlineDoneAt: Date?, deadlineDismissedDay: String,
        notes: String, isFavorite: Bool, archiveSerialNumber: Int?, correspondent: UUID?, documentType: UUID?,
        tags: [UUID], file: ArchiveBlobRecord?, text: ArchiveBlobRecord?, pdfSHA256: String?, pdfByteCount: Int?
    ) {
        self.id = id
        self.instanceID = instanceID
        self.title = title
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.documentDate = documentDate
        self.isInbox = isInbox
        self.pageCount = pageCount
        self.fileSize = fileSize
        self.textSourceRaw = textSourceRaw
        self.processingStateRaw = processingStateRaw
        self.contentHash = contentHash
        self.originalFileName = originalFileName
        self.sourceRaw = sourceRaw
        self.deletedAt = deletedAt
        self.deadlineDay = deadlineDay
        self.deadlineLabel = deadlineLabel
        self.deadlineSetAt = deadlineSetAt
        self.deadlineDoneAt = deadlineDoneAt
        self.deadlineDismissedDay = deadlineDismissedDay
        self.notes = notes
        self.isFavorite = isFavorite
        self.archiveSerialNumber = archiveSerialNumber
        self.correspondent = correspondent
        self.documentType = documentType
        self.tags = tags
        self.file = file
        self.text = text
        self.pdfSHA256 = pdfSHA256
        self.pdfByteCount = pdfByteCount
    }

    /// The stored serial number as the archive writes it: `0` is `nil`.
    public static func archiveSerialNumber(stored: Int) -> Int? {
        stored == SerialNumber.noneStoredValue ? nil : stored
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(instanceID, forKey: .instanceID)
        try container.encode(title, forKey: .title)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(modifiedAt, forKey: .modifiedAt)
        try container.encode(documentDate, forKey: .documentDate)
        try container.encode(isInbox, forKey: .isInbox)
        try container.encode(pageCount, forKey: .pageCount)
        try container.encode(fileSize, forKey: .fileSize)
        try container.encode(textSourceRaw, forKey: .textSourceRaw)
        try container.encode(processingStateRaw, forKey: .processingStateRaw)
        try container.encode(contentHash, forKey: .contentHash)
        try container.encode(originalFileName, forKey: .originalFileName)
        try container.encode(sourceRaw, forKey: .sourceRaw)
        try container.encode(deletedAt, forKey: .deletedAt)
        try container.encode(deadlineDay, forKey: .deadlineDay)
        try container.encode(deadlineLabel, forKey: .deadlineLabel)
        try container.encode(deadlineSetAt, forKey: .deadlineSetAt)
        try container.encode(deadlineDoneAt, forKey: .deadlineDoneAt)
        try container.encode(deadlineDismissedDay, forKey: .deadlineDismissedDay)
        try container.encode(notes, forKey: .notes)
        try container.encode(isFavorite, forKey: .isFavorite)
        try container.encode(archiveSerialNumber, forKey: .archiveSerialNumber)
        try container.encode(correspondent, forKey: .correspondent)
        try container.encode(documentType, forKey: .documentType)
        try container.encode(tags, forKey: .tags)
        try container.encode(file, forKey: .file)
        try container.encode(text, forKey: .text)
        try container.encode(pdfSHA256, forKey: .pdfSHA256)
        try container.encode(pdfByteCount, forKey: .pdfByteCount)
    }
}

/// An entry of `tags.json`, tombstones included.
public struct ArchiveTagRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var instanceID: UUID
    public var name: String
    public var colorHex: String
    public var createdAt: Date
    /// The `id` of the record this one was merged into: set means tombstone (`ArchiveFolder.chainEnd(of:)`).
    public var mergedIntoID: UUID?
    public var mergedAt: Date?
    public var matchModeRaw: String
    public var matchPattern: String
    /// The parent tag's `instanceID`.
    public var parent: UUID?

    public init(
        id: UUID, instanceID: UUID, name: String, colorHex: String, createdAt: Date, mergedIntoID: UUID?,
        mergedAt: Date?, matchModeRaw: String, matchPattern: String, parent: UUID?
    ) {
        self.id = id
        self.instanceID = instanceID
        self.name = name
        self.colorHex = colorHex
        self.createdAt = createdAt
        self.mergedIntoID = mergedIntoID
        self.mergedAt = mergedAt
        self.matchModeRaw = matchModeRaw
        self.matchPattern = matchPattern
        self.parent = parent
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(instanceID, forKey: .instanceID)
        try container.encode(name, forKey: .name)
        try container.encode(colorHex, forKey: .colorHex)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(mergedIntoID, forKey: .mergedIntoID)
        try container.encode(mergedAt, forKey: .mergedAt)
        try container.encode(matchModeRaw, forKey: .matchModeRaw)
        try container.encode(matchPattern, forKey: .matchPattern)
        try container.encode(parent, forKey: .parent)
    }
}

/// An entry of `correspondents.json` or `document-types.json`, tombstones included.
public struct ArchiveMetadataRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var instanceID: UUID
    public var name: String
    public var createdAt: Date
    /// The `id` of the record this one was merged into: set means tombstone.
    public var mergedIntoID: UUID?
    public var mergedAt: Date?
    public var matchModeRaw: String
    public var matchPattern: String

    public init(
        id: UUID, instanceID: UUID, name: String, createdAt: Date, mergedIntoID: UUID?, mergedAt: Date?,
        matchModeRaw: String, matchPattern: String
    ) {
        self.id = id
        self.instanceID = instanceID
        self.name = name
        self.createdAt = createdAt
        self.mergedIntoID = mergedIntoID
        self.mergedAt = mergedAt
        self.matchModeRaw = matchModeRaw
        self.matchPattern = matchPattern
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(instanceID, forKey: .instanceID)
        try container.encode(name, forKey: .name)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(mergedIntoID, forKey: .mergedIntoID)
        try container.encode(mergedAt, forKey: .mergedAt)
        try container.encode(matchModeRaw, forKey: .matchModeRaw)
        try container.encode(matchPattern, forKey: .matchPattern)
    }
}

/// An entry of `saved-views.json`; `filter` verbatim.
public struct ArchiveSavedViewRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var instanceID: UUID
    public var createdAt: Date
    public var name: String
    public var sortOrder: Int
    public var filter: String

    public init(id: UUID, instanceID: UUID, createdAt: Date, name: String, sortOrder: Int, filter: String) {
        self.id = id
        self.instanceID = instanceID
        self.createdAt = createdAt
        self.name = name
        self.sortOrder = sortOrder
        self.filter = filter
    }
}
