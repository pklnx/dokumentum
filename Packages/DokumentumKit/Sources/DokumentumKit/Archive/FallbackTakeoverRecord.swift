import Foundation

/// Device-local evidence, owned on disk only by Core's `FallbackTakeoverRecordStore`.
public struct FallbackTakeoverRecord: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case inserted, forked, present
    }

    public struct Entry: Codable, Sendable, Equatable {
        public var fingerprint: String
        public var kind: Kind
        public var target: UUID
        public var firstExportLaunch: UUID?
        /// The CloudKit user (record name) current when `firstExportLaunch` was set (pklnx/dokumentum-legacy#54 item 11, part 3, the
        /// amendment for N2 of the review of pklnx/dokumentum-legacy#438): the gate counts the two exports for one account only. Optional, so
        /// a record written before it decodes; an entry with a mark but no account starts its gate over.
        public var firstExportAccount: String?
        /// The archive's rows of `target` the entry is bound to, as stored when it was written or last rebound: each
        /// row's `persistentModelID` in its encoded form, sorted (B1 of the second review of pklnx/dokumentum-legacy#438). A store never gives
        /// an identifier twice, so a row deleted and inserted again has another one. The release goes only by marks
        /// observed for these rows: rows that differ, or an entry without the field (written before it), start the gate
        /// over. Optional, so an older record decodes.
        public var targetRows: [String]?

        public init(
            fingerprint: String, kind: Kind, target: UUID, firstExportLaunch: UUID? = nil,
            firstExportAccount: String? = nil, targetRows: [String]? = nil
        ) {
            self.fingerprint = fingerprint
            self.kind = kind
            self.target = target
            self.firstExportLaunch = firstExportLaunch
            self.firstExportAccount = firstExportAccount
            self.targetRows = targetRows
        }

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(fingerprint, forKey: .fingerprint)
            try values.encode(kind, forKey: .kind)
            try values.encode(target, forKey: .target)
            try values.encode(firstExportLaunch, forKey: .firstExportLaunch)
            try values.encode(firstExportAccount, forKey: .firstExportAccount)
            try values.encode(targetRows, forKey: .targetRows)
        }
    }

    public enum Status: Sendable, Equatable {
        case valid, missing, damaged, foreign
        case unavailable(code: String)

        public var logText: String {
            switch self {
            case .valid: "valid"
            case .missing: "missing"
            case .damaged: "damaged"
            case .foreign: "foreign"
            case .unavailable(let code): "unavailable(\(code))"
            }
        }
    }

    public var format = 1
    public var fallbackStore: String
    public var archiveStore: String
    /// String keys make this a JSON object (a UUID-keyed Dictionary encodes as an array).
    public var entries: [String: Entry]

    public init(fallbackStore: String, archiveStore: String, entries: [String: Entry] = [:]) {
        self.fallbackStore = fallbackStore
        self.archiveStore = archiveStore
        self.entries = entries
    }

    public static func read(_ data: Data?, fallbackStore: String, archiveStore: String)
        -> (status: Status, record: Self?)
    {
        guard let data else { return (.missing, nil) }
        guard let record = try? ArchiveFormat.decoder().decode(Self.self, from: data), record.format == 1,
            record.entries.allSatisfy({
                UUID(uuidString: $0.key) != nil && $0.value.fingerprint.count == 64
                    && $0.value.fingerprint.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            })
        else { return (.damaged, nil) }
        guard record.fallbackStore == fallbackStore, record.archiveStore == archiveStore else {
            return (.foreign, nil)
        }
        return (.valid, record)
    }
}
