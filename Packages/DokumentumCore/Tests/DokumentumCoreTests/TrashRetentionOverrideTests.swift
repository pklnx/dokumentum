import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

/// The Debug override's interval form (`-TrashRetentionMinutes`, pklnx/dokumentum-legacy#16 part 1b; delta plan review D2) reaches every
/// reader of the expiry in Core: the restore cutoff and the importer's duplicate check, so pklnx/dokumentum-legacy#155's T-D exercises B's
/// cutoff. The purge's own use is in `TrashPurgerTests` and `TrashPurgeRulesTests`.
@MainActor
struct TrashRetentionOverrideTests {
    nonisolated static let override = TrashRetention.minutes(2)
    nonisolated static let utc = TimeZone(identifier: "UTC")!

    nonisolated static func moment(_ now: Date) -> TrashRetention.Moment { .system(now: now, timeZone: utc) }

    /// A restore 119 seconds after the move is allowed; at 120 seconds it is refused.
    @Test func theRestoreCutoffFollowsTheInterval() throws {
        let container = try TestSupport.makeContainer()
        let context = container.mainContext
        let document = Document(title: "T-D", createdAt: purgeStart)
        document.deletedAt = purgeStart
        context.insert(document)
        try context.save()
        let restore = { (seconds: TimeInterval) in
            try DocumentTrash(
                context: context, now: { purgeStart + seconds }, retention: Self.override,
                moment: { Self.moment(purgeStart + seconds) }
            ).restore([document.instanceID])
        }
        #expect(try restore(120) == [], "expired after 2 minutes")
        #expect(document.deletedAt == purgeStart)
        #expect(try restore(119) == [document.instanceID])
        #expect(document.deletedAt == nil)
    }

    /// The file of a document trashed 2 minutes ago imports as a new document; one second earlier it is the trashed
    /// duplicate.
    @Test func theImportersDuplicateCheckFollowsTheInterval() async throws {
        let container = try TestSupport.makeContainer()
        let data = TestPDF.make(pages: ["T-D"])
        let buildRoot = try TestSupport.makeBuildRoot()
        let importer = { (seconds: TimeInterval) in
            DocumentImporter(
                container: container, deviceID: "DEVICE-A", now: { purgeStart + seconds }, retention: Self.override,
                moment: { Self.moment(purgeStart + seconds) }, buildRoot: buildRoot)
        }
        _ = await importer(0).importFile(data: data, fileName: "T-D.pdf", contentType: nil, source: .file)
        let context = ModelContext(container)
        let trashed = try #require(try context.fetch(FetchDescriptor<Document>()).first)
        trashed.deletedAt = purgeStart
        try context.save()

        let before = await importer(119).importFile(data: data, fileName: "T-D.pdf", contentType: nil, source: .file)
        #expect(before == .duplicate(of: trashed.instanceID, title: "T-D", isTrashed: true))
        let after = await importer(120).importFile(data: data, fileName: "T-D.pdf", contentType: nil, source: .file)
        guard case .imported(let newID) = after else {
            Issue.record("expired after 2 minutes: \(after)")
            return
        }
        #expect(newID != trashed.instanceID)
    }
}
