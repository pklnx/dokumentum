import CoreData
import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// "Export state" of the Sync lab (plan of pklnx/dokumentum-legacy#31, T9, Revision 1 B2): canonical whatever the insertion order, every field
/// of the schema in it, dates at millisecond precision, large values only as length, hash and marker. In-memory stores.
@MainActor
struct SyncLabExportTests {
    /// Fixed records: two documents (one with file, thumbnail and text, tags, correspondent and type, an archive serial
    /// number, a favorite, a multi-line note with quotes and a deadline with its dates; one trashed), two tags with a
    /// parent, a tombstone correspondent, a type, matching rules on a tag, the correspondent and the type, a saved view,
    /// and an unlinked text.
    struct Seed {
        static let base = Date(timeIntervalSince1970: 1_800_000_000)
        static let secret = "Geheimer Volltext syncwabcdef"
        static let note = "Zeile \"eins\"\nZeile zwei"
        static let filter = #"{"tags":["SyncLab-X"],"text":"Strom"}"#

        /// Inserts the records in an order `generator` shuffles, then links and saves.
        static func insert(
            into container: ModelContainer, order generator: inout SplitMix64, dateOffset: TimeInterval = 0
        ) throws {
            let context = ModelContext(container)
            let date = base.addingTimeInterval(dateOffset)
            func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012ld", n))! }

            let first = Document(id: id(1), title: "Rechnung \"März\"\n2026", createdAt: date)
            first.instanceID = id(101)
            first.modifiedAt = date.addingTimeInterval(5)
            first.processingStateRaw = "done"
            first.processingDeviceID = "DEVICE-A"
            first.processingClaimedAt = date.addingTimeInterval(1)
            first.textSourceRaw = "vision"
            first.pageCount = 2
            first.fileSize = 3
            first.contentHash = "abc"
            first.originalFileName = "SyncLab-text-x.pdf"
            first.sourceRaw = "scan"
            first.archiveSerialNumber = 42
            first.isFavorite = true
            first.notes = note
            first.deadlineDay = "2026-03-31"
            first.deadlineLabel = "Kündigung"
            first.deadlineSetAt = date.addingTimeInterval(7)
            first.deadlineDoneAt = date.addingTimeInterval(8)
            first.deadlineDismissedDay = "2026-03-01"
            first.tiebreaker = id(201)
            let second = Document(id: id(2), title: "Vertrag", createdAt: date.addingTimeInterval(10))
            second.instanceID = id(102)
            second.tiebreaker = nil
            second.deletedAt = date.addingTimeInterval(20)
            second.isInbox = false
            let file = DocumentFile(documentID: id(1), pdfData: Data([1, 2, 3]), createdAt: date)
            file.id = id(3)
            file.instanceID = id(103)
            let thumbnail = DocumentThumbnail(documentID: id(1), imageData: Data([9, 9]), createdAt: date)
            thumbnail.id = id(4)
            thumbnail.instanceID = id(104)
            let text = DocumentText(documentID: id(1), extractedText: secret, createdAt: date)
            text.id = id(5)
            text.instanceID = id(105)
            let orphan = DocumentText(documentID: id(1), extractedText: "", createdAt: date.addingTimeInterval(2))
            orphan.id = id(6)
            orphan.instanceID = id(106)
            let parent = DokumentumCore.Tag(name: "SyncLab-Y", createdAt: date)
            parent.id = id(7)
            parent.instanceID = id(107)
            parent.tiebreaker = id(207)
            let child = DokumentumCore.Tag(name: "SyncLab-X", createdAt: date)
            child.id = id(8)
            child.instanceID = id(108)
            child.tiebreaker = id(208)
            child.matchModeRaw = "any"
            child.matchPattern = "Strom Gas"
            let correspondent = Correspondent(name: "Stadtwerke", createdAt: date)
            correspondent.id = id(9)
            correspondent.instanceID = id(109)
            correspondent.tiebreaker = id(209)
            correspondent.matchModeRaw = "exact"
            correspondent.matchPattern = "Stadtwerke Musterstadt"
            let tombstone = Correspondent(name: "stadtwerke", createdAt: date.addingTimeInterval(1))
            tombstone.id = id(10)
            tombstone.instanceID = id(110)
            tombstone.tiebreaker = id(210)
            tombstone.mergedIntoID = id(9)
            tombstone.mergedAt = date.addingTimeInterval(3)
            let type = DocumentType(name: "Rechnung", createdAt: date)
            type.id = id(11)
            type.instanceID = id(111)
            type.tiebreaker = id(211)
            type.matchModeRaw = "regex"
            type.matchPattern = #"Rechnung\s+Nr"#
            let view = SavedView(name: "SyncLab Strom", filter: filter, sortOrder: 1_024, createdAt: date)
            view.id = id(12)
            view.instanceID = id(112)
            view.tiebreaker = id(212)

            var records: [any PersistentModel] = [
                first, second, file, thumbnail, text, orphan, parent, child, correspondent, tombstone, type, view,
            ]
            records.shuffle(using: &generator)
            for record in records { context.insert(record) }
            var links: [() -> Void] = [
                { first.file = file }, { first.thumbnail = thumbnail }, { first.text = text },
                { first.tags = [child, parent] }, { first.correspondent = correspondent },
                { first.documentType = type }, { child.parent = parent }, { second.tags = [child] },
            ]
            links.shuffle(using: &generator)
            for link in links { link() }
            try context.save()
        }
    }

