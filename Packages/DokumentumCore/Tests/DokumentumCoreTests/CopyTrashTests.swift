import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Trash and restore touch only the pick, and mixed trash (pklnx/dokumentum-legacy#339, part 1b-W of #32; tests 6, 9a and the clock rule of 13).
@MainActor
struct CopyTrashTests {
    static let start = processingStart

    // MARK: Test 6, trash and restore

    /// Edit one copy, trash it, restore it, with the edited copy's token the smaller and the larger. The edited copy is
    /// the one that was the pick (modified last). It is shown, as the pick, in the Trash and after the restore, each
    /// time, and `modifiedAt` changes on it only. *Counter-proof:* touching every copy gives both the same
    /// `modifiedAt` and the smaller token decides, which flips the pick when the edited copy has the larger token.
    @Test(arguments: [true, false])
    func theEditedCopyStaysTheShownOneThroughTrashAndRestore(editedHasTheSmallerToken: Bool) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let (editedToken, otherToken) = editedHasTheSmallerToken ? (1, 2) : (2, 1)
        let id = try TestSupport.insertCopies(
            [
                CopySpec("Other", token: copyToken(otherToken), modifiedAt: Self.start),
                CopySpec("Edited", token: copyToken(editedToken), modifiedAt: Self.start.addingTimeInterval(5)),
            ], into: store.container)
        let context = store.container.mainContext

        let edited = try DocumentEditor(context: context, now: { Self.start.addingTimeInterval(10) }).apply(
            .title("Changed"), to: id)
        #expect(edited == .saved)
        func shown() throws -> String? { try ProcessingQueue.fetch(id, in: ModelContext(store.container))?.title }
        #expect(try shown() == "Changed")

        let trashedAt = Self.start.addingTimeInterval(20)
        #expect(try DocumentTrash(context: context, now: { trashedAt }).moveToTrash([id]) == [id])
        var rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows["Changed"]?.deletedAt == trashedAt && rows["Other"]?.deletedAt == trashedAt)
        #expect(rows["Changed"]?.modifiedAt == trashedAt, "the pick is touched")
        #expect(rows["Other"]?.modifiedAt == Self.start, "the other copy is not")
        #expect(try shown() == "Changed", "shown in the Trash")

        let restoredAt = Self.start.addingTimeInterval(30)
        #expect(try DocumentTrash(context: context, now: { restoredAt }).restore([id]) == [id])
        rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows["Changed"]?.deletedAt == nil && rows["Other"]?.deletedAt == nil)
        #expect(rows["Changed"]?.modifiedAt == restoredAt)
        #expect(rows["Other"]?.modifiedAt == Self.start)
        #expect(try shown() == "Changed", "shown after the restore")
    }

    /// The first mixed branch of a move: the pick is trashed, the other copy live. The move sets `deletedAt` on the live
    /// copy and touches nothing, and still returns the `instanceID` as moved (the undo notice needs it).
    @Test func movingWhenThePickIsAlreadyTrashedTouchesNothing() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let trashedAt = Self.start.addingTimeInterval(5)
        let id = try TestSupport.insertCopies(
            [
                CopySpec("Live", token: copyToken(1), modifiedAt: Self.start),
                CopySpec("Pick", token: copyToken(2), modifiedAt: Self.start.addingTimeInterval(10)).with {
                    $0.deletedAt = trashedAt
                },
            ], into: store.container)
        let now = Self.start.addingTimeInterval(20)

        let moved = try DocumentTrash(context: store.container.mainContext, now: { now }).moveToTrash([id])

        #expect(moved == [id])
        let rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows["Live"]?.deletedAt == now)
        #expect(rows["Pick"]?.deletedAt == trashedAt)
        #expect(rows["Live"]?.modifiedAt == Self.start && rows["Pick"]?.modifiedAt == Self.start.addingTimeInterval(10))
    }

    /// The second mixed branch of a restore: the pick is live, the other copy trashed. The restore clears `deletedAt` on
    /// the other copy and touches nothing, and still returns the `instanceID`.
    @Test func restoringWhenThePickIsLiveTouchesNothing() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(
            [
                CopySpec("Trashed", token: copyToken(1), modifiedAt: Self.start).with {
                    $0.deletedAt = Self.start.addingTimeInterval(5)
                },
                CopySpec("Pick", token: copyToken(2), modifiedAt: Self.start.addingTimeInterval(10)),
            ], into: store.container)

        let restored = try DocumentTrash(
            context: store.container.mainContext, now: { Self.start.addingTimeInterval(20) }
        ).restore([id])

        #expect(restored == [id])
        let rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows["Trashed"]?.deletedAt == nil)
        #expect(
            rows["Trashed"]?.modifiedAt == Self.start && rows["Pick"]?.modifiedAt == Self.start.addingTimeInterval(10))
    }

    /// A restore that refuses an expired pick but restores an unexpired other copy touches nothing either (the existing
    /// per-copy rule, kept), and the pick keeps its `deletedAt`.
    @Test func restoringAnUnexpiredCopyBesideAnExpiredPickTouchesNothing() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let now = Self.start
        let expired = now.addingTimeInterval(-40 * 86_400)
        let recent = now.addingTimeInterval(-5 * 86_400)
        let id = try TestSupport.insertCopies(
            [
                CopySpec("Recent", token: copyToken(1), modifiedAt: Self.start).with { $0.deletedAt = recent },
                CopySpec("Pick", token: copyToken(2), modifiedAt: Self.start.addingTimeInterval(10)).with {
                    $0.deletedAt = expired
                },
            ], into: store.container)

        let restored = try DocumentTrash(context: store.container.mainContext, now: { now }).restore([id])

        #expect(restored == [id])
        let rows = try TestSupport.rows(of: id, in: store.container)
        #expect(rows["Recent"]?.deletedAt == nil)
        #expect(rows["Pick"]?.deletedAt == expired, "the expired pick stays")
        #expect(
            rows["Recent"]?.modifiedAt == Self.start && rows["Pick"]?.modifiedAt == Self.start.addingTimeInterval(10))
    }

    // MARK: Test 9a, mixed trash

    /// The trashed pick hides a live copy. **The live copy has the smaller token and an earlier `modifiedAt`**; otherwise
    /// "the pick ignoring `modifiedAt`" passes. While the pick is trashed, the editor refuses the document (`.trashed`).
    /// When the pick is deleted, by the purge or by Empty Trash, the live copy is the pick and the editor edits it; the live
    /// copy is never deleted. *Counter-proof:* the pick ignoring `modifiedAt` makes the live copy the pick from the start,
    /// so the first expectation fails.
    @Test func aTrashedPickHidesTheLiveCopyUntilItIsDeletedByThePurge() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(Self.mixedTrash(), into: store.container)
        let editor = DocumentEditor(context: store.container.mainContext, now: { purgeDue })
        #expect(try editor.apply(.favorite(true), to: id) == .trashed, "the trashed pick is the shown copy")
        try store.see(at: purgeStart)

        let report = try store.perform()

        #expect(report.deleted == 1)
        let remaining = try store.documents().values.map(\.title)
        #expect(remaining == ["Live"], "the live copy is never deleted")
        #expect(try editor.apply(.favorite(true), to: id) == .saved, "the live copy is the pick now")
    }

    @Test func aTrashedPickHidesTheLiveCopyUntilItIsDeletedByEmptyTrash() throws {
        let store = try PurgeStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(Self.mixedTrash(), into: store.container)
        let context = store.container.mainContext
        let editor = DocumentEditor(context: context, now: { purgeDue })
        #expect(try editor.apply(.favorite(true), to: id) == .trashed, "the trashed pick is the shown copy")

        let deleted = try DocumentTrash(context: context, now: { purgeDue }).emptyTrash(confirmed: [id])

        #expect(deleted == [id])
        #expect(try store.documents().values.map(\.title) == ["Live"], "the live copy is never deleted")
        #expect(try editor.apply(.favorite(true), to: id) == .saved, "the live copy is the pick now")
    }

    private static func mixedTrash() -> [CopySpec] {
        [
            CopySpec("Live", token: copyToken(1), modifiedAt: purgeStart, createdAt: purgeStart),
            CopySpec(
                "Trashed pick", token: copyToken(2), modifiedAt: purgeStart.addingTimeInterval(100),
                createdAt: purgeStart.addingTimeInterval(1)
            ).with { $0.deletedAt = purgeStart },
        ]
    }

    // MARK: Test 13, the clock rule for the editor, the move and the restore

    enum Writer: String, CaseIterable, CustomStringConvertible {
        case editor, moveToTrash, restore
        var description: String { rawValue }
    }

    enum Clock: String, CaseIterable, CustomStringConvertible {
        /// The writer's clock is behind both copies.
        case behind
        /// `now` is at least 1 ms after every copy.
        case sane
        var description: String { rawValue }
    }

    /// For each writer: the pick is ahead of `now` by more than its gap to the other copy, the write happens, and the pick
    /// is still the pick. **The new `modifiedAt` is exactly the latest date of all copies plus 1 ms**; with a sane
    /// clock it is exactly the whole millisecond of `now`. *Counter-proof:* the raw `now` flips the pick for each writer.
    @Test(arguments: Writer.allCases, Clock.allCases)
    func theWriteKeepsThePickByTheClockRule(writer: Writer, clock: Clock) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let now = Self.start.addingTimeInterval(hour)
        let (other, pick) =
            clock == .behind
            ? (now.addingTimeInterval(500), now.addingTimeInterval(800))
            : (now.addingTimeInterval(-500), now.addingTimeInterval(-300))
        let trashed = writer == .restore ? now.addingTimeInterval(-86_400) : nil
        let id = try TestSupport.insertCopies(
            [
                CopySpec("Other", token: copyToken(1), modifiedAt: other).with { $0.deletedAt = trashed },
                CopySpec("Pick", token: copyToken(2), modifiedAt: pick).with { $0.deletedAt = trashed },
            ], into: store.container)
        let context = store.container.mainContext

        switch writer {
        case .editor: try DocumentEditor(context: context, now: { now }).apply(.favorite(true), to: id)
        case .moveToTrash: try DocumentTrash(context: context, now: { now }).moveToTrash([id])
        case .restore: try DocumentTrash(context: context, now: { now }).restore([id])
        }

        let rows = try TestSupport.rows(of: id, in: store.container)
        let expected =
            clock == .behind
            ? CopyDates.date(milliseconds: SavedViewOrder.milliseconds(pick) + 1) : CopyDates.wholeMilliseconds(now)
        #expect(rows["Pick"]?.modifiedAt == expected)
        #expect(rows["Other"]?.modifiedAt == other, "the other copy is not touched")
        #expect(try ProcessingQueue.fetch(id, in: ModelContext(store.container))?.title == "Pick")
    }

    /// A document without copies gets exactly the whole millisecond of `now`, from each writer.
    @Test(arguments: Writer.allCases)
    func aDocumentWithoutCopiesGetsTheWholeMillisecondOfNow(writer: Writer) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let now = Self.start.addingTimeInterval(hour).addingTimeInterval(0.000_7)
        let trashed = writer == .restore ? now.addingTimeInterval(-86_400) : nil
        let id = try TestSupport.insertCopies(
            [
                CopySpec("Alone", token: copyToken(1), modifiedAt: now.addingTimeInterval(800)).with {
                    $0.deletedAt = trashed
                }
            ], into: store.container)
        let context = store.container.mainContext

        switch writer {
        case .editor: try DocumentEditor(context: context, now: { now }).apply(.favorite(true), to: id)
        case .moveToTrash: try DocumentTrash(context: context, now: { now }).moveToTrash([id])
        case .restore: try DocumentTrash(context: context, now: { now }).restore([id])
        }

        #expect(
            try TestSupport.rows(of: id, in: store.container)["Alone"]?.modifiedAt == CopyDates.wholeMilliseconds(now))
    }
}
