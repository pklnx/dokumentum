import CoreData
import DokumentumCore
import DokumentumTestSupport
import Foundation
import SwiftData

/// The two ways a test opens a store without `ArchiveStore.open`: a Core Data store, to write or read a store as
/// another build's model does, and a SwiftData container with a migration plan cut short of the current one. Each
/// refuses a live store path first (`ArchiveStore.refuseLiveStorePath`), as `open` does, so no test writes where
/// the user's archive lives (pklnx/dokumentum-legacy#54, item 8). Every other direct open of a store is outside these helpers and fails
/// `scripts/check-project.py` (`STORE_OPEN_FILES`).
extension TestSupport {
    /// Adds the SQLite store file at `url` to `coordinator`, creating it if missing.
    /// - Throws: `ArchiveStore.LiveStorePathRefused` at a live path, before anything is created.
    public static func addTestStore(to coordinator: NSPersistentStoreCoordinator, at url: URL) throws
        -> NSPersistentStore
    {
        try ArchiveStore.refuseLiveStorePath(url, isRunningTests: true)
        return try coordinator.addPersistentStore(type: .sqlite, at: url)
    }

    /// A container for `schema` in the store file at `url`, never synced, through `migrationPlan`. It lives until
    /// the end of the test run (`keepAlive`).
    /// - Throws: `ArchiveStore.LiveStorePathRefused` at a live path, before anything is created.
    @discardableResult
    public static func openTestContainer(
        for schema: Schema, migrationPlan: (any SchemaMigrationPlan.Type)?, at url: URL
    ) throws -> ModelContainer {
        try ArchiveStore.refuseLiveStorePath(url, isRunningTests: true)
        return keepAlive(
            try ModelContainer(
                for: schema, migrationPlan: migrationPlan,
                configurations: ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)))
    }
}
