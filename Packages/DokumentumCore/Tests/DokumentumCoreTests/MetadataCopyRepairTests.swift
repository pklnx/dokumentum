import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The repair and the dedupe on metadata copies (pklnx/dokumentum-legacy#331, tests 9 and 15): the repair meets the pick, a merge moves the
/// documents of every copy of its loser in one pass, and the document dedupe's snapshot fill reads the linked row as
/// before.
struct MetadataCopyRepairTests {
    // MARK: 9. The repair meets the pick

    /// Test 9: copies whose pick is named like the older live record X, while the hidden copy is not; document D_p
    /// links the pick and D_h the hidden copy, and for a tag a child tag has the pick as its parent. Pass 2 merges the
    /// pick into X in both insertion orders. After the first run D_p and D_h link X, the child's parent is X, the store
    /// equals `RepairPlan.apply`'s simulation and the checks pass (`CheckedRepair`, no metadata row deleted). A second
    /// run plans nothing (counter-proofs: without `MetadataCopies.ordered` in `RowRecords.fetchMetadata`, the order in
    /// which the hidden copy is read first plans no merge; N1, collecting only the pick row's `documents` in
    /// `RepairStore.touched` leaves D_h on the hidden copy, so the store differs from the simulation and the second run
    /// plans a repoint; for document types, the same in the `.documentType` branch of `RepairStore.touched`).
    @Test(arguments: [MetadataKind.correspondent, .documentType, .tag], CopyTokens.picked)
    func aMergeOfAPickMovesTheDocumentsOfEveryCopy(kind: MetadataKind, tokens: CopyTokens) async throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        let context = ModelContext(store.container)
        let (x, copied, child, onPick, onHidden) = (1, 10, 20, 30, 31)
        let rows: [(name: String, token: UUID)] =
            tokens == .pickFirst
            ? [("Stadtwerke", CopyTokens.smaller), ("Anders", CopyTokens.larger)]
            : [("Anders", CopyTokens.larger), ("Stadtwerke", CopyTokens.smaller)]
        let pickDocument = Document(id: uuid(onPick + 1000), title: "On the pick", createdAt: at(onPick))
        pickDocument.instanceID = uuid(onPick)
        let hiddenDocument = Document(id: uuid(onHidden + 1000), title: "On the hidden copy", createdAt: at(onHidden))
        hiddenDocument.instanceID = uuid(onHidden)
        (pickDocument.modifiedAt, hiddenDocument.modifiedAt) = (at(0), at(0))
        context.insert(pickDocument)
        context.insert(hiddenDocument)
        switch kind {
        case .tag:
            let keeper = DokumentumCore.Tag(name: "Stadtwerke", createdAt: at(x))
            (keeper.id, keeper.instanceID) = (uuid(x + 1000), uuid(x))
            context.insert(keeper)
            for (offset, row) in rows.enumerated() {
                let tag = DokumentumCore.Tag(name: row.name, createdAt: at(copied))
                (tag.id, tag.instanceID, tag.tiebreaker) = (uuid(copied + 1000 + offset), uuid(copied), row.token)
                context.insert(tag)
                if row.name == "Stadtwerke" {
                    pickDocument.tags = [tag]
                    let childTag = DokumentumCore.Tag(name: "Kind", createdAt: at(child))
                    (childTag.id, childTag.instanceID) = (uuid(child + 1000), uuid(child))
                    context.insert(childTag)
                    childTag.parent = tag
                } else {
                    hiddenDocument.tags = [tag]
                }
            }
        case .correspondent:
            let keeper = Correspondent(name: "Stadtwerke", createdAt: at(x))
            (keeper.id, keeper.instanceID) = (uuid(x + 1000), uuid(x))
            context.insert(keeper)
            for (offset, row) in rows.enumerated() {
                let record = Correspondent(name: row.name, createdAt: at(copied))
                (record.id, record.instanceID, record.tiebreaker) =
                    (uuid(copied + 1000 + offset), uuid(copied), row.token)
                context.insert(record)
                if row.name == "Stadtwerke" {
                    pickDocument.correspondent = record
                } else {
                    hiddenDocument.correspondent = record
                }
            }
        case .documentType:
            let keeper = DocumentType(name: "Stadtwerke", createdAt: at(x))
            (keeper.id, keeper.instanceID) = (uuid(x + 1000), uuid(x))
            context.insert(keeper)
            for (offset, row) in rows.enumerated() {
                let record = DocumentType(name: row.name, createdAt: at(copied))
                (record.id, record.instanceID, record.tiebreaker) =
                    (uuid(copied + 1000 + offset), uuid(copied), row.token)
                context.insert(record)
                if row.name == "Stadtwerke" {
                    pickDocument.documentType = record
                } else {
                    hiddenDocument.documentType = record
                }
            }
        }
        try context.save()

        let first = try await CheckedRepair.run(store)

        let merged = first.plan.operations.contains {
            if case .mergeMetadata(kind, uuid(copied), _) = $0 { true } else { false }
        }
        #expect(merged, "\(first.plan)")
        for document in [onPick, onHidden] {
            let row = try #require(first.after.document(document))
            switch kind {
            case .tag: #expect(row.tags == [uuid(x)], "\(document): \(row.tags)")
            case .correspondent: #expect(row.correspondent == uuid(x), "\(document)")
            case .documentType: #expect(row.documentType == uuid(x), "\(document)")
            }
        }
        if kind == .tag { #expect(first.after.record(child)?.parentInstanceID == uuid(x)) }

        let second = try await CheckedRepair.run(store)

        #expect(second.plan.isEmpty, "\(second.plan)")
        #expect(second.report.saves == 0)
    }

    // MARK: 15. The document dedupe is untouched

    /// Test 15: a group of two document copies, one linking the live pick of a tag and one linking its hidden copy, a
    /// tombstone; then the other way round. `hasDanglingReference` is read from the **linked** row, as before pklnx/dokumentum-legacy#331, so
    /// the snapshots and the group's fingerprint text are pinned (counter-proof: filling `hasDanglingReference` from
    /// the pick changes the flag of the row on the hidden copy and the pinned text).
    @Test(arguments: [false, true])
    func theDedupeSnapshotReadsTheLinkedRow(pickIsTheTombstone: Bool) throws {
        let fixture = try DedupeStoreFixture()
        defer { fixture.remove() }
        let group = UUID(uuidString: "00000000-0000-4000-b000-000000000331")!
        let keys = try fixture.insert(
            [DedupeSpec("K", instance: 1, token: 1), DedupeSpec("L", instance: 1, token: 2)], id: group)
        let context = ModelContext(fixture.container)
        let target = DokumentumCore.Tag(name: "Ziel", createdAt: dedupeStart)
        target.instanceID = MetadataNames.instanceID("Ziel")
        context.insert(target)
        var copies: [DokumentumCore.Tag] = []
        for (token, merged) in [(CopyTokens.smaller, pickIsTheTombstone), (CopyTokens.larger, !pickIsTheTombstone)] {
            let tag = DokumentumCore.Tag(name: "Privat", createdAt: dedupeStart)
            (tag.instanceID, tag.tiebreaker) = (MetadataNames.instanceID("Privat"), token)
            if merged { (tag.mergedIntoID, tag.mergedAt) = (target.id, dedupeStart) }
            context.insert(tag)
            copies.append(tag)
        }
        let rows = try context.fetch(FetchDescriptor<Document>())
        let k = try #require(rows.first { $0.persistentModelID == keys["K"] })
        let l = try #require(rows.first { $0.persistentModelID == keys["L"] })
        k.tags = [copies[0]]
        l.tags = [copies[1]]
        try context.save()

        let snapshots = try DedupeStore.rows(in: fixture.container).map(\.snapshot)

        let byKey = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.key.id, $0) })
        // K links the pick, L the hidden copy: each reads its own linked row's liveness.
        #expect(byKey[try #require(keys["K"])]?.hasDanglingReference == pickIsTheTombstone)
        #expect(byKey[try #require(keys["L"])]?.hasDanglingReference == !pickIsTheTombstone)
        let text = DedupeFingerprint.canonicalText(rows: snapshots, operations: [])
        let pinned = pickIsTheTombstone ? Self.pinnedTombstonePick : Self.pinnedLivePick
        #expect(Self.digest(text) == pinned, "pin: \(Self.digest(text))")
    }

    /// The SHA-256 of the group's fingerprint text, as measured on `main` after pklnx/dokumentum-legacy#450 plus this change (the fill is unchanged).
    static let pinnedLivePick = "e59604c430af5f85336c28424f9e886f462eb039514651a9734e626754a9300d"
    static let pinnedTombstonePick = "b5b9f0247de84a7b48b84359ffa74f39dfd23bbf12c6122608c2762609cc666a"

    static func digest(_ text: String) -> String {
        ArchiveExportFixtures.sha256(Data(text.utf8))
    }
}
