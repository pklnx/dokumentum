import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

/// Reading saved views from the store (pklnx/dokumentum-legacy#15, part 4): the sidebar's snapshot lists one view per `instanceID`, the oldest,
/// in the synced order; a chip of a merged record follows its chain; a chip whose record is unknown makes the view
/// match nothing; views this build cannot read are listed too. Reading never writes.
@MainActor
struct SavedViewReadTests {
    private static let created = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func view(
        _ name: String, filter: String, sortOrder: Int, created: TimeInterval = 0, in context: ModelContext
    ) -> SavedView {
        let view = SavedView(
            name: name, filter: filter, sortOrder: sortOrder, createdAt: Self.created.addingTimeInterval(created))
        context.insert(view)
        return view
    }

    private func read(_ container: ModelContainer) throws -> LibrarySnapshot {
        try StoreLibrarySource.read(in: ModelContext(container), includingSavedViews: true)
    }

    /// One per `instanceID`, the oldest copy; by `sortOrder`, then `createdAt`, then `instanceID`. The search's and the
    /// intents' read (`includingSavedViews` off) has none.
    @Test func theSnapshotListsOneViewPerInstanceIDInOrder() throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let filter = SavedViewCriteria(text: "", tokens: [.inbox])!.storedValue
        let third = view("Third", filter: filter, sortOrder: 3_072, in: context)
        let first = view("First", filter: filter, sortOrder: 1_024, created: 5, in: context)
        let second = view("Second", filter: filter, sortOrder: 1_024, created: 10, in: context)
        // A later copy of the first view, with another name and number: the oldest copy is the one listed.
        let copy = view("Copy", filter: filter, sortOrder: 9_999, created: 20, in: context)
        copy.instanceID = first.instanceID
        try context.save()

        let snapshot = try read(container)
        #expect(snapshot.savedViews.map(\.name) == ["First", "Second", "Third"])
        #expect(snapshot.savedViews.map(\.instanceID) == [first.instanceID, second.instanceID, third.instanceID])
        #expect(snapshot.savedViews.first?.content == .search(text: "", tokens: [.inbox]))
        #expect(try StoreLibrarySource.read(in: ModelContext(container)).savedViews.isEmpty)
    }

    /// A chip of a merged tag, correspondent or type stands for the live record its chain ends at; a chip whose record
    /// is unknown, or of another kind, or whose chain ends nowhere, makes the view `.missingReference`; the store's
    /// filter is never rewritten.
    @Test func chipsFollowTheirChainOrMakeTheViewMissing() throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let live = DokumentumCore.Tag(name: "Steuer", createdAt: Self.created)
        let merged = DokumentumCore.Tag(name: "Steuern", createdAt: Self.created)
        merged.mergedIntoID = live.id
        merged.mergedAt = Self.created
        let lost = Correspondent(name: "Lost", createdAt: Self.created)
        lost.mergedIntoID = UUID()
        lost.mergedAt = Self.created
        let type = DocumentType(name: "Rechnung", createdAt: Self.created)
        for record in [live, merged] { context.insert(record) }
        context.insert(lost)
        context.insert(type)
        let followed = SavedViewCriteria(
            text: "2024", tokens: [.tag(merged.instanceID), .documentType(type.instanceID)])!.storedValue
        let unknown = SavedViewCriteria(text: "", tokens: [.tag(UUID())])!.storedValue
        let otherKind = SavedViewCriteria(text: "", tokens: [.correspondent(type.instanceID)])!.storedValue
        let endsNowhere = SavedViewCriteria(text: "", tokens: [.correspondent(lost.instanceID)])!.storedValue
        for (number, filter) in [followed, unknown, otherKind, endsNowhere].enumerated() {
            _ = view("\(number)", filter: filter, sortOrder: number * 1_024, in: context)
        }
        try context.save()

        let views = try read(container).savedViews
        #expect(views.map(\.name) == ["0", "1", "2", "3"])
        #expect(
            views[0].content == .search(text: "2024", tokens: [.tag(live.instanceID), .documentType(type.instanceID)]))
        for view in views.dropFirst() {
            #expect(view.content == .missingReference, "\(view.name)")
        }
        // Reading wrote nothing back.
        let stored = try ModelContext(container).fetch(FetchDescriptor<SavedView>()).sorted {
            $0.sortOrder < $1.sortOrder
        }
        #expect(stored.map(\.filter) == [followed, unknown, otherKind, endsNowhere])
    }

    /// A view a newer build set, an unreadable one and one that came back holding only its name (deleted on one device
    /// while renamed on the other, Revision 1 N5) are listed; the mapping gives them no chips. A Favorites chip is this
    /// build's own since pklnx/dokumentum-legacy#14's part 3, read as the search's chip.
    @Test func viewsThisBuildCannotReadAreListed() throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let newer = #"{"v":2,"text":"","tokens":[]}"#
        _ = view("Newer", filter: newer, sortOrder: 1_024, in: context)
        _ = view("Garbage", filter: "{not json", sortOrder: 2_048, in: context)
        // As the mirroring would bring back such a record: every other field at its default.
        let bare = SavedView(name: "Only a name", filter: "", sortOrder: 0)
        context.insert(bare)
        let favorites = SavedViewCriteria(text: "", tokens: [.favorites])!.storedValue
        _ = view("Favorites", filter: favorites, sortOrder: 4_096, in: context)
        try context.save()

        let views = try read(container).savedViews
        #expect(views.map(\.name) == ["Only a name", "Newer", "Garbage", "Favorites"])
        #expect(views.map(\.content) == [.unreadable, .newer, .unreadable, .search(text: "", tokens: [.favorites])])
        let stored = try ModelContext(container).fetch(FetchDescriptor<SavedView>())
        #expect(Set(stored.map(\.filter)) == [newer, "{not json", "", favorites])
    }
}
