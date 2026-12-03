import Foundation

/// An unlinked blob that pass 4 could link now: its `documentID` has documents that hold no blob of its kind
/// (`RepairPlanner.freeDocuments(of:in:)`).
public struct RelinkCandidate: Hashable, Sendable {
    /// The blob's `instanceID`.
    public var blob: UUID
    public var kind: BlobKind
    public var documentID: UUID
    /// The `instanceID`s of the free documents of `documentID`, in `keeperOrder`.
    public var freeDocuments: [UUID]

    public init(blob: UUID, kind: BlobKind, documentID: UUID, freeDocuments: [UUID]) {
        self.blob = blob
        self.kind = kind
        self.documentID = documentID
        self.freeDocuments = freeDocuments
    }
}

/// What one relink settle decision says: the blobs pass 4 may link, how many wait, and the sightings to keep.
public struct RelinkSettlePlan: Hashable, Sendable {
    /// The blobs pass 4 may link (`RepairContext.relinkable`); `nil` is every unlinked blob (`.noGate`, `.never`).
    public var relinkable: Set<UUID>?
    /// The number of candidates that wait for the settle.
    public var waiting: Int
    /// The sightings to store, by blob `instanceID`: one per candidate on `.importGate`, none otherwise.
    public var sightings: [UUID: DedupeSighting]
}

/// The wait of pass 4 on a store that syncs (pklnx/dokumentum-legacy#408). Pure, like `DedupeSettle`, whose gate it is: the clock, the
/// sightings, the mode and the gate's import start are inputs; Core keeps the sightings (`DedupeSightings`, the relink
/// map) and hashes the fingerprints.
///
/// **Why it waits.** A blob names its owner only by `documentID`, which copies share, and no field of it names the row it
/// was made for. So pass 4 cannot tell "this blob's document has not arrived yet" from "this blob's link was lost", and
/// on a store that syncs a guess can pair the blobs of copies differently from the other device; the dedupe's cascade
/// then deletes a kept document's blob on both devices (pklnx/dokumentum-legacy#408, B1 of the second review of pklnx/dokumentum-legacy#407).
///
/// **The rule.** On `.importGate` (a CloudKit store, also with the dedupe's CloudKit switch off: Core passes
/// `DedupeGate.relinkMode`, never `effectiveMode`), an unlinked blob may be linked only once pass 4 **could have linked
/// it**, on this device, for the settle length, and a successful import started after that:
/// - A blob holds a sighting only while it is a candidate (a free document of its `documentID` and kind exists). A blob
///   with no free document holds none, and an earlier one is dropped.
/// - The sighting's fingerprint is its kind, its `documentID`, the sorted `instanceID`s of its free documents and the
///   sorted per-device identities of **every** document row of its `id` (copies of one `instanceID` included). Another
///   set of free documents, or any row of the `id` that arrives or goes (so a copy that becomes the pick by arriving),
///   starts the wait again. An edit does not, even one that makes an existing copy the pick: that row was there for the
///   whole wait.
/// - It is released when `DedupeSettle.mayGo` says so for its first sighting: the last successful import started at
///   least the settle length after it.
///
/// `.noGate` (a local store) and `.never` (tests, in-memory stores, a `-UITest*` launch on a store of its own, the local
/// fallback's own file) link at once, as before pklnx/dokumentum-legacy#408, and keep no sightings. The synced file whose mode is not
/// `.importGate` (a CloudKit choice opened locally, a `-UITest*` launch on the synced file) reaches this type as
/// `.importGate` with no import start (Core's `DedupeGate.relinkMode` and `relinkImportStart`, pklnx/dokumentum-legacy#416), so it links
/// nothing and keeps the sightings it is given.
public enum RelinkSettle {
    /// The version of `canonicalText`'s format. A new one restarts every wait once.
    public static let formatVersion = 1

    /// The unlinked blobs that pass 4 could link now, each with its free documents, in `keeperOrder` of the blobs per
    /// kind. A blob without a `documentID` or without a free document is not one.
    public static func candidates(in snapshot: RepairSnapshot) -> [RelinkCandidate] {
        var candidates: [RelinkCandidate] = []
        for kind in BlobKind.allCases {
            let free = RepairPlanner.freeDocuments(of: kind, in: snapshot)
            let blobs = snapshot.blobs.filter { $0.kind == kind && $0.linkedDocumentInstanceID == nil }
            for blob in RepairPlanner.keeperOrder(blobs) {
                guard let documentID = blob.documentID, let documents = free[documentID], !documents.isEmpty else {
                    continue
                }
                candidates.append(
                    RelinkCandidate(
                        blob: blob.instanceID, kind: kind, documentID: documentID,
                        freeDocuments: documents.map(\.instanceID)))
            }
        }
        return candidates
    }

    /// The text of a candidate's fingerprint, which Core hashes (SHA-256, as the dedupe's) and stores. `rows` are the
    /// opaque per-device identities of every document row of the candidate's `id` (Core's `DedupeKey` encodings);
    /// their order does not matter. Every part is length-prefixed or of fixed form, so no value moves a boundary.
    public static func canonicalText(of candidate: RelinkCandidate, rows: [String]) -> String {
        let free = sortedBytewise(candidate.freeDocuments.map(\.uuidString))
        let lines =
            [
                "relink-fingerprint v\(formatVersion)", lengthPrefixed(candidate.kind.rawValue),
                candidate.documentID.uuidString, "free \(free.count)",
            ] + free
            + ["rows \(rows.count)"] + sortedBytewise(rows.map(lengthPrefixed))
        return lines.joined(separator: "\n")
    }

    /// The decision for one run. `candidates` are the candidates with their hashed fingerprints (`id` is the blob's
    /// `instanceID`), `sightings` the stored ones; `settle` the settle length (seven days; a Debug override sets
    /// minutes). The rule of a sighting (a new fingerprint restarts it, one dated in the future keeps its date, an import
    /// start after `now` does not count) is `DedupeSettle.plan`'s.
    public static func plan(
        candidates: [DedupeSettleGroup], sightings: [UUID: DedupeSighting], mode: TrashPurgeMode, now: Date,
        lastImportStart: Date?, settle: TimeInterval
    ) -> RelinkSettlePlan {
        guard mode == .importGate else { return RelinkSettlePlan(relinkable: nil, waiting: 0, sightings: [:]) }
        let settled = DedupeSettle.plan(
            groups: candidates, sightings: sightings, mode: .importGate, now: now, lastImportStart: lastImportStart,
            settle: settle)
        return RelinkSettlePlan(
            relinkable: Set(settled.released), waiting: settled.settling, sightings: settled.sightings)
    }

    private static func lengthPrefixed(_ value: String) -> String { "\(value.utf8.count):\(value)" }

    private static func sortedBytewise(_ values: [String]) -> [String] {
        values.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }
}
