import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import Foundation
import SwiftData
import Synchronization
import Testing

/// Another context's save inside a purge run (pklnx/dokumentum-legacy#16, part 1b; plan §1, B4, probes P1 and P6). The run is synchronous
/// (`TrashPurge.perform` on the test's thread), and the other save happens in its seams, so each case is one fixed
/// interleaving.
@MainActor
struct TrashPurgeRaceTests {
    /// Group 1, the seam between the re-check and the save (`beforeSave`): **this pins the documented residual**. A
    /// restore that another context saves in that window is lost: the purge's save deletes the document anyway, as
    /// probe P1 showed (row wins, as I6 measured for updates). The gate and the restore cutoff are what cover this
    /// window, not the re-check. Counter-proof: a second re-check after the seam keeps the document, and this fails.
    @Test func aRestoreSavedBetweenTheRecheckAndTheSaveIsLost() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try store.insert(deletedAt: purgeStart)
        try store.see(at: purgeStart)
        let restored = MutexBox(false)

        let report = try store.perform(
            hooks: TrashPurge.Hooks(beforeSave: { _ in
                do {
                    try store.write(id) { document in
                        document.deletedAt = nil
                        document.touch(purgeDue)
                    }
                    restored.mutate { $0 = true }
                } catch {
                    Issue.record("the restore was not saved: \(error)")
                }
            }))
        #expect(restored.value)
        #expect(report.deleted == 1, "the residual: the restore in the window is lost")
        #expect(report.failedBatches == 0)
        #expect(try store.documents()[id] == nil)
        #expect(try store.blobCounts() == [0, 0, 0])
    }

    /// Group 1, case 2: a local restore through `DocumentTrash` at that moment is refused, because the document has
    /// expired, so it never writes in the window.
    @Test func aLocalRestoreInTheWindowIsRefused() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try store.insert(deletedAt: purgeStart)
        let instanceID = try #require(try store.documents()[id]?.instanceID)
        try store.see(at: purgeStart)
        let container = store.container
        let refused = MutexBox<Set<UUID>?>(nil)

        let report = try store.perform(
            hooks: TrashPurge.Hooks(beforeSave: { _ in
                MainActor.assumeIsolated {
                    let trash = DocumentTrash(
                        context: ModelContext(container), now: { purgeDue },
                        moment: { .system(now: purgeDue, timeZone: TimeZone(identifier: "UTC")!) })
                    let result = try? trash.restore([instanceID])
                    refused.mutate { $0 = result }
                }
            }))
        #expect(refused.value == [], "the restore was refused and wrote nothing")
        #expect(report.deleted == 1)
        #expect(try store.documents()[id] == nil)
    }

    /// Between the re-check and the delete context's fetch (`beforeDeleteFetch`, review A item 2): a restore saved
    /// there is seen by the delete context's own check of `deletedAt` and `modifiedAt`, and the document stays.
    /// Counter-proof: drop that check, and the restored document is deleted.
    @Test func aRestoreBeforeTheDeleteFetchIsSeen() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try store.insert(deletedAt: purgeStart)
        try store.see(at: purgeStart)

        let report = try store.perform(
            hooks: TrashPurge.Hooks(beforeDeleteFetch: { _ in
                do {
                    try store.write(id) { document in
                        document.deletedAt = nil
                        document.touch(purgeDue)
                    }
                } catch {
                    Issue.record("the restore was not saved: \(error)")
                }
            }))
        #expect(report.deleted == 0, "\(report)")
        #expect(report.skippedAsChanged == 1, "\(report)")
        #expect(try store.documents()[id]?.trashed == false)
        #expect(try store.blobCounts() == [1, 1, 1])
    }

    /// Group 2, the seam before the re-check (`beforeRecheck`): the other context's write is seen. Counter-proofs:
    /// drop the re-check (delete what the plan read), and the restore and the whole-record write are lost; compare
    /// only `deletedAt`, and the per-field edit is not skipped.
    enum Write: String, CaseIterable, Sendable {
        /// A restore (`deletedAt = nil`, `touch()`), here or imported.
        case restore
        /// Trashed again with a new `deletedAt` (restored and moved again on the other device).
        case trashedAgain
        /// A per-field edit from the other device that has not seen the trash yet (title and `modifiedAt`).
        case perFieldEdit
        /// The other device's whole record, written as it was before the move: `deletedAt == nil`, the old
        /// `modifiedAt`.
        case wholeRecord
    }

    @Test(arguments: Write.allCases)
    func aWriteBeforeTheRecheckIsSeen(_ write: Write) throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try store.insert(deletedAt: purgeStart)
        try store.write(id) { $0.touch(purgeStart) }
        try store.see(at: purgeStart)
        let retrashedAt = purgeStart.addingTimeInterval(39 * purgeDay)

        let report = try store.perform(
            hooks: TrashPurge.Hooks(beforeRecheck: { _ in
                do {
                    try store.write(id) { document in
                        switch write {
                        case .restore:
                            document.deletedAt = nil
                            document.touch(purgeDue)
                        case .trashedAgain:
                            document.deletedAt = retrashedAt
                            document.touch(retrashedAt)
                        case .perFieldEdit:
                            document.title = "Edited elsewhere"
                            document.touch(purgeDue)
                        case .wholeRecord:
                            document.deletedAt = nil
                            document.modifiedAt = document.createdAt.addingTimeInterval(-60)
                        }
                    }
                } catch {
                    Issue.record("the write was not saved: \(error)")
                }
            }))
        #expect(report.due == 1)
        #expect(report.deleted == 0, "\(write.rawValue): \(report)")
        #expect(report.skippedAsChanged == 1, "\(write.rawValue): \(report)")
        let row = try #require(try store.documents()[id], "\(write.rawValue): the document is gone")
        #expect(try store.blobCounts() == [1, 1, 1])

        // The next run plans again.
        let next = try store.perform()
        switch write {
        case .restore, .wholeRecord:
            #expect(!row.trashed)
            #expect(next.trashed == 0)
            #expect(try store.documents()[id] != nil)
        case .trashedAgain:
            #expect(row.trashed)
            #expect(next.deleted == 0, "a new 37 days")
            #expect(
                store.sightings.all == [TrashSighting.Key(instanceID: row.instanceID, deletedAt: retrashedAt): purgeDue]
            )
        case .perFieldEdit:
            // Merged per field, the document stays trashed and goes at the next due run.
            #expect(row.trashed)
            #expect(next.deleted == 1)
            #expect(try store.documents()[id] == nil)
        }
    }
}