    private func dump(seed: UInt64, dateOffset: TimeInterval = 0) throws -> SyncLabExport.Dump {
        let container = try makeInMemoryContainer()
        var generator = SplitMix64(seed: seed)
        try Seed.insert(into: container, order: &generator, dateOffset: dateOffset)
        return try SyncLabExport.make(container: container, defaultsSuite: suite.name)
    }

    /// An empty defaults suite of the test's own: the device-local section reads nothing of the app's.
    private let suite = TestDefaultsSuite(topic: "SyncLabExport")

    @Test func theDumpIsTheSameForTwentyInsertionOrders() throws {
        let first = try dump(seed: 1)
        for seed in 2...20 {
            let other = try dump(seed: UInt64(seed))
            #expect(other.text == first.text, "order \(seed) gave another dump")
        }
        #expect(first.text.hasPrefix("dump sha256=\(first.hash) dates=nearest\n"))
        for name in SyncLabExport.entityNames {
            let hash = try #require(first.entityHashes[name])
            #expect(first.text.contains("entity \(name) records="), "\(name) has no header line")
            #expect(first.text.contains("sha256=\(hash)"))
        }
    }

    /// A pasteboard of the test's own: the real one is never touched.
    private final class RecordingPasteboard: SyncLabPasteboard, @unchecked Sendable {
        var copied: [String] = []
        func setString(_ text: String) { copied.append(text) }
    }

    /// "Copy hash" copies the 64 hex characters of the current export and nothing else (not the first line).
    @Test func copyHashCopiesExactlyTheDumpHash() throws {
        let first = try dump(seed: 1)
        let board = RecordingPasteboard()
        SyncLabFormat.copyHash(of: first, to: board)
        #expect(board.copied == [first.hash])
        let line = try #require(first.text.split(separator: "\n").first.map(String.init))
        #expect(board.copied.first != line)
        #expect(first.hash.count == 64)
        #expect(first.hash.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        #expect(first.text.hasPrefix("dump sha256=\(board.copied[0]) "))
    }

    /// One changed field changes the dump's hash and only its entity's hash.
    @Test func oneChangedFieldChangesItsEntityHashOnly() throws {
        let container = try makeInMemoryContainer()
        var generator = SplitMix64(seed: 7)
        try Seed.insert(into: container, order: &generator)
        let before = try SyncLabExport.make(container: container, defaultsSuite: suite.name)
        let context = ModelContext(container)
        let tag = try #require(
            try context.fetch(FetchDescriptor<DokumentumCore.Tag>()).first { $0.name == "SyncLab-X" })
        tag.colorHex = "#000000"
        try context.save()
        let after = try SyncLabExport.make(container: container, defaultsSuite: suite.name)

