import DokumentumKit
import Foundation
import SwiftData

/// The documents processing has not finished yet, for the app's background tasks (plan of pklnx/dokumentum-legacy#6, part 5): whether the
/// app asks for a processing task when it goes to the background, and how far a continued-processing task got.
public enum OpenDocuments {
    /// How many documents are `pending`, `processing` or `classify` (waiting for the classification step, #1 review N2)
    /// and not trashed (a trashed one waits for its restore, so it
    /// is no work for a background task), counted by `instanceID`: copies that share one count once, and **by the
    /// pick** (`DocumentCopies`, pklnx/dokumentum-legacy#339): a document counts only if its pick is open and not trashed, so a hidden open
    /// copy that nothing will process adds no work. With `instanceIDs`, only those documents count; one that is gone
    /// counts as finished.
    ///
    /// Reads `Document` rows only, in a fresh context, so it sees what the queue saved. The predicate fetch is a
    /// filter; if it returns rows, a second fetch reads every row of their `instanceID`s (no blob, no prefetch). No
    /// `propertiesToFetch`: SwiftData ignores it, and the pick needs `modifiedAt` and `tiebreaker`.
    public static func count(in container: ModelContainer, among instanceIDs: Set<UUID>? = nil) throws -> Int {
        let pending = ProcessingState.pending.storedValue ?? "pending"
        let processing = ProcessingState.processing.storedValue ?? "processing"
        let classify = ProcessingState.classify.storedValue ?? "classify"
        let context = ModelContext(container)
        let descriptor: FetchDescriptor<Document>
        if let instanceIDs {
            guard !instanceIDs.isEmpty else { return 0 }
            let ids = Array(instanceIDs)
            descriptor = FetchDescriptor(
                predicate: #Predicate {
                    ids.contains($0.instanceID)
                        && ($0.processingStateRaw == pending || $0.processingStateRaw == processing
                            || $0.processingStateRaw == classify)
                        && $0.deletedAt == nil
                })
        } else {
            descriptor = FetchDescriptor(
                predicate: #Predicate {
                    ($0.processingStateRaw == pending || $0.processingStateRaw == processing
                        || $0.processingStateRaw == classify) && $0.deletedAt == nil
                })
        }
        let candidates = Set(try context.fetch(descriptor).map(\.instanceID))
        guard !candidates.isEmpty else { return 0 }
        return DocumentCopies.picks(try DocumentCopies.fetchAll(candidates, in: context)).filter {
            $0.deletedAt == nil
                && ($0.processingStateRaw == pending || $0.processingStateRaw == processing
                    || $0.processingStateRaw == classify)
        }.count
    }
}
