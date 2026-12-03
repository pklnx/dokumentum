import DokumentumKit
import Foundation
import SwiftData

/// The one place that writes saved views (pklnx/dokumentum-legacy#15, part 4): create, rename, move and delete, in the main context, which
/// the library reads, like `DocumentEditor`.
///
/// - **Only the fields that change.** CloudKit's last writer wins per field, so a rename writes only `name` and a move
///   only `sortOrder`: a rename on one device and a move on the other both survive. Neither ever writes `filter`, so a
///   filter a newer build set (`SavedViewFilter.newer`) stays byte for byte. Setting a value a view already has writes
///   nothing and does not save.
/// - **A move writes one record** (the midpoint of its new neighbours, `SavedViewOrder`), or, when no integer is left
///   between them, every view whose number changes, in one save.
/// - **Copies** sharing an `instanceID` are one view (`LibraryMapping`): an edit writes every copy, so the copy the
///   sidebar shows has the new value whichever one it is.
/// - **A view gone meanwhile** (deleted on the other device) is reported as `.noView`, and nothing is written.
/// - **A failed save is rolled back**, so nothing of it stays pending in the main context for a later save.
@MainActor
public struct SavedViewEditor {
    /// What an edit did.
    public enum Outcome: Sendable, Equatable {
        case saved
        /// The view already had that value, or already stands there: nothing was written.
        case unchanged
        /// No view with that `instanceID` (deleted meanwhile).
        case noView
    }

    /// A name is cut to this many characters (`""` shows as "Untitled view").
    public static let maxNameCharacters = 100

    public let context: ModelContext
    private let now: () -> Date
    private let saveContext: (ModelContext) throws -> Void

    /// - Parameters:
    ///   - context: the main context, so the library's read sees the edit at once.
    ///   - now: the clock for a new view's `createdAt`.
    ///   - save: saves the context; tests pass one that fails.
    public init(
        context: ModelContext, now: @escaping () -> Date = { Date() },
        save: @escaping (ModelContext) throws -> Void = { try $0.save() }
    ) {
        self.context = context
        self.now = now
        saveContext = save
    }

    /// The name as stored: without the whitespace around it, at most `maxNameCharacters` characters.
    public static func normalizedName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameCharacters))
    }

    /// Saves a new view with `criteria`, after every other view (`SavedViewOrder.appended`). Returns its `instanceID`.
    @discardableResult
    public func create(name: String, criteria: SavedViewCriteria) throws -> UUID {
        let order = SavedViewOrder.appended(after: try entries())
        let view = SavedView(
            name: Self.normalizedName(name), filter: criteria.storedValue, sortOrder: order, createdAt: now())
        context.insert(view)
        try save()
        return view.instanceID
    }

    /// Renames the view `instanceID`: writes only `name`.
    @discardableResult
    public func rename(_ instanceID: UUID, to name: String) throws -> Outcome {
        let copies = try fetch(instanceID)
        guard !copies.isEmpty else { return .noView }
        let name = Self.normalizedName(name)
        let changed = copies.filter { $0.name != name }
        guard !changed.isEmpty else { return .unchanged }
        for view in changed { view.name = name }
        try save()
        return .saved
    }

    /// Moves the view `instanceID` to `index` of the sidebar order (an index into the order without it, as
    /// `SavedViewOrder.move` takes it): writes only `sortOrder`, of the moved view or, on a renumbering, of every view
    /// whose number changes.
    @discardableResult
    public func move(_ instanceID: UUID, to index: Int) throws -> Outcome {
        let views = try context.fetch(FetchDescriptor<SavedView>())
        guard views.contains(where: { $0.instanceID == instanceID }) else { return .noView }
        let numbers = SavedViewOrder.move(instanceID, to: index, in: Self.entries(of: views))
        let changed = views.filter { view in numbers[view.instanceID].map { $0 != view.sortOrder } ?? false }
        guard !changed.isEmpty else { return .unchanged }
        for view in changed {
            if let number = numbers[view.instanceID] { view.sortOrder = number }
        }
        try save()
        return .saved
    }

    /// Deletes the view `instanceID`, every copy of it. The documents it lists are not touched: a view holds none.
    @discardableResult
    public func delete(_ instanceID: UUID) throws -> Outcome {
        let copies = try fetch(instanceID)
        guard !copies.isEmpty else { return .noView }
        for view in copies { context.delete(view) }
        try save()
        return .saved
    }

    // MARK: Reading

    private func fetch(_ instanceID: UUID) throws -> [SavedView] {
        try context.fetch(FetchDescriptor<SavedView>(predicate: #Predicate { $0.instanceID == instanceID }))
    }

    private func entries() throws -> [SavedViewOrder.Entry] {
        Self.entries(of: try context.fetch(FetchDescriptor<SavedView>()))
    }

    /// One entry per `instanceID`, the oldest copy's, as the sidebar reads them (`LibraryMapping`).
    private static func entries(of views: [SavedView]) -> [SavedViewOrder.Entry] {
        var oldest: [UUID: SavedView] = [:]
        for view in views {
            if let kept = oldest[view.instanceID],
                (kept.createdAt, kept.id.uuidString) <= (view.createdAt, view.id.uuidString)
            {
                continue
            }
            oldest[view.instanceID] = view
        }
        return oldest.values.map {
            SavedViewOrder.Entry(instanceID: $0.instanceID, sortOrder: $0.sortOrder, createdAt: $0.createdAt)
        }
    }

    // MARK: Writing

    /// Saves, or discards every unsaved change of the context and rethrows.
    private func save() throws {
        do {
            try saveContext(context)
        } catch {
            context.rollback()
            throw error
        }
    }
}
