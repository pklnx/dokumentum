import Foundation

/// The version-1 content identity of a fallback pick. The caller supplies only its own linked blobs,
/// never the exporter's assignment of unlinked blobs or another copy's blobs.
/// Changes to this encoding require a new version; later release code relies on this exact evidence.
public enum FallbackFingerprint {
    public static let version = 1

    public struct Content: Codable, Sendable, Equatable {
        public var document: ArchiveDocumentRecord
        public var correspondent: String?
        public var documentType: String?
        public var tags: [String]
        public var textSHA256: String?

        public init(document: ArchiveDocumentRecord, metadata: [MetadataSnapshot], extractedText: String?) {
            self.document = document
            self.document.correspondent = nil
            self.document.documentType = nil
            self.document.tags = []
            let snapshot = RepairSnapshot(metadata: metadata)
            func end(_ id: UUID?) -> MetadataSnapshot? {
                guard let id, let record = metadata.first(where: { $0.instanceID == id }) else { return nil }
                switch RepairPlanner.chainEnd(of: id, in: snapshot) {
                case .live(let target), .loop(let target):
                    return metadata.first { $0.instanceID == target }
                case .missing: return nil
                case nil: return record
                }
            }
            correspondent = end(document.correspondent).map { MetadataName.normalized($0.name) }
            documentType = end(document.documentType).map { MetadataName.normalized($0.name) }
            tags = document.tags.compactMap { id -> String? in
                guard var tag = end(id) else { return nil }
                var names = [MetadataName.normalized(tag.name)]
                var seen: Set<UUID> = [tag.instanceID]
                while let parent = end(tag.parentInstanceID), seen.insert(parent.instanceID).inserted {
                    names.append(MetadataName.normalized(parent.name))
                    tag = parent
                }
                return names.reversed().joined(separator: "\u{1F}")
            }.sorted()
            textSHA256 = extractedText.map { sha256(Data($0.utf8)) }
        }

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(document, forKey: .document)
            try values.encode(correspondent, forKey: .correspondent)
            try values.encode(documentType, forKey: .documentType)
            try values.encode(tags, forKey: .tags)
            try values.encode(textSHA256, forKey: .textSHA256)
        }
    }

    public static func hash(_ content: Content) throws -> String {
        var bytes = Data("dokumentum-fallback-fingerprint 1\n".utf8)
        bytes.append(try ArchiveFormat.encoder().encode(content))
        return sha256(bytes)
    }

    /// SHA-256, kept Foundation-only so the fingerprint and fork identities have the same implementation on Linux.
    /// This is a content checksum, not a password hash.
    public static func sha256(_ data: Data) -> String {
        var bytes = Array(data)
        let bits = UInt64(bytes.count) &* 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 { bytes.append(0) }
        bytes += (0..<8).reversed().map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) }
        var state: [UInt32] = [
            0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
            0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
        ]
        func rotate(_ value: UInt32, _ count: UInt32) -> UInt32 {
            (value >> count) | (value << (32 - count))
        }
        for start in stride(from: 0, to: bytes.count, by: 64) {
            var words = [UInt32](repeating: 0, count: 64)
            for index in 0..<16 {
                let offset = start + index * 4
                words[index] = (0..<4).reduce(0) { ($0 << 8) | UInt32(bytes[offset + $1]) }
            }
            for index in 16..<64 {
                let x = words[index - 15]
                let y = words[index - 2]
                let s0 = rotate(x, 7) ^ rotate(x, 18) ^ (x >> 3)
                let s1 = rotate(y, 17) ^ rotate(y, 19) ^ (y >> 10)
                words[index] = words[index - 16] &+ s0 &+ words[index - 7] &+ s1
            }
            var work = state
            for index in 0..<64 {
                let a = work[0]
                let b = work[1]
                let c = work[2]
                let e = work[4]
                let f = work[5]
                let g = work[6]
                let sum1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
                let choice = (e & f) ^ (~e & g)
                let t1 = work[7] &+ sum1 &+ choice &+ constants[index] &+ words[index]
                let sum0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                work = [t1 &+ sum0 &+ majority, a, b, c, work[3] &+ t1, e, f, g]
            }
            for index in state.indices { state[index] = state[index] &+ work[index] }
        }
        return state.map { String(format: "%08x", $0) }.joined()
    }

    private static let constants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]
}
