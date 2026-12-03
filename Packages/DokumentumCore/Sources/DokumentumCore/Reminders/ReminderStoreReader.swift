import DokumentumKit
import Foundation
import SwiftData

/// Reads the deadlines the reminders need (pklnx/dokumentum-legacy#12, part 3; plan §9): every `Document` row with a deadline day, in a context
/// of its own off the main actor, and never a text, file or thumbnail table (`ReminderSQLTests`). Of copies sharing an
/// `instanceID` only the pick (`DocumentCopies`, the last modified copy, pklnx/dokumentum-legacy#339) counts, chosen among all copies before
/// any filter. A day that
/// does not read as one (the read rule) is no deadline. A failed fetch throws, and the reconcile then changes nothing
/// (R2): a failed read is never "no deadlines".
public struct ReminderStoreReader: Sendable {
    public let container: ModelContainer

    public init(container: ModelContainer) {
        self.container = container
    }

    @concurrent
    public func read() async throws -> [ReminderDeadline] {
        try Self.read(in: container)
    }

    /// The same, synchronously, in a new context of `container` (the SQL test records one thread).
    public static func read(in container: ModelContainer) throws -> [ReminderDeadline] {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        // Copies sharing an `instanceID` (until the dedupe of #32): the pick stands for them (`DocumentCopies`, pklnx/dokumentum-legacy#339), as
        // in every other reader, chosen among **all** copies before anything else is looked at (review A N5 / B N7 of
        // pklnx/dokumentum-legacy#222): a pick without a deadline means no reminder, whatever another copy says. Two reads of the `Document`
        // table: the documents that have a deadline day on any copy, then every copy of those.
        let withDay = try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.deadlineDay != "" }))
        let instanceIDs = Array(Set(withDay.map(\.instanceID)))
        guard !instanceIDs.isEmpty else { return [] }
        let copies = try context.fetch(
            FetchDescriptor<Document>(predicate: #Predicate { instanceIDs.contains($0.instanceID) }))
        return DocumentCopies.picks(copies).compactMap { document in
            guard let deadline = document.deadline else { return nil }
            return ReminderDeadline(
                instanceID: document.instanceID, deadline: deadline, title: document.title,
                isTrashed: document.deletedAt != nil)
        }
    }
}
