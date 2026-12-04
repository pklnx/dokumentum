import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// #61, part 1, S3: the archive import's group save reserves the room for its PDFs and thumbnails (`StoreRoom`), and
/// without room the import ends `.noRoom`, earlier groups kept (T7, T7r, T7h); the takeover maps it (T8). The stores
/// are on disk; every archive file is the four bytes `%PDF` (`StoreSeeder`), and the thumbnail a fixed blob, so a
/// group's bytes are 4 + T per document.
struct ArchiveImportRoomTests {
    typealias F = ArchiveImportFixtures

    static let thumbnail = Data(repeating: 5, count: 2_000)
    /// One document's bytes in a group's save.
    static let documentBytes = Int64(4 + thumbnail.count)
    static let margin = TextLayer.roomMargin

    static func free(_ bytes: Int64) -> TextLayer.Free { TextLayer.Free(important: bytes, plain: bytes) }

    /// `count` documents, each with its file and text.
    static func archive(_ count: Int) async throws -> URL {
        try await F.archive(
            RepairSnapshot(
                documents: (1...count).map { document($0) },
                blobs: (1...count).flatMap {
                    [
                        blob(.file, 40 + $0, documentID: $0, linkedTo: $0),
                        blob(.text, 50 + $0, documentID: $0, linkedTo: $0),
                    ]
                }))
    }

    static func importing(
        _ folder: URL, into store: TemporaryStore, hooks: ArchiveImporter.Hooks
    ) async throws -> ArchiveImportReport {
        let importer = ArchiveImporter(
            container: store.container, deviceID: F.device, now: { F.importedAt }, makeThumbnail: { _ in thumbnail },
            hooks: hooks)
        return await importer.run(try await importer.check(folder))
    }

    static func instances(_ store: TemporaryStore) throws -> Set<UUID> {
        Set(try ModelContext(store.container).fetch(FetchDescriptor<Document>()).map(\.instanceID))
    }

    static func storeURL(_ store: TemporaryStore) throws -> URL {
        try #require(StoreRoom.storeURL(of: store.container))
    }

    // MARK: - T7

    /// T7 (#61): two documents, one group each; room for the first group exactly (4 + T + margin) and one byte less
    /// than that for the second. The end is `.noRoom`, the first document is saved, the second is not; importing again
    /// with room imports the second. Every read is on the store file's folder (first review of #69, NB4).
    /// *Counter-proofs:* without the check the second is saved; a need without the thumbnails saves the second (its
    /// free space is still above 4 + margin); reading the free space on the store file instead of its folder fails the
    /// folder check.
    @Test func anArchiveImportWithoutRoomStops() async throws {
        let folder = try await Self.archive(2)
        let store = try TemporaryStore()
        defer { store.remove() }
        let reads = Mutex(0)
        let asked = Mutex<[URL]>([])
        let hooks = ArchiveImporter.Hooks(free: { url in
            asked.withLock { $0.append(url) }
            let read = reads.withLock {
                $0 += 1
                return $0
            }
            return Self.free(Self.documentBytes + Self.margin - (read == 1 ? 0 : 1))
        })

        let report = try await Self.importing(folder, into: store, hooks: hooks)

        #expect(report.end == .noRoom)
        #expect(report.imported == 1)
        #expect(try Self.instances(store) == [uuid(1)], "the first stays, the second was not saved")
        #expect(StoreRoom.reserved(try Self.storeURL(store)) == 0)
        let storeFolder = StoreRoom.folder(of: try Self.storeURL(store)).standardizedFileURL
        let folders = asked.withLock { $0 }
        #expect(folders.count == 2, "one read per group")
        #expect(folders.allSatisfy { $0.standardizedFileURL == storeFolder }, "\(folders)")

        let again = try await Self.importing(
            folder, into: store, hooks: ArchiveImporter.Hooks(free: { _ in Self.free(1 << 40) }))

        #expect(again.end == .finished)
        #expect(again.imported == 1)
        #expect(try Self.instances(store) == [uuid(1), uuid(2)])
    }

