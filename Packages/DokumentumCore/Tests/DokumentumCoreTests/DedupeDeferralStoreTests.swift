import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Each deferral reason, with a store (#32, part 3b, pklnx/dokumentum-legacy#362; plan rev 4 on #38, 4.2): a pair that differs in one way,
/// read through the store read, planned and gated with `.noGate`. Both rows stay, the reason's count is 1, and nothing is
/// written. *Counter-proof per case:* the store read filling that snapshot field with a constant lets the planner delete
/// (the field and the constant are named on each case).
struct DedupeDeferralStoreTests {
    enum Case: String, CaseIterable, CustomTestStringConvertible {
        /// Two rows without a token. Counter-proof: `tiebreaker` filled with a new `UUID()` per row.
        case tied
        /// Another title on L. Counter-proof: `title` filled with `""`.
        case conflict
        /// L in the trash, K not. Counter-proof: `deletedAt` filled with `nil`.
        case trash
        /// L being processed. Counter-proof: `processingStateRaw` filled with `"done"`.
        case processing
        /// Another `contentHash` on L. Counter-proof: `contentHash` filled with `"hash"`.
        case otherHash
        /// Another `originalFileName` on L (pklnx/dokumentum-legacy#362). Counter-proof: `originalFileName` filled with `""`.
        case otherFileName
        /// Another `sourceRaw` on L (pklnx/dokumentum-legacy#362). Counter-proof: `sourceRaw` filled with `"file"`.
        case otherSource
        /// L has a text source and no text yet (still downloading). Counter-proof: `linkedBlobs` filled with all three.
        case incomplete
        /// L holds a tag K lacks. Counter-proof: `tags` filled with `[]`.
        case lossyTag
        /// Both reference a tombstone whose chain end is missing; pass 1 cannot re-point it, and pass 5 waits for an
        /// import. Counter-proof: `hasDanglingReference` filled with `false`.
        case dangling

        var testDescription: String { rawValue }

        var reason: DedupeDeferral {
            switch self {
            case .tied: .tied
            case .conflict: .conflict
            case .trash: .trash
            case .processing: .processing
            case .otherHash, .otherFileName, .otherSource: .inconsistent
            case .incomplete: .incomplete
            case .lossyTag, .dangling: .lossy
            }
        }

        var specs: [DedupeSpec] {
            let keeper = DedupeSpec("K", token: 1)
            let loser = DedupeSpec("L", token: 2)
            switch self {
            case .tied:
                return [keeper.with { $0.token = nil }, loser.with { $0.token = nil }]
            case .conflict:
                return [keeper, loser.with { $0.title = "Brief vom Amt" }]
            case .trash:
                return [keeper, loser.with { $0.deletedAt = dedupeStart }]
            case .processing:
                return [keeper, loser.with { $0.stateRaw = "processing" }]
            case .otherHash:
                return [keeper, loser.with { $0.contentHash = "hash-2" }]
            case .otherFileName:
                return [keeper, loser.with { $0.originalFileName = "Brief (1).pdf" }]
            case .otherSource:
                return [keeper, loser.with { $0.sourceRaw = "scan" }]
            case .incomplete:
                let processed = { (spec: DedupeSpec) in
                    spec.with {
                        $0.textSourceRaw = "vision"
                        $0.pageCount = 2
                    }
                }
                return [processed(keeper), processed(loser).with { $0.text = false }]
            case .lossyTag:
                return [keeper, loser.with { $0.tags = ["Steuer"] }]
            case .dangling:
                return [keeper.with { $0.correspondent = "Alt" }, loser.with { $0.correspondent = "Alt" }]
            }
        }
    }

    @Test(arguments: Case.allCases)
    func aDeferredPairStaysAndIsCounted(_ deferral: Case) throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert(deferral.specs)
        if deferral == .dangling {
            // The correspondent is a tombstone of a record this store never received.
            try store.editCorrespondent("Alt") { $0.mergedIntoID = UUID() }
        }
        let before = try store.states()
        let blobs = try store.blobCounts()

        let report = try store.run(hasCompletedImport: false)
        #expect(report.plan.isEmpty, "passes 1 to 5 write nothing: \(report.plan)")
        #expect(report.dedupe.ran)
        #expect(report.dedupe.applied.isEmpty)
        var expected = DedupeCounts()
        switch deferral.reason {
        case .tied: expected.tiedGroups = 1
        case .conflict: expected.deferredConflict = 1
        case .trash: expected.deferredTrash = 1
        case .processing: expected.deferredProcessing = 1
        case .inconsistent: expected.inconsistentGroups = 1
        case .incomplete: expected.incomplete = 1
        case .lossy: expected.lossyCandidate = 1
        }
        #expect(report.dedupe.counts == expected)
        #expect(report.saves == 0, "nothing is written")
        #expect(try store.states() == before)
        #expect(try store.blobCounts() == blobs)
    }
}

extension DedupeStoreFixture {
    /// Changes the correspondent named `name` in a fresh context and saves.
    func editCorrespondent(_ name: String, _ change: (Correspondent) -> Void) throws {
        let context = ModelContext(container)
        let instanceID = MetadataNames.instanceID(name)
        let record = try #require(
            try context.fetch(FetchDescriptor<Correspondent>()).first { $0.instanceID == instanceID })
        change(record)
        try context.save()
    }
}
