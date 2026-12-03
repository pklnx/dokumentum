import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import PDFKit
import SwiftData
import Testing

@testable import DokumentumCore

/// The backup export's content (pklnx/dokumentum-legacy#17, part 1; plan §1–§2 and "Tests (part 1)"). Expected values come from the model's
/// properties, read directly, and the files are read with `JSONSerialization` alone, never through the exporter's
/// record mapping or the Kit reader (B4). Dates are compared with the strings the format must write for the seeded
/// values, rounded down to the millisecond.
struct ArchiveExporterTests {
    typealias F = ArchiveExportFixtures

    // MARK: Seeds

    /// The seeded dates and the strings the format writes for them: sub-millisecond parts of 0.5 ms and more (rounded
    /// down, where rounding to the nearest goes up) and dates before 1970.
    static let dates: [Date: String] = [
        Date(timeIntervalSince1970: 1_600_000_000): "2020-09-13T12:26:40.000Z",
        Date(timeIntervalSince1970: 1_700_000_000.0007): "2023-11-14T22:13:20.000Z",
        Date(timeIntervalSince1970: 1_700_000_100.9996): "2023-11-14T22:15:00.999Z",
        Date(timeIntervalSince1970: -86_400.5007): "1969-12-30T23:59:59.499Z",
        Date(timeIntervalSince1970: 1_700_000_200.5): "2023-11-14T22:16:40.500Z",
        Date(timeIntervalSince1970: 1_700_000_300.0009): "2023-11-14T22:18:20.000Z",
        Date(timeIntervalSince1970: -1.0005): "1969-12-31T23:59:58.999Z",
        Date(timeIntervalSince1970: 1_700_000_400.75): "2023-11-14T22:20:00.750Z",
    ]
    static let plain = Date(timeIntervalSince1970: 1_600_000_000)
    static let created = Date(timeIntervalSince1970: 1_700_000_000.0007)
    static let modified = Date(timeIntervalSince1970: 1_700_000_100.9996)
    static let beforeEpoch = Date(timeIntervalSince1970: -86_400.5007)
    static let deleted = Date(timeIntervalSince1970: 1_700_000_200.5)
    static let setAt = Date(timeIntervalSince1970: 1_700_000_300.0009)
    static let doneAt = Date(timeIntervalSince1970: -1.0005)
    static let merged = Date(timeIntervalSince1970: 1_700_000_400.75)
    static let pdf = TestPDF.make(pages: ["Seite eins", "Seite zwei", "Seite drei"])

    /// Every field twice: once at its default (`plain*`), once at a distinct non-default value (`full*`). `plain` has
    /// no file and no text; `blank` has a file record without data and a text record with the default empty text.
    struct Seeds {
        var plain: Document
        var full: Document
        var blank: Document
        var plainTag: DokumentumCore.Tag
        var fullTag: DokumentumCore.Tag
        var plainCorrespondent: Correspondent
        var fullCorrespondent: Correspondent
        var plainType: DocumentType
        var fullType: DocumentType
        var plainView: SavedView
        var fullView: SavedView
    }