    // MARK: - T7r

    /// T7r (#61, B1, S3): the test holds R bytes on the same store; free = the group's need + R − 1 ends `.noRoom` with
    /// nothing of the group saved; + R saves it. *Counter-proof:* a group save that checks without subtracting
    /// reservations saves in the first case.
    @Test(arguments: [false, true])
    func anArchiveImportCountsAnotherReservation(atTheLine: Bool) async throws {
        let folder = try await Self.archive(1)
        let store = try TemporaryStore()
        defer { store.remove() }
        let storeURL = try Self.storeURL(store)
        let held: Int64 = 9 << 20
        let other = try #require(StoreRoom.reserve(store: storeURL, bytes: held) { nil })
        defer { other.release() }
        let hooks = ArchiveImporter.Hooks(free: { _ in
            Self.free(Self.documentBytes + Self.margin + held - (atTheLine ? 0 : 1))
        })

        let report = try await Self.importing(folder, into: store, hooks: hooks)

        #expect(report.end == (atTheLine ? .finished : .noRoom))
        #expect(try Self.instances(store) == (atTheLine ? [uuid(1)] : []))
        #expect(StoreRoom.reserved(storeURL) == held, "only the test's own reservation is left")
    }

    // MARK: - T7h

    struct HookFailed: Error {}

    /// T7h (#61, B1, S3): `Hooks.insideReservation` sees `StoreRoom.reserved(store)` equal to the group's bytes (its
    /// PDF and thumbnail); after the run it is 0. A second case throws from the hook (the import ends `.failed`):
    /// afterwards 0. *Counter-proofs:* releasing before `saveChecked` gives 0 in the hook; no release on the throw path
    /// leaves the bytes reserved.
    @Test(arguments: [false, true])
    func theGroupSaveHoldsItsReservationThroughTheSave(hookThrows: Bool) async throws {
        let folder = try await Self.archive(1)
        let store = try TemporaryStore()
        defer { store.remove() }
        let storeURL = try Self.storeURL(store)
        let seen = Mutex<[Int64]>([])
        let hooks = ArchiveImporter.Hooks(
            free: { _ in Self.free(1 << 40) },
            insideReservation: { _ in
                seen.withLock { $0.append(StoreRoom.reserved(storeURL)) }
                if hookThrows { throw HookFailed() }
            })

        let report = try await Self.importing(folder, into: store, hooks: hooks)

        #expect(seen.withLock { $0 } == [Self.documentBytes], "held through the save")
        #expect(StoreRoom.reserved(storeURL) == 0, "released after the save")
        if hookThrows {
            guard case .failed = report.end else {
                Issue.record("\(report.end)")
                return
            }
            #expect(try Self.instances(store).isEmpty)
        } else {
            #expect(report.end == .finished)
            #expect(report.imported == 1)
        }
    }

    // MARK: - T8

    /// T8 (#61): a takeover whose group save has no room ends `.noRoom`, not `.failed`, and the document stays in the
    /// fallback, with its file (first review of #69, NB4). *Counter-proofs:* mapping the importer's `.noRoom` to
    /// `.failed` fails it; a takeover that deletes the fallback's documents on `.noRoom` fails the fallback check.
    @Test func aTakeoverWithoutRoomEndsNoRoom() async throws {
        let f = try FallbackFixtures()
        try FallbackFixtures.seed(1, in: f.fallback)
        var hooks = FallbackArchive.Hooks()
        hooks.importer.free = { _ in Self.free(0) }

        let report = await f.takeOver(try await f.inspect(), hooks: hooks)

        #expect(report.end == .noRoom)
        #expect(report.imported == 0)
        #expect(try FallbackFixtures.documents(f.primary).isEmpty)
        #expect(try FallbackFixtures.documents(f.fallback).map(\.instanceID) == [uuid(1)], "still in the fallback")
        #expect(try ModelContext(f.fallback).fetchCount(FetchDescriptor<DocumentFile>()) == 1, "with its file")
    }
}
