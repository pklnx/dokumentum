import DokumentumKit
import Foundation

/// When this device first saw each trashed document with its `deletedAt` (pklnx/dokumentum-legacy#16, part 1b; plan §1, "Why `firstSeen`"):
/// in the per-device `UserDefaults`, never synced, as the processing queue's `ClaimSightings` (pklnx/dokumentum-legacy#97). The purge keeps a
/// document 37 days of this device's time from the later of `deletedAt` and this sighting
/// (`TrashRetention.purgeTime`), so a `deletedAt` that a slow clock wrote never purges early.
///
/// One array under `defaultsKey`; each entry holds the `instanceID`, the `deletedAt` and `firstSeen`. Only the purge
/// writes it, once per run, after its saves: the sightings of every trashed row it read, those of rows no longer
/// trashed or gone dropped (`TrashPurgeRules.plan`). A fresh install starts with none, so it purges old trash later
/// than the other device, never earlier.
public struct TrashSightings: Sendable {
    /// The key in the per-device defaults.
    public static let defaultsKey = "trashPurgeSightings"

    /// The `UserDefaults` suite; `nil` is `UserDefaults.standard`.
    public let defaultsSuite: String?

    public init(defaultsSuite: String? = nil) {
        self.defaultsSuite = defaultsSuite
    }

    /// Every sighting, by document and `deletedAt`. An entry that does not read is skipped.
    public var all: [TrashSighting.Key: Date] {
        let stored = defaults.array(forKey: Self.defaultsKey) ?? []
        var sightings: [TrashSighting.Key: Date] = [:]
        for value in stored {
            guard let fields = value as? [String: Any], let id = (fields["instanceID"] as? String).flatMap(UUID.init),
                let deletedAt = fields["deletedAt"] as? Date, let firstSeen = fields["firstSeen"] as? Date
            else { continue }
            let key = TrashSighting.Key(instanceID: id, deletedAt: deletedAt)
            sightings[key] = min(sightings[key] ?? firstSeen, firstSeen)
        }
        return sightings
    }

    /// Replaces every sighting with `sightings`, in one write; none leaves an empty list, never a removed key (pklnx/dokumentum-legacy#251,
    /// see `ProcessingFailures`).
    public func replace(with sightings: [TrashSighting.Key: Date]) {
        guard sightings != all else { return }
        let stored = sightings.sorted {
            ($0.value, $0.key.instanceID.uuidString) < ($1.value, $1.key.instanceID.uuidString)
        }
        .map { key, firstSeen -> [String: Any] in
            ["instanceID": key.instanceID.uuidString, "deletedAt": key.deletedAt, "firstSeen": firstSeen]
        }
        defaults.set(stored, forKey: Self.defaultsKey)
    }

    private var defaults: UserDefaults {
        defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }
}
