import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Shared by the importer's tests (pklnx/dokumentum-legacy#268, part 1). An archive is what `ArchiveExporter` writes for a source store, so
/// the folders are real ones; a test that needs a folder an export never writes changes the files afterwards.
enum ArchiveImportFixtures {
    typealias E = ArchiveExportFixtures

    /// The importing device's `processingDeviceID`.
    static let device = "DEVICE-IMPORT"
    /// The importer's clock: after every seeded date.
    static let importedAt = Date(timeIntervalSince1970: 1_795_000_000)

    static func importer(_ container: ModelContainer, hooks: ArchiveImporter.Hooks = .init()) -> ArchiveImporter {
        ArchiveImporter(container: container, deviceID: device, now: { importedAt }, hooks: hooks)
    }

    /// A new in-memory store that holds `snapshot` (`StoreSeeder`: every file is the four bytes `%PDF`, every text
    /// "Text").
    static func store(_ snapshot: RepairSnapshot = RepairSnapshot()) throws -> ModelContainer {
        let container = try TestSupport.makeContainer()
        try StoreSeeder.insert(snapshot, into: container)
        return container
    }

    /// The archive folder an export of `source` writes, in a temporary folder of its own.
    static func archive(of source: ModelContainer) async throws -> URL {
        try await E.export(source).report.folder
    }

    /// The archive of a store that holds `snapshot`.
    static func archive(_ snapshot: RepairSnapshot) async throws -> URL {
        try await archive(of: store(snapshot))
    }

    /// Checks and imports `folder` into `container`.
    @discardableResult
    static func importing(
        _ folder: URL, into container: ModelContainer, hooks: ArchiveImporter.Hooks = .init()
    ) async throws -> (summary: ArchiveImportSummary, report: ArchiveImportReport) {
        let importer = importer(container, hooks: hooks)
        let check = try await importer.check(folder)
        return (check.summary, await importer.run(check))
    }

    /// Every file of `folder` by its path in it.
    static func files(in folder: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let root = folder.standardizedFileURL.path
        let enumerator = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        for case let url as URL in enumerator {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue
            else { continue }
            files[String(url.standardizedFileURL.path.dropFirst(root.count + 1))] = try Data(contentsOf: url)
        }
        return files
    }

    /// The paths whose bytes differ between two folders, or that only one has.
    static func differences(_ lhs: URL, _ rhs: URL) throws -> Set<String> {
        let (left, right) = (try files(in: lhs), try files(in: rhs))
        return Set(left.keys).union(right.keys).filter { left[$0] != right[$0] }
    }

    /// The store's full repair snapshot, sorted.
    static func snapshot(_ container: ModelContainer) throws -> RepairSnapshot {
        try RepairSnapshotReader.full(of: ModelContext(container)).sorted
    }

    /// Every field of every document, tag, correspondent and document type of the store (`RowState`), by record.
    static func rows(_ container: ModelContainer) throws -> [RowKey: RowState] {
        let documents = try ModelContext(container).fetch(FetchDescriptor<Document>()).map {
            RowKey(entity: .document, instanceID: $0.instanceID)
        }
        return try RowState.read(Set(documents), in: container)
    }

    /// One repair run long after every date of the tests, with a completed import, so the revive rule is armed.
    static func repair(_ container: ModelContainer) throws -> RepairReport {
        try RepairRun.perform(
            in: container, now: at(100_000 * days), hasCompletedImport: true, dedupe: .never, sightings: nil)
    }

    static func document(_ instance: Int, in container: ModelContainer) throws -> Document {
        let id = uuid(instance)
        return try #require(
            try ModelContext(container).fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == id }))
                .first, "document \(instance)")
    }

    /// The path of the one document folder with this `instanceID`.
    static func folder(of instance: Int, in archive: URL, trash: Bool = false) throws -> URL {
        let found = try E.documents(in: archive, trash: trash)
        let name = try #require(found[uuid(instance).uuidString]?.name, "document \(instance) is not in the archive")
        return archive.appending(path: trash ? "trash" : "documents").appending(path: name)
    }

    /// Rewrites one JSON file of the archive in place.
    static func edit(_ file: URL, _ change: (inout [String: Any]) -> Void) throws {
        var object = try E.object(at: file)
        change(&object)
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: file)
    }
}
