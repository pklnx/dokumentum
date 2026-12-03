import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

// The copies of pklnx/dokumentum-legacy#339 (part 1b-W of #32): rows of one `instanceID` with explicit tokens and dates, so a test knows which
// copy `CopyOrder.pick` names, and a site that reads the wrong one shows it.

/// The tokens of the copy tests, in `uuidString` order: `token(1)` is smaller than `token(2)`.
func copyToken(_ number: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!
}

/// One copy of a document. The defaults give a pending document with a file and an empty text, as the importer makes.
struct CopySpec {
    var title: String
    var token: UUID?
    var modifiedAt: Date = processingStart
    var createdAt: Date = processingStart
    var stateRaw = "pending"
    var device = ""
    var claimedAt: Date?
    var deletedAt: Date?
    var serialNumber = 0
    var contentHash = ""
    var textSource: TextSource = .none
    var file = true
    var text = true
    var thumbnail = false
    /// The thumbnail's bytes (`Data(count: 100)` by default); only read with `thumbnail`.
    var thumbnailData: Data?
    var pdf: Data?
    var documentDate: Date?
    var extractedText = ""
    var deadlineDay = ""

    init(
        _ title: String, token: UUID? = nil, modifiedAt: Date = processingStart, createdAt: Date = processingStart
    ) {
        self.title = title
        self.token = token
        self.modifiedAt = modifiedAt
        self.createdAt = createdAt
    }

    /// A copy with the explicit field changed, for a fixture's one-liners.
    func with(_ change: (inout CopySpec) -> Void) -> CopySpec {
        var copy = self
        change(&copy)
        return copy
    }
}

extension TestSupport {
    /// Inserts one row per spec, in the order of `specs` (the order a fetch returns them in), all with one `id` and one
    /// `instanceID`, each in a save of its own. Returns the `instanceID`.
    @discardableResult
    static func insertCopies(
        _ specs: [CopySpec], into container: ModelContainer, instanceID: UUID = UUID(), id: UUID = UUID()
    ) throws -> UUID {
        for spec in specs {
            let context = ModelContext(container)
            let document = Document(title: spec.title, createdAt: spec.createdAt)
            document.id = id
            document.instanceID = instanceID
            document.tiebreaker = spec.token
            document.modifiedAt = spec.modifiedAt
            if let date = spec.documentDate { document.documentDate = date }
            document.processingStateRaw = spec.stateRaw
            document.processingDeviceID = spec.device
            document.processingClaimedAt = spec.claimedAt
            document.deletedAt = spec.deletedAt
            document.archiveSerialNumber = spec.serialNumber
            document.contentHash = spec.contentHash
            document.deadlineDay = spec.deadlineDay
            document.textSource = spec.textSource
            context.insert(document)
            if spec.file {
                let record = DocumentFile(
                    documentID: id, pdfData: spec.pdf ?? TestPDF.make(pages: ["Page 1"]), createdAt: spec.createdAt)
                context.insert(record)
                document.file = record
            }
            if spec.text {
                let record = DocumentText(documentID: id, extractedText: spec.extractedText, createdAt: spec.createdAt)
                context.insert(record)
                document.text = record
            }
            if spec.thumbnail {
                let record = DocumentThumbnail(
                    documentID: id, imageData: spec.thumbnailData ?? Data(count: 100), createdAt: spec.createdAt)
                context.insert(record)
                document.thumbnail = record
            }
            try context.save()
        }
        return instanceID
    }

    /// The rows of `instanceID` by title, as values, read in a fresh context.
    static func rows(of instanceID: UUID, in container: ModelContainer) throws -> [String: CopyRow] {
        let context = ModelContext(container)
        let documents = try context.fetch(
            FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instanceID }))
        return Dictionary(uniqueKeysWithValues: documents.map { ($0.title, CopyRow($0)) })
    }

    /// Changes the row of `instanceID` with this title in a fresh context and saves.
    static func edit(
        _ title: String, of instanceID: UUID, in container: ModelContainer,
        _ change: (Document, ModelContext) throws -> Void
    ) throws {
        let context = ModelContext(container)
        let documents = try context.fetch(
            FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instanceID }))
        let document = try #require(documents.first { $0.title == title })
        try change(document, context)
        try context.save()
    }
}

/// What a copy test compares of one row.
struct CopyRow: Equatable {
    var title: String
    var modifiedAt: Date
    var createdAt: Date
    var deletedAt: Date?
    var stateRaw: String
    var deviceID: String
    var claimedAt: Date?
    var serialNumber: Int
    var correspondent: UUID?
    var documentDate: Date
    var isFavorite: Bool

    init(_ document: Document) {
        title = document.title
        modifiedAt = document.modifiedAt
        createdAt = document.createdAt
        deletedAt = document.deletedAt
        stateRaw = document.processingStateRaw
        deviceID = document.processingDeviceID
        claimedAt = document.processingClaimedAt
        serialNumber = document.archiveSerialNumber
        correspondent = document.correspondent?.instanceID
        documentDate = document.documentDate
        isFavorite = document.isFavorite
    }
}
