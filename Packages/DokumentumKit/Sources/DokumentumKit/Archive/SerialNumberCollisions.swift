import Foundation

/// The documents that share an archive serial number (pklnx/dokumentum-legacy#14, part 3; plan §5): two devices that assign numbers offline can
/// both give out 42. After sync both documents show the collision in their info, with "Assign Next Number" as the fix.
/// Nothing renumbers them: the number may already be written on the paper.
///
/// - **Over the documents that have not expired**, trashed ones included: a trashed document keeps its number reserved
///   until the purge (pklnx/dokumentum-legacy#14, Q8), but a document whose time in the Trash has run out (`TrashRetention`) is one nobody can
///   find, so a collision with it is not shown; the purge resolves it.
/// - **Copies sharing an `instanceID` are one document**, the **first row of that `instanceID` in the list it is given**
///   standing for it (pklnx/dokumentum-legacy#344, part 1b-R of #32). The caller gives the collapsed list (`StoreLibrarySource.read`:
///   one row per `instanceID`, the pick, `CopyOrder.pick`), so the row is the one the list shows; `LibraryDocument` has
///   neither `modifiedAt` nor the token, so Kit cannot pick here. The row is chosen **before** the number filter: a pick
///   without a number is not replaced by a hidden copy that has one.
/// - Each number's documents come oldest first (`createdAt`, then `instanceID`).
public struct SerialNumberCollisions: Sendable, Equatable {
    /// Every number that more than one document has, with those documents.
    public let documents: [SerialNumber: [LibraryDocument]]

    /// The collisions among `documents`. Without `expiry`, no document counts as expired.
    /// - Parameter expiry: the Trash's rule and the moment it is read at (`LibraryModel` passes its own).
    public static func of(
        _ documents: [LibraryDocument], expiry: (retention: TrashRetention, moment: TrashRetention.Moment)? = nil
    ) -> SerialNumberCollisions {
        var shown: [UUID: LibraryDocument] = [:]
        for document in documents where shown[document.instanceID] == nil { shown[document.instanceID] = document }
        var byNumber: [SerialNumber: [LibraryDocument]] = [:]
        for document in shown.values {
            guard let number = document.serialNumber else { continue }
            if let expiry, let deletedAt = document.deletedAt,
                expiry.retention.isExpired(deletedAt: deletedAt, at: expiry.moment)
            {
                continue
            }
            byNumber[number, default: []].append(document)
        }
        return SerialNumberCollisions(
            documents: byNumber.filter { $0.value.count > 1 }.mapValues { $0.sorted(by: Self.oldestFirst) })
    }

    /// No collision at all.
    public var isEmpty: Bool { documents.isEmpty }

    /// The other documents that have the number of the document with `instanceID`, oldest first; empty when its number
    /// is its own.
    public func others(of instanceID: UUID) -> [LibraryDocument] {
        for list in documents.values where list.contains(where: { $0.instanceID == instanceID }) {
            return list.filter { $0.instanceID != instanceID }
        }
        return []
    }

    private static func oldestFirst(_ lhs: LibraryDocument, _ rhs: LibraryDocument) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.instanceID.uuidString < rhs.instanceID.uuidString
    }
}
