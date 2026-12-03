#if DEBUG
    import CoreData
    import DokumentumCore
    import DokumentumCoreTestSupport
    import Foundation
    import SwiftData
    import Testing

    /// The CloudKit schema initializer (release.md, M3 step 1) creates the Development schema from the same model
    /// the store opens with (review B1 of pklnx/dokumentum-legacy#10): `DebugSchemaInitializer.makeContainer(at:)` and `ArchiveStore.schema`
    /// both take `DokumentumMigrationPlan.current`. Left on an older version, "Initialize CloudKit schema" would
    /// miss the newer fields and the comparison before the Production deploy would fail. Building the container
    /// loads nothing and contacts no CloudKit.
    struct DebugSchemaInitializerModelTests {
        /// Every entity, attribute and relationship (names, types, optionality, defaults, external storage,
        /// destinations, delete rules), compared as the snapshot dump (`SchemaDump`) of each model.
        @Test func theInitializersModelIsTheStoresSchema() throws {
            // Creating a persistent container makes Core Data read the SQL log setting for the whole process (pklnx/dokumentum-legacy#275).
            SQLLog.enable()
            let url = DebugSchemaInitializer.makeStoreURL()
            let container = try DebugSchemaInitializer.makeContainer(at: url)
            let store = try #require(NSManagedObjectModel.makeManagedObjectModel(for: ArchiveStore.schema))
            let initializer = SchemaDump.text(of: container.managedObjectModel, header: "")
            #expect(initializer == SchemaDump.text(of: store, header: ""))
            // A field and the entity of the newest version (V4, pklnx/dokumentum-legacy#14 and pklnx/dokumentum-legacy#15 part 1) are there, so the comparison above
            // is not between two old models.
            let document = try #require(container.managedObjectModel.entitiesByName["Document"])
            #expect(document.attributesByName["archiveSerialNumber"]?.attributeType == .integer64AttributeType)
            #expect(container.managedObjectModel.entitiesByName["SavedView"]?.attributesByName["filter"] != nil)
            #expect(container.persistentStoreCoordinator.persistentStores.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        }
    }
#endif
