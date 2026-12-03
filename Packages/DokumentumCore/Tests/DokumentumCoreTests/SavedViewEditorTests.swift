import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

/// Writing saved views (pklnx/dokumentum-legacy#15, part 4): a new view goes after the others; a rename writes only `name` and a move only
/// `sortOrder`, so the stored filter stays byte for byte, also one a newer build set; a move writes one record, or
/// every changed one on a renumbering; a view gone meanwhile is reported; a failed save leaves nothing pending.
@MainActor
struct SavedViewEditorTests {
    private static let created = Date(timeIntervalSinceReferenceDate: 800_000_000)
    /// A filter a newer build wrote (a top-level key this build does not know), with whitespace no build of this one
    /// writes: any re-encoding would change it.
    private static let newerFilter = #"{ "v": 1, "text": "strom", "tokens": [], "until": "2027-01-01" }"#

    /// Every stored field of a view.
    private struct Stored: Equatable {
        var id: UUID
        var createdAt: Date
        var name: String
        var sortOrder: Int
        var filter: String

        init(_ view: SavedView) {
            id = view.id
            createdAt = view.createdAt
            name = view.name
            sortOrder = view.sortOrder
            filter = view.filter
        }
    }

    private static func criteria(_ text: String) -> SavedViewCriteria {
        SavedViewCriteria(text: text, tokens: [.inbox])!
    }

    private func views(in context: ModelContext) throws -> [UUID: Stored] {
        Dictionary(
            uniqueKeysWithValues: try context.fetch(FetchDescriptor<SavedView>()).map { ($0.instanceID, Stored($0)) })
    }

    /// A view written by another device (another context), with `filter` as it stored it.
    @discardableResult
    private func insert(
        _ name: String, filter: String, sortOrder: Int, created: TimeInterval = 0, in container: ModelContainer
    ) throws -> UUID {
        let context = ModelContext(container)
        let view = SavedView(
            name: name, filter: filter, sortOrder: sortOrder, createdAt: Self.created.addingTimeInterval(created))
        context.insert(view)
        try context.save()
        return view.instanceID
    }

    @Test func aNewViewGoesAfterTheOthers() throws {
        let container = try TestSupport.makeContainer()
        let editor = SavedViewEditor(context: container.mainContext, now: { Self.created })
        let first = try editor.create(name: "  Strom  ", criteria: Self.criteria("strom"))
        let second = try editor.create(name: String(repeating: "x", count: 120), criteria: Self.criteria(""))
        let stored = try views(in: ModelContext(container))
        #expect(stored[first]?.sortOrder == 1_024)
        #expect(stored[second]?.sortOrder == 2_048)
        #expect(stored[first]?.name == "Strom")
        #expect(stored[second]?.name == String(repeating: "x", count: 100))
        #expect(stored[first]?.filter == Self.criteria("strom").storedValue)
        #expect(stored[first]?.createdAt == Self.created)
        #expect(first != second)
    }

    /// A rename writes `name` alone: every other field, the filter byte for byte, stays, also a newer build's filter
    /// that this build reads as `.newer` (the test deferred from pklnx/dokumentum-legacy#249, review B N7). An equal name writes nothing.
    @Test func aRenameWritesOnlyTheName() throws {
        let container = try TestSupport.makeContainer()
        let newer = try insert("Strom", filter: Self.newerFilter, sortOrder: 1_024, in: container)
        let current = try insert("Bank", filter: Self.criteria("bank").storedValue, sortOrder: 2_048, in: container)
        let before = try views(in: ModelContext(container))
        let editor = SavedViewEditor(context: container.mainContext)
        #expect(
            try container.mainContext.fetch(FetchDescriptor<SavedView>()).first { $0.instanceID == newer }?
                .savedFilter == .newer)

        #expect(try editor.rename(newer, to: " Strom 2027 ") == .saved)
        #expect(try editor.rename(current, to: "Konto") == .saved)
        #expect(try editor.rename(current, to: "Konto") == .unchanged)