        #expect(after.hash != before.hash)
        for name in SyncLabExport.entityNames {
            if name == "Tag" {
                #expect(after.entityHashes[name] != before.entityHashes[name])
            } else {
                #expect(after.entityHashes[name] == before.entityHashes[name], "\(name) changed")
            }
        }
    }

    /// The newest schema version, the last of `DokumentumMigrationPlan` (the one the store opens): a field a later
    /// version adds is then checked here too, not only V1's (review B, N1 of PR pklnx/dokumentum-legacy#155).
    static func newestModel() throws -> NSManagedObjectModel {
        let newest = try #require(DokumentumMigrationPlan.schemas.last, "the migration plan has no schema")
        return try #require(NSManagedObjectModel.makeManagedObjectModel(for: newest.models))
    }

    /// The seed's records, fetched in one context, for the per-field test.
    private struct Records {
        let context: ModelContext
        let document: Document
        let file: DocumentFile
        let thumbnail: DocumentThumbnail
        let text: DocumentText
        let orphan: DocumentText
        let parent: DokumentumCore.Tag
        let child: DokumentumCore.Tag
        let correspondent: Correspondent
        let type: DocumentType
        let view: SavedView

        init(_ container: ModelContainer) throws {
            let context = ModelContext(container)
            self.context = context
            func one<T: PersistentModel>(_ type: T.Type, _ match: (T) -> Bool) throws -> T {
                try #require(try context.fetch(FetchDescriptor<T>()).first(where: match))
            }
            func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012ld", n))! }
            document = try one(Document.self) { $0.instanceID == id(101) }
            file = try one(DocumentFile.self) { $0.instanceID == id(103) }
            thumbnail = try one(DocumentThumbnail.self) { $0.instanceID == id(104) }
            text = try one(DocumentText.self) { $0.instanceID == id(105) }
            orphan = try one(DocumentText.self) { $0.instanceID == id(106) }
            parent = try one(DokumentumCore.Tag.self) { $0.instanceID == id(107) }
            child = try one(DokumentumCore.Tag.self) { $0.instanceID == id(108) }
            correspondent = try one(Correspondent.self) { $0.instanceID == id(109) }
            type = try one(DocumentType.self) { $0.instanceID == id(111) }
            view = try one(SavedView.self) { $0.instanceID == id(112) }
        }
    }

    /// One change per attribute and relationship of the schema, each on a record of the seed.
    private static func fieldChanges() -> [String: (Records) -> Void] {
        let later = Seed.base.addingTimeInterval(1_000)
        let other = UUID(uuidString: "00000000-0000-0000-0000-000000000999")!
        let data = Data([7, 7, 7, 7])
        return [
            "Document.id": { $0.document.id = other },
            "Document.instanceID": { $0.document.instanceID = other },
            "Document.title": { $0.document.title = "Anders" },
            "Document.createdAt": { $0.document.createdAt = later },
            "Document.modifiedAt": { $0.document.modifiedAt = later },
            "Document.documentDate": { $0.document.documentDate = later },
            "Document.isInbox": { $0.document.isInbox.toggle() },
            "Document.pageCount": { $0.document.pageCount += 1 },
            "Document.fileSize": { $0.document.fileSize += 1 },
            "Document.textSourceRaw": { $0.document.textSourceRaw = "pdf" },
            "Document.processingStateRaw": { $0.document.processingStateRaw = "failed" },
            "Document.processingDeviceID": { $0.document.processingDeviceID = "DEVICE-B" },
            "Document.processingClaimedAt": { $0.document.processingClaimedAt = later },
            "Document.contentHash": { $0.document.contentHash = "def" },
            "Document.originalFileName": { $0.document.originalFileName = "SyncLab-other.pdf" },
            "Document.sourceRaw": { $0.document.sourceRaw = "file" },
            "Document.deletedAt": { $0.document.deletedAt = later },
            "Document.deadlineDay": { $0.document.deadlineDay = "2026-04-30" },
            "Document.deadlineLabel": { $0.document.deadlineLabel = "Frist" },
            "Document.deadlineSetAt": { $0.document.deadlineSetAt = later },
            "Document.deadlineDoneAt": { $0.document.deadlineDoneAt = nil },
            "Document.deadlineDismissedDay": { $0.document.deadlineDismissedDay = "" },
            "Document.notes": { $0.document.notes = "Zeile \"eins\"\nZeile drei" },
            "Document.isFavorite": { $0.document.isFavorite.toggle() },
            "Document.archiveSerialNumber": { $0.document.archiveSerialNumber += 1 },
            "Document.tiebreaker": { $0.document.tiebreaker = other },
            "Document.correspondent": { $0.document.correspondent = nil },
            "Document.documentType": { $0.document.documentType = nil },
            "Document.tags": { $0.document.tags = [$0.parent] },
            "Document.file": { $0.document.file = nil },
            "Document.thumbnail": { $0.document.thumbnail = nil },
            "Document.text": { $0.document.text = $0.orphan },
            "DocumentFile.id": { $0.file.id = other },
            "DocumentFile.instanceID": { $0.file.instanceID = other },
            "DocumentFile.createdAt": { $0.file.createdAt = later },
            "DocumentFile.documentID": { $0.file.documentID = other },
            "DocumentFile.pdfData": { $0.file.pdfData = data },
            "DocumentFile.document": { $0.file.document = nil },
            "DocumentThumbnail.id": { $0.thumbnail.id = other },
            "DocumentThumbnail.instanceID": { $0.thumbnail.instanceID = other },
            "DocumentThumbnail.createdAt": { $0.thumbnail.createdAt = later },
            "DocumentThumbnail.documentID": { $0.thumbnail.documentID = other },
            "DocumentThumbnail.imageData": { $0.thumbnail.imageData = data },
            "DocumentThumbnail.document": { $0.thumbnail.document = nil },
            "DocumentText.id": { $0.text.id = other },
            "DocumentText.instanceID": { $0.text.instanceID = other },
            "DocumentText.createdAt": { $0.text.createdAt = later },
            "DocumentText.documentID": { $0.text.documentID = other },
            "DocumentText.extractedText": { $0.text.extractedText = "anders" },
            "DocumentText.document": { $0.text.document = nil },
            "Tag.id": { $0.child.id = other },
            "Tag.instanceID": { $0.child.instanceID = other },
            "Tag.name": { $0.child.name = "SyncLab-Z" },
            "Tag.colorHex": { $0.child.colorHex = "#000000" },
            "Tag.createdAt": { $0.child.createdAt = later },
            "Tag.mergedIntoID": { $0.child.mergedIntoID = other },
            "Tag.mergedAt": { $0.child.mergedAt = later },
            "Tag.matchModeRaw": { $0.child.matchModeRaw = "all" },
            "Tag.matchPattern": { $0.child.matchPattern = "Strom Wasser" },
            "Tag.tiebreaker": { $0.child.tiebreaker = other },
            "Tag.parent": { $0.child.parent = nil },
            "Tag.children": { $0.parent.children = [] },
            "Tag.documents": { $0.child.documents = [] },
            "Correspondent.id": { $0.correspondent.id = other },
            "Correspondent.instanceID": { $0.correspondent.instanceID = other },
            "Correspondent.name": { $0.correspondent.name = "Anders" },
            "Correspondent.createdAt": { $0.correspondent.createdAt = later },
            "Correspondent.mergedIntoID": { $0.correspondent.mergedIntoID = other },
            "Correspondent.mergedAt": { $0.correspondent.mergedAt = later },
            "Correspondent.matchModeRaw": { $0.correspondent.matchModeRaw = "" },
            "Correspondent.matchPattern": { $0.correspondent.matchPattern = "Stadtwerke" },
            "Correspondent.tiebreaker": { $0.correspondent.tiebreaker = nil },
            "Correspondent.documents": { $0.correspondent.documents = [] },
            "DocumentType.id": { $0.type.id = other },
            "DocumentType.instanceID": { $0.type.instanceID = other },
            "DocumentType.name": { $0.type.name = "Anders" },
            "DocumentType.createdAt": { $0.type.createdAt = later },
            "DocumentType.mergedIntoID": { $0.type.mergedIntoID = other },
            "DocumentType.mergedAt": { $0.type.mergedAt = later },
            "DocumentType.matchModeRaw": { $0.type.matchModeRaw = "any" },
            "DocumentType.matchPattern": { $0.type.matchPattern = "Rechnung" },
            "DocumentType.tiebreaker": { $0.type.tiebreaker = other },
            "DocumentType.documents": { $0.type.documents = [] },
            "SavedView.id": { $0.view.id = other },
            "SavedView.instanceID": { $0.view.instanceID = other },
            "SavedView.createdAt": { $0.view.createdAt = later },
            "SavedView.name": { $0.view.name = "SyncLab Gas" },
            "SavedView.filter": { $0.view.filter = #"{"text":"Gas"}"# },
            "SavedView.sortOrder": { $0.view.sortOrder += 1 },
            "SavedView.tiebreaker": { $0.view.tiebreaker = other },
        ]
    }

    /// Each attribute and relationship of the schema, changed alone on the seed, changes its entity's hash and the
    /// dump's overall hash: the dump writes each field's value, not only its key (review B, N1 of PR pklnx/dokumentum-legacy#155), and every
    /// entity's section is in the overall hash (resume plan, N3). The table must name every field of the schema, so a
    /// field added later needs a change here too.
    @Test func eachFieldChangedAloneChangesItsEntityHash() throws {
        let changes = Self.fieldChanges()
        let model = try Self.newestModel()
        var schemaFields: Set<String> = []
        for entity in model.entities {
            let name = try #require(entity.name)
            for property in entity.propertiesByName.keys { schemaFields.insert("\(name).\(property)") }
        }
        #expect(Set(changes.keys) == schemaFields, "the table does not name exactly the schema's fields")

        let base = try dump(seed: 9)
        for (field, change) in changes.sorted(by: { $0.key < $1.key }) {
            let container = try makeInMemoryContainer()
            var generator = SplitMix64(seed: 9)
            try Seed.insert(into: container, order: &generator)
            let records = try Records(container)
            change(records)
            try records.context.save()
            let after = try SyncLabExport.make(container: container, defaultsSuite: suite.name)
            let entity = String(field.prefix { $0 != "." })
            #expect(after.entityHashes[entity] != base.entityHashes[entity], "\(field) did not change \(entity)'s hash")
            #expect(after.hash != base.hash, "\(field) did not change the dump's hash")
        }
    }

    /// Large values appear only as length and SHA-256 (the file also with its layer marker): never the text, the file
    /// or the thumbnail itself. The thumbnail's data is in the dump (B2).
    @Test func largeValuesAppearAsLengthAndHashOnly() throws {
        let dump = try dump(seed: 3)
        #expect(!dump.text.contains(Seed.secret))
        #expect(!dump.text.contains("syncwabcdef"))
        let textHash = SyncLabExport.sha256(Data(Seed.secret.utf8))
        #expect(dump.text.contains("DocumentText.extractedText=bytes=\(Seed.secret.utf8.count) sha256=\(textHash)"))
        let fileHash = SyncLabExport.sha256(Data([1, 2, 3]))
        #expect(dump.text.contains("DocumentFile.pdfData=bytes=3 sha256=\(fileHash) layer=no"))
        let thumbnailHash = SyncLabExport.sha256(Data([9, 9]))
        #expect(dump.text.contains("DocumentThumbnail.imageData=bytes=2 sha256=\(thumbnailHash)"))
    }

    /// Dates are whole milliseconds: a date and the same date plus 0.4 ms give one dump, plus 0.6 ms another (B2).
    @Test func datesAreComparedAtMillisecondPrecision() throws {
        let exact = try dump(seed: 4)
        let below = try dump(seed: 4, dateOffset: 0.0004)
        let above = try dump(seed: 4, dateOffset: 0.0006)
        #expect(below.text == exact.text)
        #expect(above.hash != exact.hash)
        #expect(SyncLabExport.milliseconds(Date(timeIntervalSince1970: 2)) == "2000")
        #expect(SyncLabExport.milliseconds(Date(timeIntervalSince1970: -2.0004)) == "-2000")
        #expect(SyncLabExport.milliseconds(nil) == "nil")
    }

    /// Truncating instead (for a CloudKit that truncates, review B N6 of PR pklnx/dokumentum-legacy#155): 0.6 ms below the next millisecond
    /// gives the same dump as the whole millisecond, and the first line names the mode.
    @Test func truncatedDatesDropTheSubMillisecondPart() throws {
        func make(_ offset: TimeInterval) throws -> SyncLabExport.Dump {
            let container = try makeInMemoryContainer()
            var generator = SplitMix64(seed: 4)
            try Seed.insert(into: container, order: &generator, dateOffset: offset)
            return try SyncLabExport.make(container: container, defaultsSuite: suite.name, dates: .towardZero)
        }
        let exact = try make(0)
        #expect(try make(0.0006).text == exact.text)
        #expect(try make(0.0011).hash != exact.hash)
        #expect(exact.text.hasPrefix("dump sha256=\(exact.hash) dates=towardZero\n"))
        #expect(SyncLabExport.DateRounding.towardZero.string(Date(timeIntervalSince1970: 2.0009)) == "2000")
        #expect(SyncLabExport.DateRounding.nearest.string(Date(timeIntervalSince1970: 2.0009)) == "2001")
    }

    /// Every attribute and relationship of every entity of the newest schema (`newestModel()`, V5 now), read from the
    /// model as `SchemaDump` reads it, has a line in the dump: a field added later cannot drop out of the comparison
    /// unnoticed.
    @Test func everyFieldOfTheSchemaIsInTheDump() throws {
        let dump = try dump(seed: 5)
        let model = try Self.newestModel()
        var fields = 0
        for entity in model.entities {
            let name = try #require(entity.name)
            #expect(SyncLabExport.entityNames.contains(name), "\(name) is not dumped")
            for property in entity.propertiesByName.keys {
                fields += 1
                #expect(dump.text.contains("\n  \(name).\(property)="), "\(name).\(property) is missing")
            }
        }
        #expect(model.entities.count == SyncLabExport.entityNames.count)
        #expect(fields > 50)
    }

    /// Relationships appear as `instanceID`s, to-many sorted; strings are quoted with their escapes; the device-local
    /// section comes last and is not hashed.
    @Test func referencesStringsAndTheLocalSection() throws {
        let dump = try dump(seed: 6)
        #expect(
            dump.text.contains(
                "Document.tags=[00000000-0000-0000-0000-000000000107,00000000-0000-0000-0000-000000000108]"))
        #expect(dump.text.contains("Tag.parent=00000000-0000-0000-0000-000000000107"))
        #expect(dump.text.contains(#"Document.title="Rechnung \"März\"\n2026""#))
        #expect(dump.text.contains("Correspondent.mergedIntoID=00000000-0000-0000-0000-000000000009"))

        let defaults = try #require(UserDefaults(suiteName: suite.name))
        defer { suite.remove() }
        defaults.set(true, forKey: ProcessingRequeue.flagKey)
        let container = try makeInMemoryContainer()
        var generator = SplitMix64(seed: 6)
        try Seed.insert(into: container, order: &generator)
        let withFlag = try SyncLabExport.make(container: container, defaultsSuite: suite.name)
        #expect(withFlag.hash == dump.hash, "a device-local value changed the hash")
        #expect(withFlag.text.contains("device requeueDone=true"))
        let local = try #require(withFlag.text.range(of: "== Device-local values (not hashed)"))
        #expect(withFlag.text[local.upperBound...].contains("device requeueDone=true"))

        // The trash purge's sightings (pklnx/dokumentum-legacy#16, part 1b) are device-local too: listed there, outside every hash.
        let trashed = UUID(uuidString: "00000000-0000-0000-0000-000000000102")!
        let (deletedAt, firstSeen) = (Seed.base.addingTimeInterval(20), Seed.base.addingTimeInterval(30))
        TrashSightings(defaultsSuite: suite.name).replace(with: [
            TrashSighting.Key(instanceID: trashed, deletedAt: deletedAt): firstSeen
        ])
        let withSighting = try SyncLabExport.make(container: container, defaultsSuite: suite.name)
        #expect(withSighting.hash == dump.hash, "a trash sighting changed the hash")
        #expect(withSighting.entityHashes == dump.entityHashes)
        let sighting =
            "trashSighting \(trashed.uuidString) deletedAt=\(SyncLabExport.milliseconds(deletedAt)) "
            + "firstSeen=\(SyncLabExport.milliseconds(firstSeen))"
        let localPart = try #require(withSighting.text.range(of: "== Device-local values (not hashed)"))
        #expect(withSighting.text[localPart.upperBound...].contains(sighting), "the trash sighting is not listed")

        // The dedupe's sightings (pklnx/dokumentum-legacy#363): the group `id`, the fingerprint's first 12 characters and the first sighting,
        // with their store, outside every hash.
        let group = UUID(uuidString: "00000000-0000-0000-0000-000000000201")!
        let fingerprint = String(repeating: "ab", count: 32)
        DedupeSightings(defaultsSuite: suite.name, storeIdentifier: "STORE-1").replace(with: [
            group: DedupeSighting(fingerprint: fingerprint, firstSeen: firstSeen)
        ])
        let withDedupe = try SyncLabExport.make(container: container, defaultsSuite: suite.name)
        #expect(withDedupe.hash == dump.hash, "a dedupe sighting changed the hash")
        let dedupeLocal = try #require(withDedupe.text.range(of: "== Device-local values (not hashed)"))
        let tail = withDedupe.text[dedupeLocal.upperBound...]
        #expect(tail.contains("dedupeSightings store=\"STORE-1\"\n"), "the dedupe sightings' store is not listed")
        #expect(
            tail.contains(
                "dedupeSighting \(group.uuidString) fingerprint=abababababab "
                    + "firstSeen=\(SyncLabExport.milliseconds(firstSeen))\n"), "the dedupe sighting is not listed")
    }

    /// The values schema V2–V5 added, one of each kind, in the dump's formats: an archive serial number, a favorite,
    /// a multi-line note with quotes (escaped, never in raw form), a deadline with its days and dates (whole
    /// milliseconds), a matching rule, a saved view with its filter, and the copy-order token (pklnx/dokumentum-legacy#335) of every
    /// entity that has one, or `nil` for a row without it.
    @Test func theValuesOfV2ToV5AppearInTheDumpsFormats() throws {
        let dump = try dump(seed: 8)
        let ms = { (seconds: TimeInterval) in SyncLabExport.milliseconds(Seed.base.addingTimeInterval(seconds)) }
        for line in [
            "Document.archiveSerialNumber=42",
            "Document.isFavorite=true",
            #"Document.notes="Zeile \"eins\"\nZeile zwei""#,
            #"Document.deadlineDay="2026-03-31""#,
            #"Document.deadlineLabel="Kündigung""#,
            "Document.deadlineSetAt=\(ms(7))",
            "Document.deadlineDoneAt=\(ms(8))",
            #"Document.deadlineDismissedDay="2026-03-01""#,
            #"Tag.matchModeRaw="any""#,
            #"Tag.matchPattern="Strom Gas""#,
            #"Correspondent.matchPattern="Stadtwerke Musterstadt""#,
            #"DocumentType.matchPattern="Rechnung\\s+Nr""#,
            "record 00000000-0000-0000-0000-000000000112",
            #"SavedView.name="SyncLab Strom""#,
            #"SavedView.filter="{\"tags\":[\"SyncLab-X\"],\"text\":\"Strom\"}""#,
            "SavedView.sortOrder=1024",
            "SavedView.createdAt=\(ms(0))",
            "Document.tiebreaker=00000000-0000-0000-0000-000000000201",
            "Tag.tiebreaker=00000000-0000-0000-0000-000000000207",
            "Tag.tiebreaker=00000000-0000-0000-0000-000000000208",
            "Correspondent.tiebreaker=00000000-0000-0000-0000-000000000209",
            "Correspondent.tiebreaker=00000000-0000-0000-0000-000000000210",
            "DocumentType.tiebreaker=00000000-0000-0000-0000-000000000211",
            "SavedView.tiebreaker=00000000-0000-0000-0000-000000000212",
            "Document.tiebreaker=nil",
        ] {
            #expect(dump.text.contains(line), "missing: \(line)")
        }
        #expect(dump.text.contains("Document.deadlineSetAt=nil"), "the second document has no deadline")
        #expect(!dump.text.contains(Seed.note), "the note appears unescaped")
        #expect(dump.text.contains("entity SavedView records=1 sha256="))
    }

    /// The layer marker of a PDF that carries `DokumentumTextLayer` in its Info dictionary, whatever its value.
    @Test func theLayerMarkerIsRead() throws {
        #expect(!SyncLabExport.hasLayerMarker(SyntheticPDF.make(pages: [["Seite"]])))
        #expect(SyncLabExport.hasLayerMarker(Self.minimalPDF(info: "/\(TextLayer.markerKey) (1)")))
        #expect(!SyncLabExport.hasLayerMarker(Self.minimalPDF(info: "/Title (x)")))
        #expect(!SyncLabExport.hasLayerMarker(Data("not a pdf".utf8)))
    }

    /// A one-page PDF with the given Info dictionary entries, written by hand with a correct cross-reference table.
    static func minimalPDF(info: String) -> Data {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>", "<< \(info) >>",
        ]
        var text = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { text += String(format: "%010ld 00000 n \n", offset) }
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 4 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(text.utf8)
    }
}
