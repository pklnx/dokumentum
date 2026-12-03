import CoreData
import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import Testing

/// The synced schema: what the app's models give as a Core Data model, which `NSPersistentCloudKitContainer`
/// turns into CloudKit record types. `scripts/check-schema-snapshots.py` checks the committed dumps against
/// each other (additive only); these tests check that the code gives the committed dump.
struct SchemaTests {
    static func model(of version: any VersionedSchema.Type) throws -> NSManagedObjectModel {
        try #require(NSManagedObjectModel.makeManagedObjectModel(for: version.models))
    }

    static func header(of version: any VersionedSchema.Type) -> String {
        "\(String(describing: version)) \(version.versionIdentifier)"
    }

    static func committedSnapshot(_ number: Int) throws -> String {
        let url = try #require(
            Bundle.module.url(forResource: "schema-v\(number)", withExtension: "txt", subdirectory: "Schema"),
            "Schema/schema-v\(number).txt is missing")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// (a) A model change without a new snapshot fails here, for every version of the migration plan: version N is
    /// `schemas[N - 1]` and its snapshot `schema-v<N>.txt`. The message holds the new dump. With
    /// `DOKUMENTUM_SCHEMA_DUMP_DIRECTORY` set, the test also writes each dump there as `schema-v<N>.txt`, to replace
    /// the committed file after a reviewed change (docs/development/data-model.md, "Data model and sync").
    @Test(arguments: 1...DokumentumMigrationPlan.schemas.count)
    func eachVersionGivesItsCommittedSnapshot(number: Int) throws {
        let version = DokumentumMigrationPlan.schemas[number - 1]
        #expect(version.versionIdentifier == Schema.Version(number, 0, 0))
        let dump = SchemaDump.text(of: try Self.model(of: version), header: Self.header(of: version))
        if let directory = ProcessInfo.processInfo.environment["DOKUMENTUM_SCHEMA_DUMP_DIRECTORY"] {
            try dump.write(
                to: URL(filePath: directory).appending(path: "schema-v\(number).txt"), atomically: true,
                encoding: .utf8)
        }
        let committed = try Self.committedSnapshot(number)
        #expect(
            dump == committed, "Schema/schema-v\(number).txt differs from the model. The model gives:\n\(dump)")
    }

    /// V2 (pklnx/dokumentum-legacy#10, part 1a) adds exactly the two rule fields to `Tag`, `Correspondent` and `DocumentType`, both
    /// `String` with the default `""`; everything of V1 is unchanged (the snapshot script checks that too).
    @Test func theV2ModelAddsTheMatchingRuleFields() throws {
        let v1 = try Self.model(of: DokumentumSchemaV1.self)
        let v2 = try Self.model(of: DokumentumSchemaV2.self)
        func properties(_ model: NSManagedObjectModel) -> Set<String> {
            Set(
                model.entities.flatMap { entity in
                    entity.propertiesByName.keys.map { "\(entity.name ?? "?").\($0)" }
                })
        }
        let added = properties(v2).subtracting(properties(v1))
        #expect(
            added == [
                "Tag.matchModeRaw", "Tag.matchPattern", "Correspondent.matchModeRaw", "Correspondent.matchPattern",
                "DocumentType.matchModeRaw", "DocumentType.matchPattern",
            ])
        #expect(properties(v1).isSubset(of: properties(v2)))
        for name in added {
            let parts = name.split(separator: ".").map(String.init)
            let attribute = try #require(v2.entitiesByName[parts[0]]?.attributesByName[parts[1]], "\(name)")
            #expect(attribute.attributeType == .stringAttributeType, "\(name)")
            #expect(!attribute.isOptional, "\(name)")
            #expect(attribute.defaultValue as? String == "", "\(name)")
        }
    }

    /// V3 (pklnx/dokumentum-legacy#12, part 1) adds exactly the five deadline fields to `Document`: the day, the label and the dismissed day
    /// as `String` with the default `""`, the two dates optional with no default; everything of V2 is unchanged (the
    /// snapshot script checks that too).
    @Test func theV3ModelAddsTheDeadlineFields() throws {
        let v2 = try Self.model(of: DokumentumSchemaV2.self)
        let v3 = try Self.model(of: DokumentumSchemaV3.self)
        func properties(_ model: NSManagedObjectModel) -> Set<String> {
            Set(
                model.entities.flatMap { entity in
                    entity.propertiesByName.keys.map { "\(entity.name ?? "?").\($0)" }
                })
        }
        let added = properties(v3).subtracting(properties(v2))
        #expect(
            added == [
                "Document.deadlineDay", "Document.deadlineLabel", "Document.deadlineSetAt", "Document.deadlineDoneAt",
                "Document.deadlineDismissedDay",
            ])
        #expect(properties(v2).isSubset(of: properties(v3)))
        let document = try #require(v3.entitiesByName["Document"])
        for name in ["deadlineDay", "deadlineLabel", "deadlineDismissedDay"] {
            let attribute = try #require(document.attributesByName[name], "\(name)")
            #expect(attribute.attributeType == .stringAttributeType, "\(name)")
            #expect(!attribute.isOptional, "\(name)")
            #expect(attribute.defaultValue as? String == "", "\(name)")
            #expect(!attribute.allowsExternalBinaryDataStorage, "\(name)")
        }
        for name in ["deadlineSetAt", "deadlineDoneAt"] {
            let attribute = try #require(document.attributesByName[name], "\(name)")
            #expect(attribute.attributeType == .dateAttributeType, "\(name)")
            #expect(attribute.isOptional, "\(name)")
            #expect(attribute.defaultValue == nil, "\(name)")
        }
    }

    /// V4 (pklnx/dokumentum-legacy#14 and pklnx/dokumentum-legacy#15, part 1) adds exactly three fields to `Document`, `notes` (`String`, `""`), `isFavorite` (`Bool`,
    /// `false`) and `archiveSerialNumber` (`Int`, `0`), none optional and none external, and the entity `SavedView` with
    /// exactly its six attributes and no relationship; everything of V3 is unchanged (the snapshot script checks that
    /// too).
    @Test func theV4ModelAddsNotesFavoritesSerialNumbersAndSavedViews() throws {
        let v3 = try Self.model(of: DokumentumSchemaV3.self)
        let v4 = try Self.model(of: DokumentumSchemaV4.self)
        func properties(_ model: NSManagedObjectModel) -> Set<String> {
            Set(
                model.entities.flatMap { entity in
                    entity.propertiesByName.keys.map { "\(entity.name ?? "?").\($0)" }
                })
        }
        let added = properties(v4).subtracting(properties(v3))
        #expect(
            added == [
                "Document.notes", "Document.isFavorite", "Document.archiveSerialNumber", "SavedView.id",
                "SavedView.instanceID", "SavedView.createdAt", "SavedView.name", "SavedView.sortOrder",
                "SavedView.filter",
            ])
        #expect(properties(v3).isSubset(of: properties(v4)))
        #expect(Set(v4.entitiesByName.keys).subtracting(v3.entitiesByName.keys) == ["SavedView"])

        let document = try #require(v4.entitiesByName["Document"])
        let savedView = try #require(v4.entitiesByName["SavedView"])
        #expect(savedView.relationshipsByName.isEmpty)
        #expect(savedView.uniquenessConstraints.isEmpty)
        let expected: [(NSEntityDescription, String, NSAttributeType, Any?)] = [
            (document, "notes", .stringAttributeType, ""), (document, "isFavorite", .booleanAttributeType, false),
            (document, "archiveSerialNumber", .integer64AttributeType, 0),
            (savedView, "name", .stringAttributeType, ""), (savedView, "sortOrder", .integer64AttributeType, 0),
            (savedView, "filter", .stringAttributeType, ""), (savedView, "id", .UUIDAttributeType, nil),
            (savedView, "instanceID", .UUIDAttributeType, nil), (savedView, "createdAt", .dateAttributeType, nil),
        ]
        for (entity, name, type, value) in expected {
            let label = "\(entity.name ?? "?").\(name)"
            let attribute = try #require(entity.attributesByName[name], "\(label)")
            #expect(attribute.attributeType == type, "\(label)")
            #expect(!attribute.isOptional, "\(label)")
            #expect(!attribute.allowsExternalBinaryDataStorage, "\(label)")
            #expect(!attribute.isTransient, "\(label)")
            switch value {
            case let string as String: #expect(attribute.defaultValue as? String == string, "\(label)")
            case let bool as Bool: #expect((attribute.defaultValue as? NSNumber)?.boolValue == bool, "\(label)")
            case let int as Int: #expect((attribute.defaultValue as? NSNumber)?.intValue == int, "\(label)")
            default: #expect(attribute.defaultValue != nil, "\(label): a generated default")
            }
        }
        #expect(savedView.attributesByName.count == 6)
    }

    /// V5 (pklnx/dokumentum-legacy#335, part 1a of #32) adds exactly one field, `tiebreaker`, to `Document`, `Tag`, `Correspondent`,
    /// `DocumentType` and `SavedView`: a `UUID`, optional, with **no default** (a migrated row holds `nil`, and a
    /// default would give every row the same token). The blob entities get none. Everything of V4 is unchanged (the
    /// snapshot script checks that too).
    @Test func theV5ModelAddsTheTiebreakerToFiveEntities() throws {
        let v4 = try Self.model(of: DokumentumSchemaV4.self)
        let v5 = try Self.model(of: DokumentumSchemaV5.self)
        func properties(_ model: NSManagedObjectModel) -> Set<String> {
            Set(
                model.entities.flatMap { entity in
                    entity.propertiesByName.keys.map { "\(entity.name ?? "?").\($0)" }
                })
        }
        let added = properties(v5).subtracting(properties(v4))
        #expect(
            added == [
                "Document.tiebreaker", "Tag.tiebreaker", "Correspondent.tiebreaker", "DocumentType.tiebreaker",
                "SavedView.tiebreaker",
            ])
        #expect(properties(v4).isSubset(of: properties(v5)))
        #expect(Set(v5.entitiesByName.keys) == Set(v4.entitiesByName.keys))
        for entity in ["Document", "Tag", "Correspondent", "DocumentType", "SavedView"] {
            let attribute = try #require(v5.entitiesByName[entity]?.attributesByName["tiebreaker"], "\(entity)")
            #expect(attribute.attributeType == .UUIDAttributeType, "\(entity)")
            #expect(attribute.isOptional, "\(entity)")
            #expect(attribute.defaultValue == nil, "\(entity)")
            #expect(!attribute.isTransient, "\(entity)")
        }
        for entity in ["DocumentFile", "DocumentThumbnail", "DocumentText"] {
            #expect(v5.entitiesByName[entity]?.attributesByName["tiebreaker"] == nil, "\(entity)")
        }
    }

    /// A new row gets a token from each of the five `init`s, and two rows never share one; a model built without
    /// an `init` (a row a migration made) holds `nil` (the migration test).
    @Test func eachInitAssignsAFreshToken() {
        let rows: [UUID?] = [
            Document().tiebreaker, Document().tiebreaker, DokumentumCore.Tag(name: "a").tiebreaker,
            DokumentumCore.Tag(name: "a").tiebreaker, Correspondent(name: "a").tiebreaker,
            DocumentType(name: "a").tiebreaker, SavedView(name: "a", filter: "", sortOrder: 0).tiebreaker,
            SavedView(name: "a", filter: "", sortOrder: 0).tiebreaker,
        ]
        #expect(rows.allSatisfy { $0 != nil })
        #expect(Set(rows.compactMap { $0 }).count == rows.count)
    }

    /// (b) The rules of a CloudKit-mirrored model.
    @Test func theModelMeetsTheCloudKitRules() throws {
        let model = try Self.model(of: DokumentumMigrationPlan.current)
        var problems: [String] = []
        for entity in model.entities {
            let name = entity.name ?? "?"
            if !entity.uniquenessConstraints.isEmpty { problems.append("\(name) has a uniqueness constraint") }
            for attribute in entity.attributesByName.values
            where !attribute.isOptional && attribute.defaultValue == nil {
                problems.append("\(name).\(attribute.name) is neither optional nor defaulted")
            }
            for relationship in entity.relationshipsByName.values {
                let label = "\(name).\(relationship.name)"
                if !relationship.isOptional { problems.append("\(label) is not optional") }
                if relationship.inverseRelationship == nil { problems.append("\(label) has no inverse") }
                if relationship.deleteRule == .denyDeleteRule { problems.append("\(label) has the delete rule deny") }
                if relationship.isOrdered { problems.append("\(label) is ordered") }
            }
        }
        #expect(problems.isEmpty, "\(problems.sorted())")
    }

    /// (c) The entity names become the CloudKit record types (`CD_<name>`), so they are pinned. A nested
    /// model class (`DokumentumSchemaV4.Document`) still gives its plain name. V4 adds `SavedView` (pklnx/dokumentum-legacy#15).
    @Test func theEntityNamesAreTheEightRecordTypes() throws {
        let names = try Self.model(of: DokumentumMigrationPlan.current).entities.compactMap { $0.name }
        #expect(
            Set(names) == [
                "Document", "DocumentFile", "DocumentThumbnail", "DocumentText", "Tag", "Correspondent", "DocumentType",
                "SavedView",
            ])
        #expect(names.count == 8)
    }

    /// (d) Every blob kind of the repair has its entity, each the target of a to-one, cascade relationship of
    /// `Document` with a to-one inverse, so a document holds at most one linked blob of each kind.
    @Test func everyBlobKindHasItsEntityBehindAToOneCascade() throws {
        let model = try Self.model(of: DokumentumMigrationPlan.current)
        let document = try #require(model.entitiesByName["Document"])
        let expected: [BlobKind: (relationship: String, entity: String)] = [
            .file: ("file", "DocumentFile"), .thumbnail: ("thumbnail", "DocumentThumbnail"),
            .text: ("text", "DocumentText"),
        ]
        #expect(Set(expected.keys) == Set(BlobKind.allCases))
        for (kind, names) in expected {
            let relationship = try #require(document.relationshipsByName[names.relationship], "\(kind)")
            #expect(relationship.destinationEntity?.name == names.entity, "\(kind)")
            #expect(!relationship.isToMany, "\(kind)")
            #expect(relationship.deleteRule == .cascadeDeleteRule, "\(kind)")
            let inverse = try #require(relationship.inverseRelationship, "\(kind)")
            #expect(inverse.name == "document" && !inverse.isToMany, "\(kind)")
            #expect(inverse.deleteRule == .nullifyDeleteRule, "\(kind)")
        }
    }

    /// `Document` holds no large field: no text beyond the row scalars, no binary data (DW4). SwiftData on 27 reads every
    /// column of a fetched `Document` with every list (pklnx/dokumentum-legacy#29). The one text field that is not a short scalar is `notes`
    /// (V4, pklnx/dokumentum-legacy#14), capped by `NoteLimits` at 2,000 characters and 8,000 UTF-8 bytes since part 2 (pklnx/dokumentum-legacy#243); its cost in the
    /// list reads is measured (gate G1 of pklnx/dokumentum-legacy#14's plan, `ListQueryNotesMeasurement` and `NotesRefreshMeasurement`, figures
    /// in docs/development/data-model.md).
    @Test func theDocumentHoldsNoLargeField() throws {
        let document = try #require(try Self.model(of: DokumentumMigrationPlan.current).entitiesByName["Document"])
        let names = Set(document.attributesByName.keys)
        #expect(!names.contains("extractedText"))
        #expect(!document.attributesByName.values.contains { $0.attributeType == .binaryDataAttributeType })
        #expect(names.contains("notes"))
        #expect(NoteLimits.utf8Bytes == 8_000 && NoteLimits.characters == 2_000)
    }

    /// The large data sits in its own records, as external storage; `Document` holds none.
    @Test func onlyTheBlobsAreExternalStorage() throws {
        let model = try Self.model(of: DokumentumMigrationPlan.current)
        let external = model.entities.flatMap { entity in
            entity.attributesByName.values.filter { $0.allowsExternalBinaryDataStorage }.map {
                "\(entity.name ?? "?").\($0.name)"
            }
        }
        #expect(Set(external) == ["DocumentFile.pdfData", "DocumentThumbnail.imageData"])
    }

    /// The migration plan lists every version once, in order, with one lightweight stage between neighbours; it
    /// ends with `current`, the version the typealiases and `ArchiveStore.schema` name, and has a committed snapshot
    /// for each.
    @Test func theMigrationPlanEndsWithTheCurrentVersion() throws {
        let versions = DokumentumMigrationPlan.schemas
        #expect(
            versions.map { $0.versionIdentifier } == [
                Schema.Version(1, 0, 0), Schema.Version(2, 0, 0), Schema.Version(3, 0, 0), Schema.Version(4, 0, 0),
                Schema.Version(5, 0, 0),
            ])
        #expect(DokumentumMigrationPlan.stages.count == 4)
        #expect(DokumentumMigrationPlan.stages.count == versions.count - 1)
        // Every stage is lightweight, from each version to the next (never custom: a custom stage would run on each
        // device separately).
        for (index, stage) in DokumentumMigrationPlan.stages.enumerated() {
            guard case .lightweight(let from, let to) = stage else {
                Issue.record("stage \(index + 1) is not lightweight")
                continue
            }
            #expect(ObjectIdentifier(from) == ObjectIdentifier(versions[index]), "stage \(index + 1)")
            #expect(ObjectIdentifier(to) == ObjectIdentifier(versions[index + 1]), "stage \(index + 1)")
        }
        #expect(ObjectIdentifier(try #require(versions.last)) == ObjectIdentifier(DokumentumSchemaV5.self))
        #expect(ObjectIdentifier(DokumentumMigrationPlan.current) == ObjectIdentifier(DokumentumSchemaV5.self))
        #expect(ObjectIdentifier(Document.self) == ObjectIdentifier(DokumentumSchemaV5.Document.self))
        #expect(ObjectIdentifier(DocumentFile.self) == ObjectIdentifier(DokumentumSchemaV5.DocumentFile.self))
        #expect(
            ObjectIdentifier(DocumentThumbnail.self) == ObjectIdentifier(DokumentumSchemaV5.DocumentThumbnail.self))
        #expect(ObjectIdentifier(DocumentText.self) == ObjectIdentifier(DokumentumSchemaV5.DocumentText.self))
        #expect(ObjectIdentifier(DokumentumCore.Tag.self) == ObjectIdentifier(DokumentumSchemaV5.Tag.self))
        #expect(ObjectIdentifier(Correspondent.self) == ObjectIdentifier(DokumentumSchemaV5.Correspondent.self))
        #expect(ObjectIdentifier(DocumentType.self) == ObjectIdentifier(DokumentumSchemaV5.DocumentType.self))
        #expect(ObjectIdentifier(SavedView.self) == ObjectIdentifier(DokumentumSchemaV5.SavedView.self))
        #expect(ArchiveStore.schema.version == Schema.Version(5, 0, 0))
        for number in 1...versions.count {
            _ = try Self.committedSnapshot(number)
        }
        #expect(
            Bundle.module.url(
                forResource: "schema-v\(versions.count + 1)", withExtension: "txt", subdirectory: "Schema")
                == nil, "a snapshot without a version in the migration plan")
    }

    /// The dump shows `allowsCloudEncryption` (`encrypted=`), so the snapshot and the script see an encrypted
    /// attribute; no model has one today, so a model built by hand proves the dump reads it.
    @Test func theDumpShowsAnEncryptedAttribute() {
        let attribute = NSAttributeDescription()
        attribute.name = "secret"
        attribute.attributeType = .stringAttributeType
        attribute.isOptional = true
        let entity = NSEntityDescription()
        entity.name = "Probe"
        entity.properties = [attribute]
        let model = NSManagedObjectModel()
        model.entities = [entity]
        #expect(
            SchemaDump.text(of: model, header: "probe").contains(
                "Probe.secret type=string optional=yes default=none external=no encrypted=no transient=no"))
        attribute.allowsCloudEncryption = true
        #expect(SchemaDump.text(of: model, header: "probe").contains("external=no encrypted=yes transient=no"))
    }
}
