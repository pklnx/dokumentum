import AppIntents
import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

#if DEBUG
    /// The Debug-only `-TrashRetentionMinutes` (pklnx/dokumentum-legacy#16, part 1b; pklnx/dokumentum-legacy#155's case T-D). Release builds do not contain the
    /// type, so they always use `TrashRetention.standard` (`DokumentumApp.init`).
    struct TrashRetentionArgumentTests {
        @Test func aPositiveNumberOfMinutesIsTaken() {
            #expect(TrashRetentionArgument.minutes(arguments: ["app", "-TrashRetentionMinutes", "2"]) == 2)
            #expect(TrashRetentionArgument.minutes(arguments: ["-TrashRetentionMinutes", "0.5"]) == 0.5)
            #expect(
                TrashRetentionArgument.retention(arguments: ["app", "-TrashRetentionMinutes", "2"])
                    == TrashRetention(.interval(120)))
        }

        @Test func anythingElseKeepsThirtyDays() {
            for arguments in [
                [], ["app"], ["-TrashRetentionMinutes"], ["-TrashRetentionMinutes", "0"],
                ["-TrashRetentionMinutes", "-5"], ["-TrashRetentionMinutes", "YES"], ["-TrashRetentionMinutes", "inf"],
                ["-TrashRetentionMinutes", "nan"], ["-OtherArgument", "2"],
            ] {
                #expect(TrashRetentionArgument.minutes(arguments: arguments) == nil, "\(arguments)")
                #expect(TrashRetentionArgument.retention(arguments: arguments) == .standard, "\(arguments)")
            }
        }
    }
#endif

/// The override reaches the library's read and its restore (delta plan review D2): with 2 minutes, a trashed document
/// leaves the Trash 2 minutes after its move, and the restore is refused from then on.
@MainActor
struct TrashRetentionOverrideLibraryTests {
    static let movedAt = Date(timeIntervalSince1970: 1_794_744_000)
    static let utc = TimeZone(identifier: "UTC")!

    final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    @Test func theLibraryAndTheRestoreFollowTheInterval() throws {
        let container = try makeInMemoryContainer()
        let document = Document(title: "T-D", createdAt: Self.movedAt)
        document.deletedAt = Self.movedAt
        container.mainContext.insert(document)
        try container.mainContext.save()
        let clock = Clock(Self.movedAt.addingTimeInterval(119))
        let model = LibraryModel(
            source: StoreLibrarySource(container: container),
            today: { TrashRetention.Moment.system(now: clock.now, timeZone: Self.utc).today },
            retention: .minutes(2), timeZone: { Self.utc }, now: { clock.now })
        model.selection = .trash
        #expect(model.documents.map(\.instanceID) == [document.instanceID], "listed for 2 minutes")

        clock.now = Self.movedAt.addingTimeInterval(120)
        model.reload()
        #expect(model.documents.isEmpty, "gone from the Trash after 2 minutes")
        LibraryTrash(model: model).restore(document.instanceID)
        #expect(document.deletedAt == Self.movedAt, "the restore is refused")
    }
}

/// Add File and copies sharing an `instanceID` (delta review N5 of PR pklnx/dokumentum-legacy#240, for part 1b; pklnx/dokumentum-legacy#344): an expired trashed copy
/// that is the pick (modified last) and a live copy. Before the purge, the duplicate check reports the pick, the trashed
/// copy, as the intents' library does, so Add File returns no document. The purge of the expired pick resolves it: the
/// live copy is the pick, and Add File then returns it.
@MainActor
struct AddFileCopiesPurgeTests {
    @Test func afterThePurgeAddFileReturnsTheLiveCopy() async throws {
        let container = try makeInMemoryContainer()
        let data = SyntheticPDF.make(pages: [["Kopie"]])
        let hash = ContentHash.sha256(data)
        let shared = UUID()
        let context = container.mainContext
        let older = Document(title: "Älter", createdAt: IntentTestSupport.trashedAt.addingTimeInterval(-86_400))
        older.instanceID = shared
        older.contentHash = hash
        older.deletedAt = IntentTestSupport.trashedAt
        // The trashed copy is the pick: modified last, and the live copy has the smaller token (N9).
        older.modifiedAt = IntentTestSupport.trashedAt.addingTimeInterval(3_600)
        older.tiebreaker = UUID(uuidString: "00000000-0000-4000-8000-000000000002")
        let younger = Document(title: "Jünger", createdAt: IntentTestSupport.trashedAt)
        younger.tiebreaker = UUID(uuidString: "00000000-0000-4000-8000-000000000001")
        younger.instanceID = shared
        younger.contentHash = hash
        context.insert(older)
        context.insert(younger)
        try context.save()
        let expired = TrashRetention.Moment.system(
            now: IntentTestSupport.trashedAt.addingTimeInterval(30 * 86_400), timeZone: TimeZone(identifier: "UTC")!)
        let services = IntentTestSupport.services(container, moment: expired)
        let addFile: () async throws -> DocumentEntity? = {
            try await IntentTestSupport.run(services) {
                try await AddFileIntent(file: IntentFile(data: data, filename: "Kopie.pdf")).perform()
            }.value ?? nil
        }

        #expect(try await addFile() == nil, "before the purge: the pick, trashed, hides the live copy")

        let suite = TestDefaultsSuite(topic: "TrashSightings")
        defer { suite.remove() }
        let sightings = TrashSightings(defaultsSuite: suite.name)
        sightings.replace(
            with: [
                TrashSighting.Key(instanceID: shared, deletedAt: IntentTestSupport.trashedAt): IntentTestSupport
                    .trashedAt
            ])
        let report = try TrashPurge.perform(
            in: container, now: IntentTestSupport.trashedAt.addingTimeInterval(40 * 86_400), mode: .noGate,
            lastImportStart: nil, retention: .standard, sightings: sightings)
        #expect(report.deleted == 1)

        let entity = try #require(try await addFile(), "after the purge: the live copy")
        #expect(entity.id == shared)
        #expect(entity.title == "Jünger")
        #expect(try IntentTestSupport.documents(in: container).map(\.title) == ["Jünger"])
    }
}
