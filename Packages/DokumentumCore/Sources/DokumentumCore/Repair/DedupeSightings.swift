import DokumentumKit
import Foundation

/// When this device first saw each group the dedupe plans, with the group's fingerprint (#32, part 3c, pklnx/dokumentum-legacy#363; plan rev 4
/// on #38, 1.3, G-settle): in the per-device `UserDefaults`, **never synced**, as the trash purge's `TrashSightings`.
/// The settle (`DedupeSettle`) counts the time on this device's own clock, so another device's sightings would mean
/// nothing here. A fresh install starts with none, so it deletes later than the other device, never earlier.
///
/// **Bound to one store.** The entries are stored with the store identifier they were taken on
/// (`ArchiveStore.storeIdentifier(of:)`, the file's `NSStoreUUID`), and read only by the same identifier: a new store
/// file (a reset, the local fallback's own file) starts with no sightings, and the next write replaces the old ones
/// (plan rev 4, 1.3; review N2). The local and the CloudKit choice open the same file (`ArchiveStore.storeURL`), so a
/// switch between them keeps the identifier and the sightings; whether an account change gives a new file is not
/// verified. Without an identifier nothing is ever read back, so `.importGate` (which needs an import of this store, and
/// none counts without an identifier) holds every group, and `.noGate` (which needs no settle) is not affected.
///
/// One dictionary under `defaultsKey`: the store identifier and an array of entries, each with the group `id`, the
/// fingerprint and the first sighting. Only pass 6 writes it, once per run in which it planned (`DedupePass`), right
/// after the settle decision and before any delete: the sightings of every group it plans, those of groups no longer
/// planned dropped (`DedupeSettle.plan`). A run where pass 6 did not run (an earlier pass wrote, failed or met another
/// save; the planning read failed) writes nothing, so it never drops what it did not look at.
///
/// **The relink sightings** (pklnx/dokumentum-legacy#408) are a second map of the same form under `relinkDefaultsKey`, keyed by the blob's
/// `instanceID`: when this device first saw each unlinked blob that pass 4 could link, with the fingerprint of what it
/// could link it to (`RelinkSettle`). Same store-identifier rule, so a store without an identifier never relinks on
/// `.importGate`. Only pass 4's wait writes it, on `.importGate`, in every run, and only when it changed (`RepairRun`).
/// There is one entry per blob that pass 4 would link now; a stray blob with no free document holds none. Each map is
/// written alone: a write of one leaves the other as it is.
public struct DedupeSightings: Sendable, Equatable {
    /// The key in the per-device defaults.
    public static let defaultsKey = "dedupeSightings"
    /// The key of the relink sightings (pklnx/dokumentum-legacy#408).
    public static let relinkDefaultsKey = "relinkSightings"

    /// The `UserDefaults` suite; `nil` is `UserDefaults.standard`.
    public let defaultsSuite: String?
    /// The store the sightings belong to; `nil` (none could be read) reads none back.
    public let storeIdentifier: String?

    public init(defaultsSuite: String? = nil, storeIdentifier: String?) {
        self.defaultsSuite = defaultsSuite
        self.storeIdentifier = storeIdentifier
    }

    /// What is stored, whatever store it belongs to: for Export state, which shows it as it is.
    public struct Stored: Sendable, Equatable {
        /// The identifier the entries were written with; `nil` when none was.
        public var storeIdentifier: String?
        public var sightings: [UUID: DedupeSighting]
    }

    /// The stored entries and their store identifier. An entry that does not read is skipped; an `id` stored twice, which
    /// only a damaged value could hold, keeps its latest sighting (a later one only delays).
    public var stored: Stored { stored(under: Self.defaultsKey) }

    /// The stored relink sightings (pklnx/dokumentum-legacy#408), as `stored`.
    public var storedRelink: Stored { stored(under: Self.relinkDefaultsKey) }

    /// The sightings of this store: none when they were written for another store, or when this one has no identifier.
    public var all: [UUID: DedupeSighting] { own(stored) }

    /// The relink sightings of this store (pklnx/dokumentum-legacy#408), as `all`.
    public var relinkAll: [UUID: DedupeSighting] { own(storedRelink) }

    /// Replaces every sighting with `sightings`, for this store, in one write; none leaves an empty list, never a
    /// removed key (pklnx/dokumentum-legacy#251, see `ProcessingFailures`). Entries of another store are replaced too.
    public func replace(with sightings: [UUID: DedupeSighting]) {
        replace(sightings, under: Self.defaultsKey, current: stored)
    }

    /// Replaces every relink sighting (pklnx/dokumentum-legacy#408), as `replace(with:)`; written only when it changed.
    public func replaceRelink(with sightings: [UUID: DedupeSighting]) {
        replace(sightings, under: Self.relinkDefaultsKey, current: storedRelink)
    }

    private func stored(under key: String) -> Stored {
        guard let fields = defaults.dictionary(forKey: key) else {
            return Stored(storeIdentifier: nil, sightings: [:])
        }
        var sightings: [UUID: DedupeSighting] = [:]
        for value in fields["sightings"] as? [Any] ?? [] {
            guard let entry = value as? [String: Any], let id = (entry["id"] as? String).flatMap(UUID.init),
                let fingerprint = entry["fingerprint"] as? String, let firstSeen = entry["firstSeen"] as? Date
            else { continue }
            if let other = sightings[id], other.firstSeen >= firstSeen { continue }
            sightings[id] = DedupeSighting(fingerprint: fingerprint, firstSeen: firstSeen)
        }
        return Stored(storeIdentifier: fields["storeIdentifier"] as? String, sightings: sightings)
    }

    private func own(_ stored: Stored) -> [UUID: DedupeSighting] {
        guard let storeIdentifier else { return [:] }
        return stored.storeIdentifier == storeIdentifier ? stored.sightings : [:]
    }

    private func replace(_ sightings: [UUID: DedupeSighting], under key: String, current: Stored) {
        guard current != Stored(storeIdentifier: storeIdentifier, sightings: sightings) else { return }
        let entries = sightings.sorted {
            ($0.value.firstSeen, $0.key.uuidString) < ($1.value.firstSeen, $1.key.uuidString)
        }
        .map { id, sighting -> [String: Any] in
            ["id": id.uuidString, "fingerprint": sighting.fingerprint, "firstSeen": sighting.firstSeen]
        }
        var value: [String: Any] = ["sightings": entries]
        if let storeIdentifier { value["storeIdentifier"] = storeIdentifier }
        defaults.set(value, forKey: key)
    }

    private var defaults: UserDefaults {
        defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }
}
