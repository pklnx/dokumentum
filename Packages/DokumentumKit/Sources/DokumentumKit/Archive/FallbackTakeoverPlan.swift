import Foundation

/// Content-only decisions. Dates never establish that the fallback's current content was taken over.
public enum FallbackTakeoverPlan {
    public struct Pick: Sendable, Equatable {
        public var id: UUID
        public var instanceID: UUID
        public var fingerprint: String
        public var isInTrash: Bool

        public init(id: UUID, instanceID: UUID, fingerprint: String, isInTrash: Bool = false) {
            self.id = id
            self.instanceID = instanceID
            self.fingerprint = fingerprint
            self.isInTrash = isInTrash
        }
    }

    public enum State: Sendable, Equatable {
        case pending
        case changed
        case takenOver(recorded: Bool, kind: FallbackTakeoverRecord.Kind, target: UUID)

        public var isOffered: Bool {
            switch self {
            case .pending, .changed: true
            case .takenOver: false
            }
        }
    }

    public struct Counts: Sendable, Equatable {
        public var pending = 0
        public var inTrash = 0
        public var changed = 0
        public var takenOver = 0
        public var recorded = 0
        public var offered: Int { pending + changed }

        public init(_ picks: [(Pick, State)]) {
            for (pick, state) in picks {
                if state.isOffered && pick.isInTrash { inTrash += 1 }
                switch state {
                case .pending: pending += 1
                case .changed: changed += 1
                case .takenOver(let hasRecord, _, _):
                    takenOver += 1
                    if hasRecord { recorded += 1 }
                }
            }
        }
    }

    /// `primary` contains picks, with a fingerprint only when an equal-content comparison needs one.
    public static func classify(
        _ fallback: Pick, entry: FallbackTakeoverRecord.Entry?, primary: [Pick]
    ) -> State {
        if let entry, fallback.fingerprint == entry.fingerprint,
            primary.contains(where: { $0.instanceID == entry.target })
        {
            return .takenOver(recorded: true, kind: entry.kind, target: entry.target)
        }
        let fork = forkIdentity(fallback).documentInstanceID
        if primary.contains(where: { $0.instanceID == fork }) {
            return .takenOver(recorded: false, kind: .forked, target: fork)
        }
        let instances = primary.filter { $0.instanceID == fallback.instanceID }
        let matches = instances.isEmpty ? primary.filter { $0.id == fallback.id } : instances
        if matches.contains(where: { $0.fingerprint == fallback.fingerprint }) {
            return .takenOver(recorded: false, kind: .present, target: fallback.instanceID)
        }
        return matches.isEmpty ? .pending : .changed
    }

    public struct ForkIdentity: Sendable, Equatable {
        public let documentID: UUID
        public let documentInstanceID: UUID
        public let fileID: UUID
        public let fileInstanceID: UUID
        public let textID: UUID
        public let textInstanceID: UUID

        public func applying(to source: ArchiveDocumentRecord) -> ArchiveDocumentRecord {
            var result = source
            result.id = documentID
            result.instanceID = documentInstanceID
            if result.file != nil {
                result.file?.id = fileID
                result.file?.instanceID = fileInstanceID
            }
            if result.text != nil {
                result.text?.id = textID
                result.text?.instanceID = textInstanceID
            }
            return result
        }
    }

    /// UUIDv8 (SHA-256 name-based), domain-separated and distinct for each identity role.
    public static func forkIdentity(_ pick: Pick) -> ForkIdentity {
        func uuid(_ role: String) -> UUID {
            let name = "dokumentum-fallback-fork 1\n\(pick.instanceID.uuidString)\n\(pick.fingerprint)\n\(role)\n"
            let hex = Array(FallbackFingerprint.sha256(Data(name.utf8)))
            var bytes = stride(from: 0, to: 32, by: 2).map { UInt8(String(hex[$0...($0 + 1)]), radix: 16)! }
            bytes[6] = (bytes[6] & 0x0f) | 0x80
            bytes[8] = (bytes[8] & 0x3f) | 0x80
            return UUID(
                uuid: (
                    bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                    bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
                ))
        }
        return ForkIdentity(
            documentID: uuid("document id"), documentInstanceID: uuid("document instanceID"),
            fileID: uuid("file id"), fileInstanceID: uuid("file instanceID"),
            textID: uuid("text id"), textInstanceID: uuid("text instanceID"))
    }
}
