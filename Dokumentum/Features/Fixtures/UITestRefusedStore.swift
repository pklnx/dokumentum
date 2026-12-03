#if DEBUG
    import CoreData
    import DokumentumCore
    import Foundation
    import SwiftData

    /// `-UITestRefusedStore <tooNew|incompatible|unreadable>` (Debug builds only; pklnx/dokumentum-legacy#54, PR B), together with
    /// `-UITestLocalStore <name>`: the launch's temporary store file is one that the downgrade guard refuses with that
    /// reason, so the refused screen shows through the real gate. Written after `UITestLocalStore.removeFolder` has
    /// emptied the folder and before the store opens (`DokumentumApp.openStore`). The folder is in the app's temporary
    /// directory, never the archive's path.
    enum UITestRefusedStore {
        static let argument = "-UITestRefusedStore"

        /// The reason of the argument; `nil` without it or with a value that is not a reason.
        static func reason(arguments: [String]) -> StoreRefused.Reason? {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return nil
            }
            return StoreRefused.Reason(rawValue: arguments[index + 1])
        }

        /// Writes the refused store into `folder` for the argument's reason; does nothing without the argument.
        static func write(arguments: [String], in folder: URL) {
            guard let reason = reason(arguments: arguments) else { return }
            do {
                try write(reason: reason, in: folder)
            } catch {
                Log.store.error("Refused store fixture not written: \(Log.code(of: error), privacy: .public)")
            }
        }

        /// Writes `Dokumentum.store` into `folder`, a store for which `StoreCompatibility.check` returns the verdict of
        /// `reason`:
        /// - `tooNew`: the current model plus an extra entity, with the version identifier 99.0.0;
        /// - `incompatible`: the current model plus an extra attribute, with the current version's identifier;
        /// - `unreadable`: bytes that are no database.
        ///
        /// A folder at a live path is refused first (`LiveStorePathRefused`), in every run: this is fixture code, which
        /// must never write where the archive lives, a UI-test launch included. On the launch path the folder is the
        /// validated temporary folder (`UITestLocalStore.folder`), so the call never refuses there (pklnx/dokumentum-legacy#54, item 8).
        static func write(reason: StoreRefused.Reason, in folder: URL) throws {
            try ArchiveStore.refuseLiveStorePath(
                folder.appending(path: "Dokumentum.store"), isRunningTests: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "Dokumentum.store")
            switch reason {
            case .unreadable:
                try Data("this is not a database, but it is not empty either".utf8).write(to: url)
            case .tooNew, .incompatible:
                let model = try model(for: reason)
                let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
                let store = try coordinator.addPersistentStore(type: .sqlite, at: url)
                try coordinator.remove(store)
            }
        }

        private struct NoModel: Error {}

        private static func model(for reason: StoreRefused.Reason) throws -> NSManagedObjectModel {
            guard
                let base = NSManagedObjectModel.makeManagedObjectModel(for: DokumentumMigrationPlan.current.models),
                let model = base.copy() as? NSManagedObjectModel
            else { throw NoModel() }
            let attribute = NSAttributeDescription()
            attribute.name = "futureNote"
            attribute.attributeType = .stringAttributeType
            attribute.isOptional = true
            if reason == .tooNew {
                let entity = NSEntityDescription()
                entity.name = "FutureEntity"
                entity.properties = [attribute]
                model.entities += [entity]
                model.versionIdentifiers = ["99.0.0"]
            } else {
                guard let document = model.entitiesByName["Document"] else { throw NoModel() }
                document.properties += [attribute]
                let current = DokumentumMigrationPlan.current.versionIdentifier
                model.versionIdentifiers = ["\(current.major).\(current.minor).\(current.patch)"]
            }
            return model
        }
    }
#endif
