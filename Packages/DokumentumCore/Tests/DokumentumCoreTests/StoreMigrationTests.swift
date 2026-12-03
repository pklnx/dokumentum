import CoreData
import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

/// Every store opens through `DokumentumMigrationPlan`. **The template for later versions:** schema version N
/// adds a test that writes a store with V(N-1) (`writeEveryAttribute` with `DokumentumSchemaV<N-1>.models`) and opens
/// it with V(N) (through a plan cut to V(N-1) once V(N+1) exists, `PlanUpToV4`), the V1 test's counts grow by V(N)'s
/// fields (it opens V1 with the current version, through every stage), and the round trip moves to V(N).
struct StoreMigrationTests {
    /// Large enough for external storage (Core Data moves binary data over about 100 KB into a file).
    static let pdf = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    static let image = Data((0..<150_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    static let text = String(repeating: "Rechnung über 42,00 € ", count: 200)
    static let date = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// One record of every entity, every field set to a value other than its default, and every relationship.
    static func writeEveryField(into context: ModelContext) throws {
        let correspondent = Correspondent(name: "Stadtwerke", createdAt: date)
        correspondent.mergedIntoID = nil
        correspondent.matchModeRaw = "any"
        correspondent.matchPattern = "Stadtwerke „Stadtwerke Musterstadt“"
        let tombstone = Correspondent(name: "Stadtwerke ", createdAt: date.addingTimeInterval(1))
        tombstone.mergedIntoID = correspondent.id
        tombstone.mergedAt = date.addingTimeInterval(2)
        tombstone.matchModeRaw = "fuzzy"
        tombstone.matchPattern = "from a newer build"
        let type = DocumentType(name: "Rechnung", createdAt: date)
        type.matchModeRaw = "regex"
        type.matchPattern = #"IBAN\s*DE\d{20}"#
        let parent = DokumentumCore.Tag(name: "Haus", createdAt: date)
        parent.colorHex = "#FF0000"
        parent.matchModeRaw = "all"
        parent.matchPattern = "Haus Grundsteuer"
        let child = DokumentumCore.Tag(name: "Strom", createdAt: date.addingTimeInterval(3))
        child.mergedAt = date.addingTimeInterval(4)
        child.mergedIntoID = UUID()
        child.parent = parent
        child.matchModeRaw = "exact"
        child.matchPattern = "Stadtwerke Strom"

        let document = Document(title: "Stromrechnung", createdAt: date)
        document.modifiedAt = date.addingTimeInterval(10)
        document.documentDate = date.addingTimeInterval(-86_400)
        document.isInbox = false
        document.pageCount = 3
        document.fileSize = pdf.count
        document.textSourceRaw = "vision"
        document.processingStateRaw = "done"
        document.processingDeviceID = "device-A"
        document.processingClaimedAt = date.addingTimeInterval(5)
        document.contentHash = String(repeating: "ab", count: 32)
        document.originalFileName = "strom.pdf"
        document.sourceRaw = "scan"
        document.deletedAt = date.addingTimeInterval(20)
        document.deadlineDay = "2026-11-27T14:00"
        document.deadlineLabel = "Zahlen „bis Freitag“"
        document.deadlineSetAt = date.addingTimeInterval(30)
        document.deadlineDoneAt = date.addingTimeInterval(40)
        document.deadlineDismissedDay = "2026-12-15"
        document.notes = "**Bezahlt** am 3. Dezember.\nSiehe [Konto](https://bank.example/konto) – „Müller“"
        document.isFavorite = true
        document.archiveSerialNumber = 42
        let file = DocumentFile(documentID: document.id, pdfData: pdf, createdAt: date)
        let thumbnail = DocumentThumbnail(documentID: document.id, imageData: image, createdAt: date)
        let text = DocumentText(documentID: document.id, extractedText: text, createdAt: date)
        for model in [correspondent, tombstone] as [any PersistentModel] { context.insert(model) }
        let savedView = SavedView(
            name: "Strom „2026“", filter: #"{"text":"strom","tokens":[{"kind":"inbox"}],"v":1}"#, sortOrder: 2_048,
            createdAt: date.addingTimeInterval(50))
        for model in [type, parent, child, document, file, thumbnail, text, savedView] as [any PersistentModel] {
            context.insert(model)
        }
        document.correspondent = correspondent
        document.documentType = type
        document.tags = [parent, child]
        document.file = file
        document.thumbnail = thumbnail
        document.text = text
        // An unlinked file that names a document not here: an orphan survives a round trip too.
        context.insert(DocumentFile(documentID: UUID(), pdfData: Data([1, 2, 3]), createdAt: date))
        try context.save()
    }

    /// Every record of every entity with every field, keyed by `instanceID`, relationships as `instanceID`s.
    static func dump(_ context: ModelContext) throws -> [String] {
        func ids<T>(_ items: [T]?, _ key: (T) -> UUID) -> String {
            (items ?? []).map { key($0).uuidString }.sorted().joined(separator: ",")
        }
        var lines: [String] = []
        for d in try context.fetch(FetchDescriptor<Document>()) {
            lines.append(
                "Document \(d.instanceID) id=\(d.id) title=\(d.title) created=\(d.createdAt) modified=\(d.modifiedAt) "
                    + "date=\(d.documentDate) inbox=\(d.isInbox) pages=\(d.pageCount) size=\(d.fileSize) "
                    + "textSource=\(d.textSourceRaw) state=\(d.processingStateRaw) device=\(d.processingDeviceID) "
                    + "claimed=\(String(describing: d.processingClaimedAt)) hash=\(d.contentHash) "
                    + "name=\(d.originalFileName) source=\(d.sourceRaw) deleted=\(String(describing: d.deletedAt)) "
                    + "deadlineDay=\(d.deadlineDay) deadlineLabel=\(d.deadlineLabel) "
                    + "deadlineSetAt=\(String(describing: d.deadlineSetAt)) "
                    + "deadlineDoneAt=\(String(describing: d.deadlineDoneAt)) "
                    + "deadlineDismissedDay=\(d.deadlineDismissedDay) "
                    + "notes=\(d.notes) favorite=\(d.isFavorite) asn=\(d.archiveSerialNumber) "
                    + "correspondent=\(String(describing: d.correspondent?.instanceID)) "
                    + "type=\(String(describing: d.documentType?.instanceID)) tags=\(ids(d.tags) { $0.instanceID }) "
                    + "file=\(String(describing: d.file?.instanceID)) "
                    + "thumbnail=\(String(describing: d.thumbnail?.instanceID)) "
                    + "text=\(String(describing: d.text?.instanceID)) "
                    + "tiebreaker=\(String(describing: d.tiebreaker))")
        }
        for f in try context.fetch(FetchDescriptor<DocumentFile>()) {
            lines.append(
                "DocumentFile \(f.instanceID) id=\(f.id) created=\(f.createdAt) documentID=\(String(describing: f.documentID)) "
                    + "data=\(f.pdfData.map { "\($0.count) \($0.hashValue)" } ?? "nil") "
                    + "document=\(String(describing: f.document?.instanceID))")
        }
        for t in try context.fetch(FetchDescriptor<DocumentThumbnail>()) {
            lines.append(
                "DocumentThumbnail \(t.instanceID) id=\(t.id) created=\(t.createdAt) "
                    + "documentID=\(String(describing: t.documentID)) "
                    + "data=\(t.imageData.map { "\($0.count) \($0.hashValue)" } ?? "nil") "
                    + "document=\(String(describing: t.document?.instanceID))")
        }
        for t in try context.fetch(FetchDescriptor<DocumentText>()) {
            lines.append(
                "DocumentText \(t.instanceID) id=\(t.id) created=\(t.createdAt) "
                    + "documentID=\(String(describing: t.documentID)) text=\(t.extractedText.count) \(t.extractedText.hashValue) "
                    + "document=\(String(describing: t.document?.instanceID))")
        }
        for t in try context.fetch(FetchDescriptor<DokumentumCore.Tag>()) {
            lines.append(
                "Tag \(t.instanceID) id=\(t.id) name=\(t.name) color=\(t.colorHex) created=\(t.createdAt) "
                    + "mergedInto=\(String(describing: t.mergedIntoID)) mergedAt=\(String(describing: t.mergedAt)) "
                    + "mode=\(t.matchModeRaw) pattern=\(t.matchPattern) "
                    + "parent=\(String(describing: t.parent?.instanceID)) children=\(ids(t.children) { $0.instanceID }) "
                    + "documents=\(ids(t.documents) { $0.instanceID }) "
                    + "tiebreaker=\(String(describing: t.tiebreaker))")
        }
        for c in try context.fetch(FetchDescriptor<Correspondent>()) {
            lines.append(
                "Correspondent \(c.instanceID) id=\(c.id) name=\(c.name) created=\(c.createdAt) "
                    + "mergedInto=\(String(describing: c.mergedIntoID)) mergedAt=\(String(describing: c.mergedAt)) "
                    + "mode=\(c.matchModeRaw) pattern=\(c.matchPattern) "
                    + "documents=\(ids(c.documents) { $0.instanceID }) "
                    + "tiebreaker=\(String(describing: c.tiebreaker))")
        }
        for t in try context.fetch(FetchDescriptor<DocumentType>()) {
            lines.append(
                "DocumentType \(t.instanceID) id=\(t.id) name=\(t.name) created=\(t.createdAt) "
                    + "mergedInto=\(String(describing: t.mergedIntoID)) mergedAt=\(String(describing: t.mergedAt)) "
                    + "mode=\(t.matchModeRaw) pattern=\(t.matchPattern) "
                    + "documents=\(ids(t.documents) { $0.instanceID }) "
                    + "tiebreaker=\(String(describing: t.tiebreaker))")
        }
        for v in try context.fetch(FetchDescriptor<SavedView>()) {
            lines.append(
                "SavedView \(v.instanceID) id=\(v.id) created=\(v.createdAt) name=\(v.name) "
                    + "sortOrder=\(v.sortOrder) filter=\(v.filter) tiebreaker=\(String(describing: v.tiebreaker))")
        }
        return lines.sorted()
    }

    /// Round trip of the current version on disk: everything written, the rule fields of V2, the deadline fields of V3,
    /// V4's notes, favorite flag, serial number and saved view, and V5's tokens included, come back after the store is
    /// closed and reopened through the migration plan, the external-storage blobs included.
    @Test func everyFieldSurvivesAReopen() throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "RoundTrip.store")
        let written: [String]
        do {
            let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
            let context = ModelContext(container)
            try Self.writeEveryField(into: context)
            written = try Self.dump(ModelContext(container))
        }
        let reopened = try TestSupport.makeContainerOnDisk(at: url)
        let read = try Self.dump(ModelContext(reopened))
        #expect(read == written)
        #expect(written.count == 11)
        // The five records with a rule hold both of its fields, so a rule field that is not stored fails here.
        let rules = written.filter { $0.contains(" mode=") && !$0.contains(" mode= ") && !$0.contains(" pattern= ") }
        #expect(rules.count == 5, "\(rules)")
        // The document holds all five deadline fields with values, so a deadline field that is not stored fails here.
        let document = try #require(written.first { $0.hasPrefix("Document ") })
        for field in [
            "deadlineDay=2026-11-27T14:00 ", "deadlineLabel=Zahlen „bis Freitag“ ",
            "deadlineSetAt=Optional(", "deadlineDoneAt=Optional(", "deadlineDismissedDay=2026-12-15 ",
        ] {
            #expect(document.contains(field), "\(field)")
        }
        // The document holds V4's three fields with values, and the saved view all six of its fields.
        for field in [
            "notes=**Bezahlt** am 3. Dezember.\nSiehe [Konto](https://bank.example/konto) – „Müller“ ",
            "favorite=true ",
            "asn=42 ",
        ] {
            #expect(document.contains(field), "\(field)")
        }
        let savedView = try #require(written.first { $0.hasPrefix("SavedView ") })
        for field in [
            "name=Strom „2026“ ", "sortOrder=2048 ", #"filter={"text":"strom","tokens":[{"kind":"inbox"}],"v":1}"#,
            "created=\(Self.date.addingTimeInterval(50)) ",
        ] {
            #expect(savedView.contains(field), "\(field)")
        }
        // The seven rows of the five entities with a token (the document, two tags, two correspondents, the type and
        // the saved view) hold it in the dump (V5, pklnx/dokumentum-legacy#335), each with a value, never `nil`. A token that is not stored
        // fails this count; one that changes on the reopen fails the comparison above.
        let withToken = written.filter { $0.contains(" tiebreaker=Optional(") }
        #expect(withToken.count == 7, "\(written)")
        // The blobs went to external storage, so the round trip covered that path.
        let externalFolder = url.deletingLastPathComponent().appending(path: ".RoundTrip_SUPPORT/_EXTERNAL_DATA")
        let external = try FileManager.default.contentsOfDirectory(atPath: externalFolder.path)
        #expect(external.count == 2)
        let file = try #require(
            try ModelContext(reopened).fetch(FetchDescriptor<DocumentFile>()).first { $0.document != nil })
        #expect(file.pdfData == Self.pdf)
        let text = try #require(try ModelContext(reopened).fetch(FetchDescriptor<DocumentText>()).first)
        #expect(text.extractedText == Self.text)