        let after = try views(in: ModelContext(container))
        #expect(after[newer]?.filter == Self.newerFilter)
        #expect(after[newer]?.name == "Strom 2027")
        #expect(after[current]?.name == "Konto")
        for id in [newer, current] {
            var expected = try #require(before[id])
            expected.name = try #require(after[id]).name
            #expect(after[id] == expected)
        }
    }

    /// A move into a gap writes the moved view's number alone; a move with no gap left renumbers, in one save, every
    /// view whose number changes; a move to its own place writes nothing. Neither touches the filter.
    @Test func aMoveWritesOneRecordOrRenumbers() throws {
        let container = try TestSupport.makeContainer()
        let a = try insert("A", filter: Self.criteria("a").storedValue, sortOrder: 1_024, in: container)
        let b = try insert("B", filter: Self.newerFilter, sortOrder: 2_048, in: container)
        let c = try insert("C", filter: Self.criteria("c").storedValue, sortOrder: 3_072, in: container)
        let editor = SavedViewEditor(context: container.mainContext)
        let before = try views(in: ModelContext(container))

        #expect(try editor.move(c, to: 0) == .saved)
        var after = try views(in: ModelContext(container))
        #expect(after[c]?.sortOrder == 0)
        #expect(after[a] == before[a])
        #expect(after[b] == before[b])
        #expect(after[c]?.filter == before[c]?.filter)

        #expect(try editor.move(c, to: 0) == .unchanged)

        // Order c (0), b (1), a (1,024): moving a between c and b finds no integer left, so every view is renumbered
        // in steps of 1,024.
        let moved = try #require(
            try container.mainContext.fetch(FetchDescriptor<SavedView>()).first { $0.instanceID == b })
        moved.sortOrder = 1
        try container.mainContext.save()
        #expect(try editor.move(a, to: 1) == .saved)
        after = try views(in: ModelContext(container))
        #expect(after[c]?.sortOrder == 1_024)
        #expect(after[a]?.sortOrder == 2_048)
        #expect(after[b]?.sortOrder == 3_072)
        #expect(after[b]?.filter == Self.newerFilter)
    }

    /// Deleting removes the view and every copy sharing its `instanceID`, and no document.
    @Test func aDeleteRemovesTheViewAndItsCopies() throws {
        let container = try TestSupport.makeContainer()
        let kept = try insert("Kept", filter: Self.criteria("").storedValue, sortOrder: 1_024, in: container)
        let gone = try insert("Gone", filter: Self.criteria("").storedValue, sortOrder: 2_048, in: container)
        let context = ModelContext(container)
        let copy = SavedView(name: "Gone", filter: "", sortOrder: 2_048, createdAt: Self.created)
        copy.instanceID = gone
        context.insert(copy)
        context.insert(Document(title: "Untouched"))
        try context.save()

        #expect(try SavedViewEditor(context: container.mainContext).delete(gone) == .saved)
        let after = try ModelContext(container).fetch(FetchDescriptor<SavedView>())
        #expect(after.map(\.instanceID) == [kept])
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<Document>()) == 1)
    }

    /// A view deleted meanwhile (on the other device) is reported, and nothing is written.
    @Test func aViewGoneMeanwhileIsReported() throws {
        let container = try TestSupport.makeContainer()
        let other = try insert("Other", filter: Self.criteria("").storedValue, sortOrder: 1_024, in: container)
        let gone = try insert("Gone", filter: Self.criteria("").storedValue, sortOrder: 2_048, in: container)
        let editor = SavedViewEditor(context: container.mainContext)
        // Read into the main context first, as the library has it.
        _ = try container.mainContext.fetch(FetchDescriptor<SavedView>())
        let elsewhere = ModelContext(container)
        for view in try elsewhere.fetch(FetchDescriptor<SavedView>()) where view.instanceID == gone {
            elsewhere.delete(view)
        }
        try elsewhere.save()
        let before = try views(in: ModelContext(container))

        #expect(try editor.rename(gone, to: "New") == .noView)
        #expect(try editor.move(gone, to: 0) == .noView)
        #expect(try editor.delete(gone) == .noView)
        #expect(try views(in: ModelContext(container)) == before)
        #expect(before[other] != nil)
        #expect(!container.mainContext.hasChanges)
    }

    private struct SaveFailed: Error {}

    /// A failed save is rolled back: nothing of it stays pending for a later save.
    @Test func aFailedSaveLeavesNothingPending() throws {
        let container = try TestSupport.makeContainer()
        let view = try insert("Strom", filter: Self.criteria("").storedValue, sortOrder: 1_024, in: container)
        try insert("Bank", filter: Self.criteria("").storedValue, sortOrder: 2_048, in: container)
        let before = try views(in: ModelContext(container))
        let failing = SavedViewEditor(context: container.mainContext, save: { _ in throw SaveFailed() })
        #expect(throws: SaveFailed.self) { try failing.create(name: "New", criteria: Self.criteria("")) }
        #expect(throws: SaveFailed.self) { try failing.rename(view, to: "Lost") }
        #expect(throws: SaveFailed.self) { try failing.move(view, to: 1) }
        #expect(throws: SaveFailed.self) { try failing.delete(view) }
        #expect(!container.mainContext.hasChanges)
        try container.mainContext.save()
        #expect(try views(in: ModelContext(container)) == before)
    }
}