    static func seed(_ context: ModelContext) throws -> Seeds {
        let plain = Document(createdAt: Self.plain)
        let plainTag = DokumentumCore.Tag(name: "", createdAt: Self.plain)
        let plainCorrespondent = Correspondent(name: "", createdAt: Self.plain)
        let plainType = DocumentType(name: "", createdAt: Self.plain)
        let plainView = SavedView(name: "", filter: "", sortOrder: 0, createdAt: Self.plain)

        let fullTag = DokumentumCore.Tag(name: "Strom", createdAt: created)
        (fullTag.colorHex, fullTag.mergedIntoID, fullTag.mergedAt) = ("#FF0000", plainTag.id, merged)
        (fullTag.matchModeRaw, fullTag.matchPattern, fullTag.parent) = ("regex", #"Strom\s+\d+"#, plainTag)
        let fullCorrespondent = Correspondent(name: "Stadtwerke Musterstadt-Süd", createdAt: created)
        (fullCorrespondent.mergedIntoID, fullCorrespondent.mergedAt) = (plainCorrespondent.id, merged)
        (fullCorrespondent.matchModeRaw, fullCorrespondent.matchPattern) = ("exact", "Stadtwerke")
        let fullType = DocumentType(name: "Rechnung", createdAt: created)
        (fullType.mergedIntoID, fullType.mergedAt) = (plainType.id, merged)
        (fullType.matchModeRaw, fullType.matchPattern) = ("future-mode", "Rechnung")
        let fullView = SavedView(
            name: "Strom", filter: #"{"text":"strom","tokens":[],"v":1}"#, sortOrder: 2_048, createdAt: created)

        let full = Document(title: "Stromrechnung 11/2026", createdAt: created)
        // `init` rounds `createdAt` to a whole millisecond (pklnx/dokumentum-legacy#339); the sub-millisecond value is set after it, so the
        // test still reaches the archive's own rounding of `createdAt`.
        full.createdAt = created
        full.modifiedAt = modified
        full.documentDate = beforeEpoch
        (full.isInbox, full.pageCount, full.fileSize) = (false, 3, pdf.count)
        (full.textSourceRaw, full.processingStateRaw) = ("vision", "done")
        (full.processingDeviceID, full.processingClaimedAt) = ("device-1", setAt)
        (full.contentHash, full.originalFileName) = (String(repeating: "ab", count: 32), "Scan 12.pdf")
        (full.sourceRaw, full.deletedAt) = ("newer-source", deleted)
        (full.deadlineDay, full.deadlineLabel) = ("2026-12-01T14:00", "Pay")
        (full.deadlineSetAt, full.deadlineDoneAt, full.deadlineDismissedDay) = (setAt, doneAt, "2026-11-30")
        full.notes = "**Notiz** mit [Link](https://example.com)\nZeile 2"
        (full.isFavorite, full.archiveSerialNumber) = (true, 1_000_000)
        (full.correspondent, full.documentType, full.tags) = (fullCorrespondent, fullType, [fullTag, plainTag])
        full.file = DocumentFile(documentID: full.id, pdfData: pdf, createdAt: created)
        full.thumbnail = DocumentThumbnail(documentID: full.id, imageData: Data([1, 2, 3]), createdAt: created)
        full.text = DocumentText(documentID: full.id, extractedText: "eins\u{0C}zwei\u{0C}drei", createdAt: modified)

        let blank = Document(title: "Leer", createdAt: Self.plain)
        blank.file = DocumentFile(documentID: blank.id, pdfData: nil, createdAt: Self.plain)
        blank.text = DocumentText(documentID: blank.id, createdAt: Self.plain)

        for model in [plain, full, blank] as [any PersistentModel] { context.insert(model) }
        for model in [plainTag, fullTag, plainCorrespondent, fullCorrespondent, plainType, fullType]
            as [any PersistentModel]
        {
            context.insert(model)
        }
        context.insert(plainView)
        context.insert(fullView)
        try context.save()
        return Seeds(
            plain: plain, full: full, blank: blank, plainTag: plainTag, fullTag: fullTag,
            plainCorrespondent: plainCorrespondent, fullCorrespondent: fullCorrespondent, plainType: plainType,
            fullType: fullType, plainView: plainView, fullView: fullView)
    }

    // MARK: Reading JSON values

    /// `.none` when the key is missing, `.some(nil)` for `null`.
    static func string(_ json: [String: Any], _ key: String) -> String?? {
        guard let value = json[key] else { return .none }
        return value is NSNull ? .some(nil) : .some(value as? String)
    }

    static func int(_ json: [String: Any], _ key: String) -> Int?? {
        guard let value = json[key] else { return .none }
        return value is NSNull ? .some(nil) : .some(value as? Int)
    }

    static func date(_ date: Date?) throws -> String? {
        guard let date else { return nil }
        let expected: String? = dates[date]
        return try #require(expected, "a seeded date has its expected string")
    }

    // MARK: The fields

    /// Each field of `document.json` against the model property, one expectation per field.
    static func expectFields(
        _ json: [String: Any], of document: Document, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let d = document
        #expect(string(json, "id") == d.id.uuidString, sourceLocation: sourceLocation)
        #expect(string(json, "instanceID") == d.instanceID.uuidString, sourceLocation: sourceLocation)
        #expect(string(json, "title") == d.title, sourceLocation: sourceLocation)
        #expect(string(json, "createdAt") == .some(try date(d.createdAt)), sourceLocation: sourceLocation)
        #expect(string(json, "modifiedAt") == .some(try date(d.modifiedAt)), sourceLocation: sourceLocation)
        #expect(string(json, "documentDate") == .some(try date(d.documentDate)), sourceLocation: sourceLocation)
        #expect(json["isInbox"] as? Bool == d.isInbox, sourceLocation: sourceLocation)
        #expect(int(json, "pageCount") == d.pageCount, sourceLocation: sourceLocation)
        #expect(int(json, "fileSize") == d.fileSize, sourceLocation: sourceLocation)
        #expect(string(json, "textSourceRaw") == d.textSourceRaw, sourceLocation: sourceLocation)
        #expect(string(json, "processingStateRaw") == d.processingStateRaw, sourceLocation: sourceLocation)
        #expect(string(json, "contentHash") == d.contentHash, sourceLocation: sourceLocation)
        #expect(string(json, "originalFileName") == d.originalFileName, sourceLocation: sourceLocation)
        #expect(string(json, "sourceRaw") == d.sourceRaw, sourceLocation: sourceLocation)
        #expect(string(json, "deletedAt") == .some(try date(d.deletedAt)), sourceLocation: sourceLocation)
        #expect(string(json, "deadlineDay") == d.deadlineDay, sourceLocation: sourceLocation)
        #expect(string(json, "deadlineLabel") == d.deadlineLabel, sourceLocation: sourceLocation)
        #expect(string(json, "deadlineSetAt") == .some(try date(d.deadlineSetAt)), sourceLocation: sourceLocation)
        #expect(string(json, "deadlineDoneAt") == .some(try date(d.deadlineDoneAt)), sourceLocation: sourceLocation)
        #expect(string(json, "deadlineDismissedDay") == d.deadlineDismissedDay, sourceLocation: sourceLocation)
        #expect(string(json, "notes") == d.notes, sourceLocation: sourceLocation)
        #expect(json["isFavorite"] as? Bool == d.isFavorite, sourceLocation: sourceLocation)
        #expect(
            int(json, "archiveSerialNumber") == .some(d.archiveSerialNumber == 0 ? nil : d.archiveSerialNumber),
            sourceLocation: sourceLocation)
        #expect(
            string(json, "correspondent") == .some(d.correspondent?.instanceID.uuidString),
            sourceLocation: sourceLocation)
        #expect(
            string(json, "documentType") == .some(d.documentType?.instanceID.uuidString),
            sourceLocation: sourceLocation)
        let tags = json["tags"] as? [String]
        #expect(tags.map(Set.init) == Set((d.tags ?? []).map(\.instanceID.uuidString)), sourceLocation: sourceLocation)
        #expect(tags == tags?.sorted(), sourceLocation: sourceLocation)
        if let file = d.file {
            let object = json["file"] as? [String: Any] ?? [:]
            #expect(string(object, "id") == file.id.uuidString, sourceLocation: sourceLocation)
            #expect(string(object, "instanceID") == file.instanceID.uuidString, sourceLocation: sourceLocation)
            #expect(string(object, "createdAt") == .some(try date(file.createdAt)), sourceLocation: sourceLocation)
        } else {
            #expect(json["file"] is NSNull, sourceLocation: sourceLocation)
        }
        if let text = d.text {
            let object = json["text"] as? [String: Any] ?? [:]
            #expect(string(object, "id") == text.id.uuidString, sourceLocation: sourceLocation)
            #expect(string(object, "instanceID") == text.instanceID.uuidString, sourceLocation: sourceLocation)
            #expect(string(object, "createdAt") == .some(try date(text.createdAt)), sourceLocation: sourceLocation)
        } else {
            #expect(json["text"] is NSNull, sourceLocation: sourceLocation)
        }
        let pdf = d.file?.pdfData
        #expect(string(json, "pdfSHA256") == .some(pdf.map(F.sha256)), sourceLocation: sourceLocation)
        #expect(int(json, "pdfByteCount") == .some(pdf?.count), sourceLocation: sourceLocation)
    }

    static func expectFields(
        _ json: [String: Any], of tag: DokumentumCore.Tag, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(string(json, "id") == tag.id.uuidString, sourceLocation: sourceLocation)
        #expect(string(json, "instanceID") == tag.instanceID.uuidString, sourceLocation: sourceLocation)
        #expect(string(json, "name") == tag.name, sourceLocation: sourceLocation)
        #expect(string(json, "colorHex") == tag.colorHex, sourceLocation: sourceLocation)
        #expect(string(json, "createdAt") == .some(try date(tag.createdAt)), sourceLocation: sourceLocation)
        #expect(string(json, "mergedIntoID") == .some(tag.mergedIntoID?.uuidString), sourceLocation: sourceLocation)
        #expect(string(json, "mergedAt") == .some(try date(tag.mergedAt)), sourceLocation: sourceLocation)
        #expect(string(json, "matchModeRaw") == tag.matchModeRaw, sourceLocation: sourceLocation)
        #expect(string(json, "matchPattern") == tag.matchPattern, sourceLocation: sourceLocation)
        #expect(string(json, "parent") == .some(tag.parent?.instanceID.uuidString), sourceLocation: sourceLocation)
    }

    static func expectFields(
        _ json: [String: Any], id: UUID, instanceID: UUID, name: String, createdAt: Date, mergedIntoID: UUID?,
        mergedAt: Date?, matchModeRaw: String, matchPattern: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(string(json, "id") == id.uuidString, sourceLocation: sourceLocation)
        #expect(string(json, "instanceID") == instanceID.uuidString, sourceLocation: sourceLocation)
        #expect(string(json, "name") == name, sourceLocation: sourceLocation)
        #expect(string(json, "createdAt") == .some(try date(createdAt)), sourceLocation: sourceLocation)
        #expect(string(json, "mergedIntoID") == .some(mergedIntoID?.uuidString), sourceLocation: sourceLocation)
        #expect(string(json, "mergedAt") == .some(try date(mergedAt)), sourceLocation: sourceLocation)
        #expect(string(json, "matchModeRaw") == matchModeRaw, sourceLocation: sourceLocation)
        #expect(string(json, "matchPattern") == matchPattern, sourceLocation: sourceLocation)
    }

    static func expectFields(
        _ json: [String: Any], of view: SavedView, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(string(json, "id") == view.id.uuidString, sourceLocation: sourceLocation)
        #expect(string(json, "instanceID") == view.instanceID.uuidString, sourceLocation: sourceLocation)
        #expect(string(json, "createdAt") == .some(try date(view.createdAt)), sourceLocation: sourceLocation)
        #expect(string(json, "name") == view.name, sourceLocation: sourceLocation)
        #expect(int(json, "sortOrder") == view.sortOrder, sourceLocation: sourceLocation)
        #expect(string(json, "filter") == view.filter, sourceLocation: sourceLocation)
    }

    static func entry(_ entries: [[String: Any]], _ instanceID: UUID) throws -> [String: Any] {
        try #require(entries.first { $0["instanceID"] as? String == instanceID.uuidString })
    }

    @Test func everyFieldIsWrittenAsTheModelHoldsIt() async throws {
        let container = try TestSupport.makeContainer()
        let seeds = try Self.seed(ModelContext(container))
        let (report, _) = try await F.export(container)
        let folder = report.folder

        let documents = try F.documents(in: folder)
        let trash = try F.documents(in: folder, trash: true)
        try Self.expectFields(try #require(documents[seeds.plain.instanceID.uuidString]).json, of: seeds.plain)
        try Self.expectFields(try #require(documents[seeds.blank.instanceID.uuidString]).json, of: seeds.blank)
        try Self.expectFields(try #require(trash[seeds.full.instanceID.uuidString]).json, of: seeds.full)

        let tags = try F.array(at: folder.appending(path: "tags.json"))
        try Self.expectFields(try Self.entry(tags, seeds.plainTag.instanceID), of: seeds.plainTag)
        try Self.expectFields(try Self.entry(tags, seeds.fullTag.instanceID), of: seeds.fullTag)
        let correspondents = try F.array(at: folder.appending(path: "correspondents.json"))
        let types = try F.array(at: folder.appending(path: "document-types.json"))
        for (entries, record) in [
            (correspondents, seeds.plainCorrespondent), (correspondents, seeds.fullCorrespondent),
        ] {
            try Self.expectFields(
                try Self.entry(entries, record.instanceID), id: record.id, instanceID: record.instanceID,
                name: record.name, createdAt: record.createdAt, mergedIntoID: record.mergedIntoID,
                mergedAt: record.mergedAt, matchModeRaw: record.matchModeRaw, matchPattern: record.matchPattern)
        }
        for record in [seeds.plainType, seeds.fullType] {
            try Self.expectFields(
                try Self.entry(types, record.instanceID), id: record.id, instanceID: record.instanceID,
                name: record.name, createdAt: record.createdAt, mergedIntoID: record.mergedIntoID,
                mergedAt: record.mergedAt, matchModeRaw: record.matchModeRaw, matchPattern: record.matchPattern)
        }
        let views = try F.array(at: folder.appending(path: "saved-views.json"))
        try Self.expectFields(try Self.entry(views, seeds.plainView.instanceID), of: seeds.plainView)
        try Self.expectFields(try Self.entry(views, seeds.fullView.instanceID), of: seeds.fullView)

        // The bytes: the PDF as stored, the text as stored with its form feeds; an empty text writes no file.
        let fullFolder = folder.appending(path: "trash").appending(
            path: try #require(trash[seeds.full.instanceID.uuidString]).name)
        #expect(try Data(contentsOf: fullFolder.appending(path: "document.pdf")) == seeds.full.file?.pdfData)
        #expect(
            try String(contentsOf: fullFolder.appending(path: "text.txt"), encoding: .utf8)
                == seeds.full.text?.extractedText)
        let blankFolder = folder.appending(path: "documents").appending(
            path: try #require(documents[seeds.blank.instanceID.uuidString]).name)
        #expect(try FileManager.default.contentsOfDirectory(atPath: blankFolder.path) == ["document.json"])

        // The report: `plain` has neither record, `blank` a file without data and an empty text.
        #expect(
            Set(report.withoutPDF.map { "\($0.instanceID) \($0.reason)" }) == [
                "\(seeds.plain.instanceID) noRecord", "\(seeds.blank.instanceID) noData",
            ])
        #expect(report.withoutText.map(\.instanceID) == [seeds.plain.instanceID])
        #expect(
            report.withoutText.first?.path
                == "documents/\(try #require(documents[seeds.plain.instanceID.uuidString]).name)")
    }

    /// Every entity, attribute and relationship of the current schema is a key of its JSON object or listed in
    /// `ArchiveFormat.propertiesNotInJSON` with a reason, so a new schema field fails here until it is written or
    /// listed (and `archive-format.md` follows the list).
    @Test func everyPropertyOfTheSchemaIsWrittenOrListed() async throws {
        let container = try TestSupport.makeContainer()
        let seeds = try Self.seed(ModelContext(container))
        let (report, _) = try await F.export(container)
        let folder = report.folder
        let full = try #require(try F.documents(in: folder, trash: true)[seeds.full.instanceID.uuidString]).json
        let objects: [String: [String: Any]] = [
            "Document": full,
            "DocumentFile": try #require(full["file"] as? [String: Any]),
            "DocumentText": try #require(full["text"] as? [String: Any]),
            "DocumentThumbnail": [:],
            "Tag": try Self.entry(F.array(at: folder.appending(path: "tags.json")), seeds.fullTag.instanceID),
            "Correspondent": try Self.entry(
                F.array(at: folder.appending(path: "correspondents.json")), seeds.fullCorrespondent.instanceID),
            "DocumentType": try Self.entry(
                F.array(at: folder.appending(path: "document-types.json")), seeds.fullType.instanceID),
            "SavedView": try Self.entry(
                F.array(at: folder.appending(path: "saved-views.json")), seeds.fullView.instanceID),
        ]
        let schema = Schema(DokumentumMigrationPlan.current.models)
        #expect(Set(schema.entities.map(\.name)) == Set(objects.keys))
        #expect(Set(ArchiveFormat.propertiesNotInJSON.keys).isSubset(of: Set(objects.keys)))
        for entity in schema.entities {
            let properties = Set(entity.attributes.map(\.name)).union(entity.relationships.map(\.name))
            let keys = Set((objects[entity.name] ?? [:]).keys)
            let listed = ArchiveFormat.propertiesNotInJSON[entity.name] ?? [:]
            for property in properties.sorted() where !keys.contains(property) && listed[property] == nil {
                Issue.record("\(entity.name).\(property) is neither a key of its JSON nor in propertiesNotInJSON")
            }
            for property in listed.keys.sorted() where !properties.contains(property) || keys.contains(property) {
                Issue.record("\(entity.name).\(property) is listed, but is no property or is written anyway")
            }
            let beyond = entity.name == "Document" ? ArchiveFormat.documentKeysBeyondSchema : []
            #expect(keys.subtracting(properties).subtracting(beyond).isEmpty, "\(entity.name)")
        }
    }

    /// Dates rounded down to the millisecond, also before 1970 and with sub-millisecond parts of 0.5 ms and more.
    @Test func datesAreWrittenRoundedDownToTheMillisecond() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let cases: [(Date, String)] = [
            (Date(timeIntervalSince1970: 1_700_000_000.0005), "2023-11-14T22:13:20.000Z"),
            (Date(timeIntervalSince1970: 1_700_000_000.9997), "2023-11-14T22:13:20.999Z"),
            (Date(timeIntervalSince1970: -0.0006), "1969-12-31T23:59:59.999Z"),
            (Date(timeIntervalSince1970: -1_000_000_000.0007), "1938-04-24T22:13:19.999Z"),
        ]
        var documents: [Document] = []
        for (date, _) in cases {
            let document = Document(title: "D", createdAt: date)
            document.deletedAt = nil
            context.insert(document)
            documents.append(document)
        }
        try context.save()
        let (report, _) = try await F.export(container)
        let written = try F.documents(in: report.folder)
        for (document, (_, expected)) in zip(documents, cases) {
            let json = try #require(written[document.instanceID.uuidString]).json
            #expect(json["createdAt"] as? String == expected)
            #expect(json["documentDate"] as? String == expected)
        }
    }

    // MARK: Copies

    /// Records sharing an `instanceID` are one record. For **documents** the pick is written (the copy modified last,
    /// here the younger one, which is also inserted first; pklnx/dokumentum-legacy#339); for **tags, correspondents and types** the pick too
    /// (the smaller token, here the younger one's; pklnx/dokumentum-legacy#331, test 11); for saved views and unlinked blobs the oldest copy
    /// (counter-proof: `oldestPerInstance` for tags, correspondents and types writes "older").
    @Test func ofCopiesSharingAnInstanceIDThePickIsWrittenAndTheOldestForTheRest() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let shared = (document: UUID(), tag: UUID(), correspondent: UUID(), type: UUID(), view: UUID())
        let blobs = (file: UUID(), text: UUID())
        let owner = Document(title: "Owner", createdAt: Self.plain)
        context.insert(owner)
        for (name, age) in [("younger", 200.0), ("older", 100.0)] {
            let createdAt = Date(timeIntervalSince1970: 1_700_000_000 + age)
            let document = Document(title: name, createdAt: createdAt)
            document.instanceID = shared.document
            let token = name == "younger" ? CopyTokens.smaller : CopyTokens.larger
            let tag = DokumentumCore.Tag(name: name, createdAt: createdAt)
            (tag.instanceID, tag.tiebreaker) = (shared.tag, token)
            let correspondent = Correspondent(name: name, createdAt: createdAt)
            (correspondent.instanceID, correspondent.tiebreaker) = (shared.correspondent, token)
            let type = DocumentType(name: name, createdAt: createdAt)
            (type.instanceID, type.tiebreaker) = (shared.type, token)
            let view = SavedView(name: name, filter: "", sortOrder: 0, createdAt: createdAt)
            view.instanceID = shared.view
            // Unlinked, both naming `owner`: the repair's assignment, then of its copies the oldest.
            let file = DocumentFile(documentID: owner.id, pdfData: Data(name.utf8), createdAt: createdAt)
            file.instanceID = blobs.file
            let text = DocumentText(documentID: owner.id, extractedText: name, createdAt: createdAt)
            text.instanceID = blobs.text
            for model in [document, tag, correspondent, type, view, file, text] as [any PersistentModel] {
                context.insert(model)
            }
            try context.save()
        }
        let (report, _) = try await F.export(container)
        let folder = report.folder
        let documents = try F.documents(in: folder)
        // One record per `instanceID` (archive-format.md, "Identities"): the copies must not write a second folder,
        // or the report, `documents/` and the reader would each count the record twice.
        let documentsFolder = folder.appending(path: "documents")
        let trashFolder = folder.appending(path: "trash")
        #expect(documents.count == 2)
        #expect(report.documents + report.trashed == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: documentsFolder.path).count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trashFolder.path).isEmpty)
        #expect(try ArchiveFolder.read(at: folder).documents.count == 2)
        #expect(documents[shared.document.uuidString]?.json["title"] as? String == "younger")
        for (file, id, kept) in [
            ("tags.json", shared.tag, "younger"), ("correspondents.json", shared.correspondent, "younger"),
            ("document-types.json", shared.type, "younger"), ("saved-views.json", shared.view, "older"),
        ] {
            let entries = try F.array(at: folder.appending(path: file))
            #expect(entries.map { $0["name"] as? String } == [kept], "\(file)")
            #expect(entries.first?["instanceID"] as? String == id.uuidString, "\(file)")
        }
        let ownerFolder = folder.appending(path: "documents").appending(
            path: try #require(documents[owner.instanceID.uuidString]).name)
        #expect(try Data(contentsOf: ownerFolder.appending(path: "document.pdf")) == Data("older".utf8))
        #expect(try String(contentsOf: ownerFolder.appending(path: "text.txt"), encoding: .utf8) == "older")
    }

    /// Records that share only an `id` are distinct records until the dedupe of #32: all are written.
    @Test func recordsSharingOnlyAnIDAreAllWritten() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let id = UUID()
        for title in ["A", "B"] {
            let document = Document(id: id, title: title, createdAt: Self.plain)
            let tag = DokumentumCore.Tag(name: title, createdAt: Self.plain)
            tag.id = id
            context.insert(document)
            context.insert(tag)
        }
        try context.save()
        let (report, _) = try await F.export(container)
        #expect(Set(try F.documents(in: report.folder).values.map { $0.json["title"] as? String }) == ["A", "B"])
        #expect(try F.array(at: report.folder.appending(path: "tags.json")).count == 2)
    }

    // MARK: Metadata and chains

    /// The metadata files hold every record, tombstones included, so every chain resolves inside the folder: a merge
    /// whose target `id` two live records share goes to the first in keeper order, and a two-step chain runs through
    /// a tombstone no document references.
    @Test func everyTombstoneIsWrittenSoChainsResolve() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        func record(_ name: String, _ age: Double) -> Correspondent {
            let record = Correspondent(name: name, createdAt: Date(timeIntervalSince1970: 1_700_000_000 + age))
            context.insert(record)
            return record
        }
        let sharedID = UUID()
        let keeper = record("Neu", 100)
        keeper.id = sharedID
        let second = record("Neu", 200)
        second.id = sharedID
        let mergedAway = record("Alt", 50)
        mergedAway.mergedIntoID = sharedID
        let end = record("Ende", 10)
        let middle = record("Mitte", 20)
        middle.mergedIntoID = end.id
        let start = record("Anfang", 30)
        start.mergedIntoID = middle.id
        let tagEnd = DokumentumCore.Tag(name: "Ziel")
        let tagMiddle = DokumentumCore.Tag(name: "Zwischen")
        tagMiddle.mergedIntoID = tagEnd.id
        let tagStart = DokumentumCore.Tag(name: "Start")
        tagStart.mergedIntoID = tagMiddle.id
        for tag in [tagEnd, tagMiddle, tagStart] { context.insert(tag) }
        let first = Document(title: "Eins", createdAt: Self.plain)
        (first.correspondent, first.tags) = (start, [tagStart])
        let other = Document(title: "Zwei", createdAt: Self.plain)
        other.correspondent = mergedAway
        context.insert(first)
        context.insert(other)
        try context.save()

        let (report, _) = try await F.export(container)
        #expect(report.correspondents == 6)
        #expect(report.tags == 3)
        let read = try ArchiveFolder.read(at: report.folder)
        #expect(read.unresolved.isEmpty)
        #expect(read.chainEnd(of: start.instanceID) == .live(end.instanceID))
        #expect(read.chainEnd(of: middle.instanceID) == .live(end.instanceID))
        #expect(read.chainEnd(of: mergedAway.instanceID) == .live(keeper.instanceID))
        #expect(read.chainEnd(of: tagStart.instanceID) == .live(tagEnd.instanceID))
    }

    /// The metadata files' entries are in keeper order (`createdAt`, then `instanceID`), the order the format
    /// promises; a tie on `createdAt` falls to the `instanceID`.
    @Test func metadataEntriesAreInKeeperOrder() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let early = Date(timeIntervalSince1970: 1_700_000_000)
        let late = Date(timeIntervalSince1970: 1_700_000_100)
        // The two at `late` tie on `createdAt`; their instanceIDs fix the order between them.
        let tiedFirst = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000001")!
        let tiedSecond = UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000002")!
        func pair(_ name: String, _ createdAt: Date, _ instanceID: UUID) {
            let tag = DokumentumCore.Tag(name: name, createdAt: createdAt)
            tag.instanceID = instanceID
            let correspondent = Correspondent(name: name, createdAt: createdAt)
            correspondent.instanceID = instanceID
            context.insert(tag)
            context.insert(correspondent)
        }
        let earlyID = UUID()
        pair("Früh", early, earlyID)
        pair("Spät A", late, tiedFirst)
        pair("Spät B", late, tiedSecond)
        try context.save()
        let (report, _) = try await F.export(container)
        let expected: [String?] = [earlyID.uuidString, tiedFirst.uuidString, tiedSecond.uuidString]
        for file in ["tags.json", "correspondents.json"] {
            let entries = try F.array(at: report.folder.appending(path: file))
            #expect(entries.map { $0["instanceID"] as? String } == expected, "\(file)")
        }
    }

    // MARK: Files and texts the document does not link

    @Test func anUnlinkedFileAndTextNamingTheDocumentAreWritten() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let document = Document(title: "Früh", createdAt: Self.plain)
        let file = DocumentFile(documentID: document.id, pdfData: Self.pdf)
        let text = DocumentText(documentID: document.id, extractedText: "früh")
        for model in [document, file, text] as [any PersistentModel] { context.insert(model) }
        try context.save()
        let (report, _) = try await F.export(container)
        let written = try #require(try F.documents(in: report.folder)[document.instanceID.uuidString])
        let folder = report.folder.appending(path: "documents").appending(path: written.name)
        #expect(try Data(contentsOf: folder.appending(path: "document.pdf")) == Self.pdf)
        #expect(try String(contentsOf: folder.appending(path: "text.txt"), encoding: .utf8) == "früh")
        #expect((written.json["file"] as? [String: Any])?["instanceID"] as? String == file.instanceID.uuidString)
        #expect((written.json["text"] as? [String: Any])?["instanceID"] as? String == text.instanceID.uuidString)
        #expect(report.withoutPDF.isEmpty && report.withoutText.isEmpty)
    }

    /// The linked record wins over an unlinked one naming the document.
    @Test func theLinkedFileWinsOverAnUnlinkedOne() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let document = Document(title: "A", createdAt: Self.plain)
        document.file = DocumentFile(documentID: document.id, pdfData: Data("linked".utf8))
        context.insert(document)
        context.insert(DocumentFile(documentID: document.id, pdfData: Data("unlinked".utf8), createdAt: Self.plain))
        try context.save()
        let (report, _) = try await F.export(container)
        let written = try #require(try F.documents(in: report.folder)[document.instanceID.uuidString])
        let folder = report.folder.appending(path: "documents").appending(path: written.name)
        #expect(try Data(contentsOf: folder.appending(path: "document.pdf")) == Data("linked".utf8))
    }

    /// Two documents sharing an `id` and one unlinked file naming it: the repair's assignment gives it to the first in
    /// keeper order; the other is written without a PDF. No unlinked record is written twice.
    @Test func anUnlinkedFileIsWrittenOnceByTheRepairsAssignment() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let id = UUID()
        let younger = Document(id: id, title: "B", createdAt: Date(timeIntervalSince1970: 1_700_000_200))
        let older = Document(id: id, title: "A", createdAt: Date(timeIntervalSince1970: 1_700_000_100))
        context.insert(younger)
        context.insert(older)
        context.insert(DocumentFile(documentID: id, pdfData: Self.pdf))
        try context.save()
        let (report, _) = try await F.export(container)
        let written = try F.documents(in: report.folder)
        let olderFolder = report.folder.appending(path: "documents").appending(
            path: try #require(written[older.instanceID.uuidString]).name)
        let youngerFolder = report.folder.appending(path: "documents").appending(
            path: try #require(written[younger.instanceID.uuidString]).name)
        #expect(FileManager.default.fileExists(atPath: olderFolder.appending(path: "document.pdf").path))
        #expect(!FileManager.default.fileExists(atPath: youngerFolder.appending(path: "document.pdf").path))
        #expect(report.withoutPDF.map(\.instanceID) == [younger.instanceID])
        #expect(report.withoutPDF.map(\.reason) == [.noRecord])
    }

    /// The pick of a document (here the older copy, modified last) links no file or text, another copy does: the other
    /// copy's records are written.
    @Test func aYoungerCopysFileAndTextAreWritten() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let older = Document(title: "Älter", createdAt: Date(timeIntervalSince1970: 1_700_000_100))
        let younger = Document(title: "Jünger", createdAt: Date(timeIntervalSince1970: 1_700_000_200))
        younger.instanceID = older.instanceID
        older.modifiedAt = Date(timeIntervalSince1970: 1_700_000_500)
        younger.file = DocumentFile(documentID: younger.id, pdfData: Self.pdf)
        younger.text = DocumentText(documentID: younger.id, extractedText: "Kopie")
        context.insert(younger)
        context.insert(older)
        try context.save()
        let (report, _) = try await F.export(container)
        let written = try #require(try F.documents(in: report.folder)[older.instanceID.uuidString])
        #expect(written.json["title"] as? String == "Älter")
        let folder = report.folder.appending(path: "documents").appending(path: written.name)
        #expect(try Data(contentsOf: folder.appending(path: "document.pdf")) == Self.pdf)
        #expect(try String(contentsOf: folder.appending(path: "text.txt"), encoding: .utf8) == "Kopie")
        #expect(report.withoutPDF.isEmpty && report.withoutText.isEmpty)
    }

    // MARK: The trash and stored values

    /// Trashed documents go to `trash/`, also one past its 30 days that the purge has not deleted yet.
    @Test func trashedDocumentsGoToTheTrashFolder() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let live = Document(title: "Da", createdAt: Self.plain)
        let trashed = Document(title: "Weg", createdAt: Self.plain)
        trashed.deletedAt = Date().addingTimeInterval(-86_400)
        let expired = Document(title: "Abgelaufen", createdAt: Self.plain)
        expired.deletedAt = Date().addingTimeInterval(-40 * 86_400)
        for document in [live, trashed, expired] { context.insert(document) }
        try context.save()
        let (report, _) = try await F.export(container)
        #expect(Set(try F.documents(in: report.folder).keys) == [live.instanceID.uuidString])
        #expect(
            Set(try F.documents(in: report.folder, trash: true).keys) == [
                trashed.instanceID.uuidString, expired.instanceID.uuidString,
            ])
        #expect((report.documents, report.trashed) == (1, 2))
        let manifest = try F.object(at: report.folder.appending(path: "manifest.json"))
        let counts = try #require(manifest["counts"] as? [String: Int])
        #expect(counts["documents"] == 1)
        #expect(counts["trash"] == 2)
    }

    /// `archiveSerialNumber` as stored: `0` as `null`, every other value as it is, also outside 1…999,999.
    @Test func serialNumbersAreWrittenAsStored() async throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let values = [0, 42, 999_999, 1_000_000, -5, Int.max]
        var documents: [Document] = []
        for value in values {
            let document = Document(title: "ASN", createdAt: Self.plain)
            document.archiveSerialNumber = value
            context.insert(document)
            documents.append(document)
        }
        try context.save()
        let (report, _) = try await F.export(container)
        let written = try F.documents(in: report.folder)
        for document in documents {
            let json = try #require(written[document.instanceID.uuidString]).json
            if document.archiveSerialNumber == 0 {
                #expect(json["archiveSerialNumber"] is NSNull)
            } else {
                #expect(json["archiveSerialNumber"] as? Int == document.archiveSerialNumber)
            }
        }
    }

    // MARK: An empty store

    /// `documents/` and `trash/` always exist, also empty (archive-format.md); the manifest counts 0, and the reader
    /// reads the folder.
    @Test func anEmptyStoreWritesEmptySubfoldersAndZeroCounts() async throws {
        let container = try TestSupport.makeContainer()
        let (report, _) = try await F.export(container)
        let folder = report.folder
        let documentsFolder = folder.appending(path: "documents")
        let trashFolder = folder.appending(path: "trash")
        #expect(try FileManager.default.contentsOfDirectory(atPath: documentsFolder.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trashFolder.path).isEmpty)
        #expect((report.documents, report.trashed) == (0, 0))
        #expect((report.tags, report.correspondents, report.documentTypes, report.savedViews) == (0, 0, 0, 0))
        let counts = try #require(
            try F.object(at: folder.appending(path: "manifest.json"))["counts"] as? [String: Int])
        #expect(
            counts == [
                "documents": 0, "trash": 0, "tags": 0, "correspondents": 0, "documentTypes": 0, "savedViews": 0,
            ])
        let read = try ArchiveFolder.read(at: folder)
        #expect(read.documents.isEmpty && read.unresolved.isEmpty)
    }

    // MARK: Readable without the app

    /// Every JSON file parses with `JSONSerialization`, each PDF opens in PDFKit with its pages, every `text.txt` and
    /// `README.txt` is UTF-8, every name is within 255 bytes and free of the replaced characters, `pdfSHA256` and
    /// `pdfByteCount` describe the file, and the manifest names the format.
    @Test func theFolderIsReadableWithoutTheApp() async throws {
        let container = try TestSupport.makeContainer()
        _ = try Self.seed(ModelContext(container))
        let (report, parent) = try await F.export(container)
        let folder = report.folder
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == [F.folderName])
        #expect(folder.lastPathComponent == F.folderName)
        #expect(
            Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == [
                "README.txt", "manifest.json", "tags.json", "correspondents.json", "document-types.json",
                "saved-views.json", "documents", "trash",
            ])
        let manifest = try F.object(at: folder.appending(path: "manifest.json"))
        #expect(manifest["format"] as? String == "dokumentum-archive")
        #expect(manifest["version"] as? String == "1.0")
        #expect(manifest["complete"] as? Bool == true)
        #expect(manifest["exportedAt"] as? String == "2026-11-16T13:32:00.000Z")
        #expect(manifest["app"] as? [String: String] == ["version": "26.11.1", "build": "42"])
        let readme = try String(contentsOf: folder.appending(path: "README.txt"), encoding: .utf8)
        #expect(readme.contains("manifest.json"))

        var pdfs = 0
        let enumerator = try #require(FileManager.default.enumerator(atPath: folder.path))
        while let relative = enumerator.nextObject() as? String {
            let url = folder.appending(path: relative)
            for component in relative.split(separator: "/") {
                #expect(component.utf8.count <= 255, "\(relative)")
                #expect(!component.contains { ArchiveFolderNames.replacedCharacters.contains($0) }, "\(relative)")
            }
            switch url.lastPathComponent {
            case let name where name.hasSuffix(".json"):
                #expect((try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) != nil, "\(relative)")
            case "document.pdf":
                let data = try Data(contentsOf: url)
                #expect(PDFDocument(data: data)?.pageCount == 3, "\(relative)")
                let json = try F.object(at: url.deletingLastPathComponent().appending(path: "document.json"))
                #expect(json["pdfSHA256"] as? String == F.sha256(data))
                #expect(json["pdfByteCount"] as? Int == data.count)
                pdfs += 1
            case "text.txt", "README.txt":
                #expect(String(data: try Data(contentsOf: url), encoding: .utf8) != nil, "\(relative)")
            default:
                break
            }
        }
        #expect(pdfs == 1)
    }

    // MARK: External storage

    /// On a store on disk, a PDF above the external-storage threshold is written byte for byte.
    @Test func aPDFInExternalStorageIsWrittenByteForByte() async throws {
        let storeFolder = try TestSupport.makeTemporaryDirectory()
        let container = try TestSupport.makeContainerOnDisk(at: storeFolder.appending(path: "Test.store"))
        let context = ModelContext(container)
        let pdf = F.noisePDF(pages: 1, bytesPerPage: 600_000)
        #expect(pdf.count > 500_000)
        let document = Document(title: "Groß", createdAt: Self.plain)
        document.file = DocumentFile(documentID: document.id, pdfData: pdf)
        context.insert(document)
        try context.save()
        let external = storeFolder.appending(path: ".Test_SUPPORT/_EXTERNAL_DATA")
        #expect(
            !((try? FileManager.default.contentsOfDirectory(atPath: external.path)) ?? []).isEmpty,
            "the PDF is in external storage")

        let (report, _) = try await F.export(container)
        let written = try #require(try F.documents(in: report.folder)[document.instanceID.uuidString])
        let data = try Data(
            contentsOf: report.folder.appending(path: "documents").appending(path: written.name)
                .appending(path: "document.pdf"))
        #expect(data == pdf)
        #expect(written.json["pdfSHA256"] as? String == F.sha256(pdf))
        #expect(PDFDocument(data: data)?.pageCount == 1)
    }
}