        // V4's read accessors on the reopened records (review B of pklnx/dokumentum-legacy#249, B1): the number and the criteria read through
        // their read rules, from the stored fields.
        let context = ModelContext(reopened)
        let reopenedDocument = try #require(try context.fetch(FetchDescriptor<Document>()).first)
        #expect(reopenedDocument.serialNumber?.value == 42)
        let reopenedView = try #require(try context.fetch(FetchDescriptor<SavedView>()).first)
        #expect(reopenedView.savedFilter == .filter(try #require(SavedViewCriteria(text: "strom", tokens: [.inbox]))))
        // A stored number outside the range (another build) reads as none, and reading leaves it stored.
        reopenedDocument.archiveSerialNumber = 1_000_000
        try context.save()
        let outOfRange = try #require(try ModelContext(reopened).fetch(FetchDescriptor<Document>()).first)
        #expect(outOfRange.serialNumber == nil)
        #expect(outOfRange.archiveSerialNumber == 1_000_000)
    }

    /// A store written by Core Data with the V1 model, as another build or device writes it, opens through the
    /// migration plan with its data (in the current version, through every stage).
    @Test func aCoreDataV1StoreOpensThroughThePlan() throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "CoreData-V1.store")
        let documentID = UUID()
        try Self.writeCoreDataStore(at: url, models: DokumentumSchemaV1.models, documentID: documentID)

        let container = try TestSupport.makeContainerOnDisk(at: url)
        let documents = try ModelContext(container).fetch(FetchDescriptor<Document>())
        let document = try #require(documents.first)
        #expect(documents.count == 1)
        #expect(document.id == documentID)
        #expect(document.title == "Reisepass")
        #expect(document.tags?.map(\.name) == ["Ausweise"])
        #expect(document.text?.extractedText == "Bundesrepublik")
        #expect(document.text?.documentID == documentID)
        #expect(document.isInbox, "the default written by the model")
    }

    /// V1 → current (pklnx/dokumentum-legacy#10, part 1a; through every stage since pklnx/dokumentum-legacy#12, part 1, review N2): a store written with V1's model,
    /// every attribute of every entity set to a value other than its default and every relationship set, opens with the
    /// current version through the migration plan, V1 → V2 → V3 → V4 → V5. Every V1 value and link is kept, and every
    /// field a later version adds reads its default: V2's rule fields `""`, so no rule; V3's deadline fields `""` and
    /// `nil`, so no deadline; V4's notes `""`, favorite `false` and serial number `0`, so none; V5's `tiebreaker`
    /// `nil`, so no token. This is the path of a device whose
    /// Development store is still V1 (release.md, M1).
    ///
    /// SwiftData opens such a store even when V1 is missing from the plan: it then infers the same lightweight
    /// migration (measured on pklnx/dokumentum-legacy#198; probe P-1 of pklnx/dokumentum-legacy#10's plan found the same for a model changed in place). So this
    /// test checks what the open keeps, not that the stage is listed; `SchemaTests` pins the versions and stages.
    @Test func aV1StoreWithEveryFieldOpensWithTheCurrentVersion() throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "EveryField-V1.store")
        let v1 = try #require(NSManagedObjectModel.makeManagedObjectModel(for: DokumentumSchemaV1.models))
        let written = try Self.writeEveryAttribute(at: url, model: v1)
        try Self.expectEveryRecordAndRelationship(in: written, of: v1)

        let container = try TestSupport.makeContainerOnDisk(at: url)
        let context = ModelContext(container)
        #expect(ArchiveStore.schema.version == Schema.Version(5, 0, 0))
        // Read through the typealiases (the current version): the V1 values are there, the rule fields read as no
        // rule, the deadline fields as no deadline, V4's fields as no note, no favorite and no number, and V5's as no
        // token.
        let tags = try context.fetch(FetchDescriptor<DokumentumCore.Tag>())
        let correspondents = try context.fetch(FetchDescriptor<Correspondent>())
        let types = try context.fetch(FetchDescriptor<DocumentType>())
        #expect(tags.count == 2 && correspondents.count == 1 && types.count == 1)
        #expect(Set(tags.map(\.name)) == ["Tag.name 1 ü", "Tag.name 2 ü"])
        #expect(correspondents.map(\.name) == ["Correspondent.name 1 ü"])
        let rules =
            tags.map { [$0.matchModeRaw, $0.matchPattern] } + correspondents.map { [$0.matchModeRaw, $0.matchPattern] }
            + types.map { [$0.matchModeRaw, $0.matchPattern] }
        #expect(rules == Array(repeating: ["", ""], count: 4))
        let modes = tags.map(\.matchMode) + correspondents.map(\.matchMode) + types.map(\.matchMode)
        #expect(modes == [.none, .none, .none, .none])
        let document = try #require(try context.fetch(FetchDescriptor<Document>()).first)
        #expect(document.correspondent?.name == "Correspondent.name 1 ü")
        #expect(document.tags?.count == 2)
        #expect(document.title == "Document.title 1 ü")
        #expect(document.deadline == nil && document.dismissedSuggestionDay == nil)
        #expect(document.notes == "" && !document.isFavorite && document.archiveSerialNumber == 0)
        #expect(document.serialNumber == nil)
        #expect(try context.fetchCount(FetchDescriptor<SavedView>()) == 0)
        #expect(
            ([document.tiebreaker] + tags.map(\.tiebreaker) + correspondents.map(\.tiebreaker)
                + types.map(\.tiebreaker)).allSatisfy { $0 == nil })

        // Every V1 attribute and relationship, read again with the current model's Core Data form: unchanged.
        let current = try #require(
            NSManagedObjectModel.makeManagedObjectModel(for: DokumentumMigrationPlan.current.models))
        let read = try Self.readEveryAttribute(at: url, model: current, keeping: v1)
        #expect(read.kept == written)
        #expect(
            read.added.count == 21,
            """
            V2: two fields on two tags, one correspondent and one type; V3: five on the document; V4: three; \
            V5: one on each of the four rows (a V1 store has no saved view): \(read.added)
            """
        )
        try Self.expectDefaults(read.added, in: current)
        #expect(
            Self.fields(of: read.added) == [
                "Tag.matchModeRaw", "Tag.matchPattern", "Correspondent.matchModeRaw", "Correspondent.matchPattern",
                "DocumentType.matchModeRaw", "DocumentType.matchPattern", "Document.deadlineDay",
                "Document.deadlineLabel", "Document.deadlineSetAt", "Document.deadlineDoneAt",
                "Document.deadlineDismissedDay", "Document.notes", "Document.isFavorite",
                "Document.archiveSerialNumber", "Document.tiebreaker", "Tag.tiebreaker", "Correspondent.tiebreaker",
                "DocumentType.tiebreaker",
            ])
    }

    /// V2 → V3 (pklnx/dokumentum-legacy#12, part 1): a store written with V2's model, every attribute set to a value other than its default
    /// and every relationship set, opens with V3 through the migration plan's first two stages (`PlanUpToV3`; since V4
    /// the full plan would open it as the current version, which `aV2StoreWithEveryFieldOpensWithTheCurrentVersion`
    /// covers). Every V2 value and link is kept, the rule fields included, and the five deadline fields read their
    /// defaults (`""` and `nil`), so no deadline.
    @Test func aV2StoreWithEveryFieldOpensWithV3() throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "EveryField-V2.store")
        let v2 = try #require(NSManagedObjectModel.makeManagedObjectModel(for: DokumentumSchemaV2.models))
        let written = try Self.writeEveryAttribute(at: url, model: v2)
        try Self.expectEveryRecordAndRelationship(in: written, of: v2)
        #expect(written.contains { $0.hasSuffix(" matchPattern=\"Tag.matchPattern 1 ü\"") }, "V2's rule fields")

        let v3Schema = Schema(versionedSchema: DokumentumSchemaV3.self)
        let container = try TestSupport.openTestContainer(for: v3Schema, migrationPlan: PlanUpToV3.self, at: url)
        let context = ModelContext(container)
        // Read with V3's models: the V2 values are there, and there is no deadline.
        let tags = try context.fetch(FetchDescriptor<DokumentumSchemaV3.Tag>())
        #expect(Set(tags.map(\.matchPattern)) == ["Tag.matchPattern 1 ü", "Tag.matchPattern 2 ü"])
        let type = try #require(try context.fetch(FetchDescriptor<DokumentumSchemaV3.DocumentType>()).first)
        #expect(
            type.matchModeRaw == "DocumentType.matchModeRaw 1 ü"
                && MatchMode(storedValue: type.matchModeRaw) == .unknown)
        let document = try #require(try context.fetch(FetchDescriptor<DokumentumSchemaV3.Document>()).first)
        #expect(document.title == "Document.title 1 ü")
        #expect(document.tags?.count == 2)
        #expect(DeadlineDay(storedValue: document.deadlineDay) == nil)
        #expect([document.deadlineDay, document.deadlineLabel, document.deadlineDismissedDay] == ["", "", ""])
        #expect(document.deadlineSetAt == nil && document.deadlineDoneAt == nil)

        // Every V2 attribute and relationship, read again with V3's Core Data form: unchanged.
        let v3 = try #require(NSManagedObjectModel.makeManagedObjectModel(for: DokumentumSchemaV3.models))
        let read = try Self.readEveryAttribute(at: url, model: v3, keeping: v2)
        #expect(read.kept == written)
        #expect(read.added.count == 5, "five fields on the one document: \(read.added)")
        try Self.expectDefaults(read.added, in: v3)
        #expect(
            Self.fields(of: read.added) == [
                "Document.deadlineDay", "Document.deadlineLabel", "Document.deadlineSetAt", "Document.deadlineDoneAt",
                "Document.deadlineDismissedDay",
            ])
    }

    /// V2 → current (pklnx/dokumentum-legacy#14, part 1): a real V2 store reaches the current version through both later stages, so every
    /// older version opens with the current one by a test of its own (V1 above; the V3 and V4 tests below pin the next
    /// stage instead, so no V3 store opens with the current version in a test of its own). Every V2 value and link is
    /// kept, and V3's, V4's and V5's fields read their defaults.
    @Test func aV2StoreWithEveryFieldOpensWithTheCurrentVersion() throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "EveryField-V2-current.store")
        let v2 = try #require(NSManagedObjectModel.makeManagedObjectModel(for: DokumentumSchemaV2.models))
        let written = try Self.writeEveryAttribute(at: url, model: v2)
        try Self.expectEveryRecordAndRelationship(in: written, of: v2)

        let container = try TestSupport.makeContainerOnDisk(at: url)
        let context = ModelContext(container)
        #expect(ArchiveStore.schema.version == Schema.Version(5, 0, 0))
        let document = try #require(try context.fetch(FetchDescriptor<Document>()).first)
        #expect(document.title == "Document.title 1 ü")
        #expect(document.deadline == nil)
        #expect(document.notes == "" && !document.isFavorite && document.serialNumber == nil)
        #expect(document.tiebreaker == nil)
        #expect(try context.fetchCount(FetchDescriptor<SavedView>()) == 0)

        let current = try #require(
            NSManagedObjectModel.makeManagedObjectModel(for: DokumentumMigrationPlan.current.models))
        let read = try Self.readEveryAttribute(at: url, model: current, keeping: v2)
        #expect(read.kept == written)
        #expect(
            read.added.count == 13,
            """
            V3: five fields on the document; V4: three; \
            V5: one on each of the document, the two tags, the correspondent and the type: \(read.added)
            """
        )
        try Self.expectDefaults(read.added, in: current)
        #expect(
            Self.fields(of: read.added) == [
                "Document.deadlineDay", "Document.deadlineLabel", "Document.deadlineSetAt", "Document.deadlineDoneAt",
                "Document.deadlineDismissedDay", "Document.notes", "Document.isFavorite",
                "Document.archiveSerialNumber", "Document.tiebreaker", "Tag.tiebreaker", "Correspondent.tiebreaker",
                "DocumentType.tiebreaker",
            ])
    }

    /// V3 → V4 (pklnx/dokumentum-legacy#14 and pklnx/dokumentum-legacy#15, part 1): a store written with V3's model, every attribute set to a value other than its
    /// default and every relationship set, opens with V4 through the migration plan's first three stages (`PlanUpToV4`;
    /// since V5 the full plan would open it as V5, and the opened store can no longer be read with V4's models, error
    /// 134100, measured on pklnx/dokumentum-legacy#335). Every V3 value and link is kept, the deadline fields included; the three new document
    /// fields read their defaults (`""`, `false`, `0`), so no note, no favorite and no number; and there is no
    /// `SavedView` record.
    @Test func aV3StoreWithEveryFieldOpensWithV4() throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "EveryField-V3.store")
        let v3 = try #require(NSManagedObjectModel.makeManagedObjectModel(for: DokumentumSchemaV3.models))
        let written = try Self.writeEveryAttribute(at: url, model: v3)
        try Self.expectEveryRecordAndRelationship(in: written, of: v3)
        #expect(written.contains { $0.hasSuffix(" deadlineDay=\"Document.deadlineDay 1 ü\"") }, "V3's deadline fields")

        let v4Schema = Schema(versionedSchema: DokumentumSchemaV4.self)
        let container = try TestSupport.openTestContainer(for: v4Schema, migrationPlan: PlanUpToV4.self, at: url)
        let context = ModelContext(container)
        // Read with V4's models: the V3 values are there, and V4's fields are at their defaults.
        let document = try #require(try context.fetch(FetchDescriptor<DokumentumSchemaV4.Document>()).first)
        #expect(document.title == "Document.title 1 ü")
        #expect(document.tags?.count == 2)
        #expect(document.deadlineLabel == "Document.deadlineLabel 1 ü")
        #expect(document.deadlineSetAt != nil && document.deadlineDoneAt != nil)
        #expect(document.notes == "")
        #expect(!document.isFavorite)
        #expect(document.archiveSerialNumber == 0 && SerialNumber(storedValue: document.archiveSerialNumber) == nil)
        #expect(try context.fetchCount(FetchDescriptor<DokumentumSchemaV4.SavedView>()) == 0)

        // Every V3 attribute and relationship, read again with V4's Core Data form: unchanged.
        let v4 = try #require(NSManagedObjectModel.makeManagedObjectModel(for: DokumentumSchemaV4.models))
        let read = try Self.readEveryAttribute(at: url, model: v4, keeping: v3)
        #expect(read.kept == written)
        #expect(read.added.count == 3, "three fields on the one document: \(read.added)")
        try Self.expectDefaults(read.added, in: v4)
        #expect(
            Self.fields(of: read.added) == ["Document.notes", "Document.isFavorite", "Document.archiveSerialNumber"])
    }

    /// V4 → V5 (pklnx/dokumentum-legacy#335, part 1a of #32): a store written with V4's model, every attribute set to a value other than its
    /// default and every relationship set, opens with V5 through the full migration plan, as a device's store does when
    /// the build updates. Every V4 value and link is kept, the notes, the favorite flag, the serial number and the
    /// saved view included, and every migrated row, the saved view too, reads `tiebreaker == nil`: a token is never
    /// made up for a row that has none, because two devices would each make their own. A row created after the open
    /// gets one.
    @Test func aV4StoreWithEveryFieldOpensWithV5() throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "EveryField-V4.store")
        let v4 = try #require(NSManagedObjectModel.makeManagedObjectModel(for: DokumentumSchemaV4.models))
        let written = try Self.writeEveryAttribute(at: url, model: v4)
        try Self.expectEveryRecordAndRelationship(in: written, of: v4)
        #expect(written.contains { $0.hasSuffix(" notes=\"Document.notes 1 ü\"") }, "V4's fields")
        #expect(written.contains { $0.hasPrefix("SavedView ") && $0.contains(" filter=") }, "V4's saved view")

        let container = try TestSupport.makeContainerOnDisk(at: url)
        let context = ModelContext(container)
        #expect(ArchiveStore.schema.version == Schema.Version(5, 0, 0))
        // Read through the typealiases (V5): the V4 values are there, and every token is `nil`.
        let document = try #require(try context.fetch(FetchDescriptor<Document>()).first)
        #expect(document.title == "Document.title 1 ü")
        #expect(document.notes == "Document.notes 1 ü")
        #expect(document.tags?.count == 2)
        let tags = try context.fetch(FetchDescriptor<DokumentumCore.Tag>())
        let correspondents = try context.fetch(FetchDescriptor<Correspondent>())
        let types = try context.fetch(FetchDescriptor<DocumentType>())
        let views = try context.fetch(FetchDescriptor<SavedView>())
        #expect(tags.count == 2 && correspondents.count == 1 && types.count == 1 && views.count == 1)
        let tokens =
            [document.tiebreaker] + tags.map(\.tiebreaker) + correspondents.map(\.tiebreaker)
            + types.map(\.tiebreaker) + views.map(\.tiebreaker)
        #expect(tokens.count == 6)
        #expect(tokens.allSatisfy { $0 == nil }, "a migrated row holds no token: \(tokens)")

        // Every V4 attribute and relationship, read again with V5's Core Data form: unchanged. The one added field
        // is the token, on each of the six rows, and it reads `nil`.
        let v5 = try #require(NSManagedObjectModel.makeManagedObjectModel(for: DokumentumSchemaV5.models))
        let read = try Self.readEveryAttribute(at: url, model: v5, keeping: v4)
        #expect(read.kept == written)
        #expect(read.added.count == 6, "one token on each of the document, two tags, correspondent, type, view")
        try Self.expectDefaults(read.added, in: v5)
        #expect(read.added.allSatisfy { $0.hasSuffix(" tiebreaker=nil") }, "\(read.added)")
        #expect(
            Self.fields(of: read.added) == [
                "Document.tiebreaker", "Tag.tiebreaker", "Correspondent.tiebreaker", "DocumentType.tiebreaker",
                "SavedView.tiebreaker",
            ])

        // New rows in the migrated store get a token; the migrated ones keep none after a save.
        let fresh = Document(title: "Neu")
        let freshView = SavedView(name: "Neu", filter: "", sortOrder: 2_048)
        context.insert(fresh)
        context.insert(freshView)
        document.title = "Document.title 1 ü (edited)"
        try context.save()
        let reread = ModelContext(container)
        let rows = try reread.fetch(FetchDescriptor<Document>())
        #expect(try #require(rows.first { $0.title == "Neu" }).tiebreaker != nil)
        #expect(try #require(rows.first { $0.title.hasSuffix("(edited)") }).tiebreaker == nil)
        #expect(
            try #require(try reread.fetch(FetchDescriptor<SavedView>()).first { $0.name == "Neu" }).tiebreaker != nil)
    }

    /// What `writeEveryAttribute` wrote with `model`: one record of each entity and a second tag, and every
    /// relationship links something, so a relationship that a later version's `writeEveryAttribute` forgets to set
    /// fails here instead of comparing equal as empty on both sides.
    static func expectEveryRecordAndRelationship(in written: [String], of model: NSManagedObjectModel) throws {
        let records = Set(written.map { $0.split(separator: " ").prefix(2).joined(separator: " ") })
        #expect(
            records.count == model.entities.count + 1,
            "one record of each entity and a second tag: \(records.sorted())")
        let linked = Set(
            written.compactMap { line -> String? in
                let parts = line.split(separator: " ")
                guard parts.count == 3, let arrow = parts[2].range(of: "->"), arrow.upperBound != parts[2].endIndex
                else { return nil }
                return "\(parts[0]).\(parts[2][..<arrow.lowerBound])"
            })
        let relationships = Set(
            model.entities.flatMap { entity in entity.relationshipsByName.keys.map { "\(entity.name ?? "?").\($0)" } })
        #expect(linked == relationships, "relationships left empty: \(relationships.subtracting(linked).sorted())")
    }

    /// Every line of `added` (`<entity> <instanceID> <attribute>=<value>`) holds the default of its attribute in
    /// `model`: `""` for the strings, `nil` for an optional date, `0` for `false` and for a number.
    static func expectDefaults(_ added: [String], in model: NSManagedObjectModel) throws {
        for line in added {
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            let assignment = try #require(parts.count == 3 ? parts[2] : nil, "\(line)")
            let name = String(assignment.prefix { $0 != "=" })
            let attribute = try #require(model.entitiesByName[parts[0]]?.attributesByName[name], "\(line)")
            #expect(
                assignment == "\(name)=\(Self.text(of: attribute.defaultValue))",
                "a field a later version adds reads its default: \(line)")
        }
    }

    /// The `<entity>.<attribute>` names of `added`.
    static func fields(of added: [String]) -> Set<String> {
        Set(
            added.map { line in
                let parts = line.split(separator: " ")
                return "\(parts[0]).\(parts[2].prefix { $0 != "=" })"
            })
    }

    /// Writes a new store at `url` with `model` (an older version's Core Data form, as another build writes it):
    /// for every entity one record and a second `Tag` as the first one's child, every attribute set to a value other
    /// than its default, and every relationship set (`Document`'s links and `Tag.parent`; the others are their
    /// inverses).
    /// Returns what the store then holds (`describe`), read back in a new context.
    static func writeEveryAttribute(at url: URL, model: NSManagedObjectModel) throws -> [String] {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try TestSupport.addTestStore(to: coordinator, at: url)
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(.privateQueue)
        context.persistentStoreCoordinator = coordinator
        var failure: (any Error)?
        context.performAndWait {
            do {
                var objects: [String: [NSManagedObject]] = [:]
                for entity in model.entities.sorted(by: { ($0.name ?? "") < ($1.name ?? "") }) {
                    let name = entity.name ?? "?"
                    let count = name == "Tag" ? 2 : 1
                    for index in 1...count {
                        let object = NSEntityDescription.insertNewObject(forEntityName: name, into: context)
                        for (key, attribute) in entity.attributesByName {
                            object.setValue(try Self.value(for: attribute, of: name, index: index), forKey: key)
                        }
                        objects[name, default: []].append(object)
                    }
                }
                let document = try #require(objects["Document"]?.first)
                let tags = try #require(objects["Tag"])
                tags[1].setValue(tags[0], forKey: "parent")
                document.setValue(NSSet(array: tags), forKey: "tags")
                for (key, entity) in [
                    "correspondent": "Correspondent", "documentType": "DocumentType", "file": "DocumentFile",
                    "thumbnail": "DocumentThumbnail", "text": "DocumentText",
                ] {
                    document.setValue(try #require(objects[entity]?.first), forKey: key)
                }
                try context.save()
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
        return try Self.describe(in: coordinator, model: model, keeping: model).kept
    }

    /// The store at `url` read with `model`: `kept` describes the attributes and relationships that `older` has too,
    /// `added` the attributes only `model` has.
    static func readEveryAttribute(at url: URL, model: NSManagedObjectModel, keeping older: NSManagedObjectModel)
        throws -> (kept: [String], added: [String])
    {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try TestSupport.addTestStore(to: coordinator, at: url)
        defer { try? coordinator.remove(store) }
        return try describe(in: coordinator, model: model, keeping: older)
    }

    /// One line per record and property, `<entity> <instanceID> <property>=<value>`, sorted; relationships as the
    /// sorted `instanceID`s they link, data as its size and hash, dates as seconds.
    static func describe(
        in coordinator: NSPersistentStoreCoordinator, model: NSManagedObjectModel, keeping older: NSManagedObjectModel
    ) throws -> (kept: [String], added: [String]) {
        let context = NSManagedObjectContext(.privateQueue)
        context.persistentStoreCoordinator = coordinator
        var kept: [String] = []
        var added: [String] = []
        var failure: (any Error)?
        context.performAndWait {
            do {
                for entity in model.entities {
                    let name = entity.name ?? "?"
                    let old = older.entitiesByName[name]
                    for object in try context.fetch(NSFetchRequest<NSManagedObject>(entityName: name)) {
                        let id = String(describing: object.value(forKey: "instanceID") ?? "nil")
                        for key in entity.attributesByName.keys {
                            let line = "\(name) \(id) \(key)=\(Self.text(of: object.value(forKey: key)))"
                            if old?.attributesByName[key] != nil { kept.append(line) } else { added.append(line) }
                        }
                        for key in entity.relationshipsByName.keys where old?.relationshipsByName[key] != nil {
                            let linked: [NSManagedObject] =
                                switch object.value(forKey: key) {
                                case let set as Set<NSManagedObject>: Array(set)
                                case let one as NSManagedObject: [one]
                                default: []
                                }
                            let ids = linked.map { String(describing: $0.value(forKey: "instanceID") ?? "nil") }
                            kept.append("\(name) \(id) \(key)->\(ids.sorted().joined(separator: ","))")
                        }
                    }
                }
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
        return (kept.sorted(), added.sorted())
    }

    /// A value other than the attribute's default. Strings are distinct per entity, attribute and record; other
    /// types need not be, because the test only needs values that differ from the defaults.
    static func value(for attribute: NSAttributeDescription, of entity: String, index: Int) throws -> Any {
        switch attribute.attributeType {
        case .stringAttributeType: return "\(entity).\(attribute.name) \(index) ü"
        case .UUIDAttributeType: return UUID()
        case .dateAttributeType: return date.addingTimeInterval(Double(attribute.name.count * 10 + index))
        case .integer64AttributeType: return 40 + attribute.name.count + index
        case .booleanAttributeType: return !((attribute.defaultValue as? Bool) ?? false)
        case .binaryDataAttributeType:
            // Large enough for external storage where the model asks for it.
            return attribute.allowsExternalBinaryDataStorage ? (index == 1 ? pdf : image) : Data([1, 2, UInt8(index)])
        default:
            throw CocoaError(
                .coreData, userInfo: [NSDebugDescriptionErrorKey: "no test value for \(entity).\(attribute.name)"])
        }
    }

    static func text(of value: Any?) -> String {
        switch value {
        case nil: "nil"
        case let data as Data: "data \(data.count) \(data.hashValue)"
        case let date as Date: "date \(date.timeIntervalSinceReferenceDate)"
        case let string as String: "\"\(string)\""
        case let value?: String(describing: value)
        }
    }

    /// Writes one document with a tag and a text into a new store file with the Core Data model of `models`.
    static func writeCoreDataStore(at url: URL, models: [any PersistentModel.Type], documentID: UUID) throws {
        let model = try #require(NSManagedObjectModel.makeManagedObjectModel(for: models))
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try TestSupport.addTestStore(to: coordinator, at: url)
        let context = NSManagedObjectContext(.privateQueue)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            let document = NSEntityDescription.insertNewObject(forEntityName: "Document", into: context)
            document.setValue(documentID, forKey: "id")
            document.setValue(UUID(), forKey: "instanceID")
            document.setValue("Reisepass", forKey: "title")
            let tag = NSEntityDescription.insertNewObject(forEntityName: "Tag", into: context)
            tag.setValue(UUID(), forKey: "instanceID")
            tag.setValue("Ausweise", forKey: "name")
            document.setValue(NSSet(object: tag), forKey: "tags")
            let text = NSEntityDescription.insertNewObject(forEntityName: "DocumentText", into: context)
            text.setValue(UUID(), forKey: "instanceID")
            text.setValue(documentID, forKey: "documentID")
            text.setValue("Bundesrepublik", forKey: "extractedText")
            document.setValue(text, forKey: "text")
            try context.save()
        }
        try coordinator.remove(store)
    }
}

/// The migration plan up to V3: its first three versions and its first two stages, taken from
/// `DokumentumMigrationPlan` itself, so `aV2StoreWithEveryFieldOpensWithV3` pins the plan's own V2 → V3 stage.
private enum PlanUpToV3: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { Array(DokumentumMigrationPlan.schemas.prefix(3)) }
    static var stages: [MigrationStage] { Array(DokumentumMigrationPlan.stages.prefix(2)) }
}

/// The migration plan up to V4: its first four versions and its first three stages, so
/// `aV3StoreWithEveryFieldOpensWithV4` pins the plan's own V3 → V4 stage.
private enum PlanUpToV4: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { Array(DokumentumMigrationPlan.schemas.prefix(4)) }
    static var stages: [MigrationStage] { Array(DokumentumMigrationPlan.stages.prefix(3)) }
}
