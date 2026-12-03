import DokumentumKit
import Foundation
import Testing

/// The backup import's decisions (pklnx/dokumentum-legacy#268, part 1; plan, Revision 3, "Approach"): pure, so they are pinned on Linux too.
/// Records are the repair tests' snapshots (`tag(3, "Haus", parent: 1)`); an archive's chains are resolved by the
/// repair's own rule over the archive's records, as `ArchiveFolder.chainEnd(of:)` does.
struct ArchiveImportPlanTests {
    typealias Plan = ArchiveImportPlan
    typealias F = ArchiveFolderTests

    static func documentType(_ instance: Int, _ name: String, created: Int? = nil, mergedInto: Int? = nil)
        -> MetadataSnapshot
    {
        metadata(.documentType, instance, name, created: created, mergedInto: mergedInto)
    }

    /// The plan for `archive` in `store`, for the kind of the archive's first record.
    static func plan(_ archive: [MetadataSnapshot], store: [MetadataSnapshot]) -> Plan.Metadata {
        let snapshot = RepairSnapshot(metadata: archive)
        return Plan.metadata(
            kind: archive[0].kind, archive: archive, chainEnd: { RepairPlanner.chainEnd(of: $0, in: snapshot) },
            store: store)
    }

    /// `store` after the plan's inserts, each tag under the parent the plan gave it.
    static func applying(_ plan: Plan.Metadata, _ archive: [MetadataSnapshot], to store: [MetadataSnapshot])
        -> [MetadataSnapshot]
    {
        store
            + archive.compactMap { record in
                guard case .insert(let parent)? = plan.decisions[record.instanceID] else { return nil }
                var inserted = record
                inserted.parentInstanceID = parent
                return inserted
            }
    }

    // MARK: Present and same name

    @Test func aRecordWithItsInstanceIDInTheStoreIsPresent() {
        let plan = Self.plan(
            [correspondent(1, "Telekom"), correspondent(2, "Alt", mergedInto: 1)],
            store: [correspondent(1, "Renamed here"), correspondent(2, "Alt", mergedInto: 1)])
        #expect(plan.decisions == [uuid(1): .present, uuid(2): .present])
        #expect(plan.inserts.isEmpty)
        #expect(plan.used.isEmpty)
        #expect(plan.target(of: uuid(1)) == uuid(1))
        #expect(plan.mapped(uuid(1)) == nil)
        #expect(plan.target(of: uuid(9)) == nil, "not in the archive")
    }

    /// P2: the existing record of the same name is used, for each kind; nothing is inserted.
    @Test func theExistingRecordOfTheSameNameIsUsed() {
        let correspondents = Self.plan([correspondent(1, "Telekom")], store: [correspondent(50, "Telekom")])
        #expect(correspondents.decisions == [uuid(1): .used(uuid(50))])
        #expect(correspondents.inserts.isEmpty)
        #expect(
            correspondents.used == [.init(kind: .correspondent, archive: uuid(1), store: uuid(50), name: "Telekom")])
        #expect(correspondents.target(of: uuid(1)) == uuid(50))
        #expect(correspondents.mapped(uuid(1)) == uuid(50))

        let types = Self.plan([Self.documentType(1, "Rechnung")], store: [Self.documentType(50, "Rechnung")])
        #expect(types.decisions == [uuid(1): .used(uuid(50))])
        let tags = Self.plan([tag(1, "Haus")], store: [tag(50, "Haus")])
        #expect(tags.decisions == [uuid(1): .used(uuid(50))])
    }

    /// The name is `MetadataName.normalized`: case, diacritics, width and outer spaces are folded; the store's name
    /// is the one reported.
    @Test(arguments: ["müller", "MULLER", "  Müller\n", "Ｍüller"])
    func namesMatchNormalized(archiveName: String) {
        let plan = Self.plan([correspondent(1, archiveName)], store: [correspondent(50, "Müller")])
        #expect(plan.decisions == [uuid(1): .used(uuid(50))], "\(archiveName)")
        #expect(plan.used.map(\.name) == ["Müller"])
    }

    @Test func anotherNameIsInserted() {
        let plan = Self.plan([correspondent(1, "Müller AG")], store: [correspondent(50, "Müller")])
        #expect(plan.decisions == [uuid(1): .insert(parent: nil)])
        #expect(plan.inserts == [uuid(1)])
    }

    /// An empty normalized name never matches, as in the merge.
    @Test func anEmptyNameNeverMatches() {
        for kind in MetadataKind.allCases {
            let plan = Self.plan([metadata(kind, 1, "  ")], store: [metadata(kind, 50, "")])
            #expect(plan.decisions == [uuid(1): .insert(parent: nil)], "\(kind)")
        }
    }

    /// A store tombstone is never a match.
    @Test func aStoreTombstoneIsNotUsed() {
        let plan = Self.plan(
            [correspondent(1, "Telekom")],
            store: [correspondent(50, "Telekom", mergedInto: 51), correspondent(51, "Telekom Deutschland")])
        #expect(plan.decisions == [uuid(1): .insert(parent: nil)])
    }

    /// Several live store records of the name (the repair has not merged them yet): the keeper-order first, the one
    /// the merge keeps.
    @Test func ofSeveralStoreRecordsTheKeeperOrderFirstIsUsed() {
        let store = [
            correspondent(52, "Telekom", created: 20), correspondent(51, "telekom", created: 10),
            correspondent(50, "TELEKOM", created: 10),
        ]
        let plan = Self.plan([correspondent(1, "Telekom")], store: store)
        #expect(plan.decisions == [uuid(1): .used(uuid(50))])
        let merge = RepairPlanner.mergeSameNames(in: RepairSnapshot(metadata: store))
        #expect(
            merge.operations.allSatisfy { operation in
                if case .mergeMetadata(_, _, let keeper) = operation { keeper == uuid(50) } else { false }
            })
    }

    /// Two archive records of one name with no store match are both inserted, as the exporting store held them.
    @Test func twoArchiveRecordsOfOneNameAreBothInserted() {
        let correspondents = Self.plan([correspondent(1, "Telekom"), correspondent(2, "telekom")], store: [])
        #expect(correspondents.inserts == [uuid(1), uuid(2)])
        let roots = Self.plan([tag(1, "Haus"), tag(2, "Haus")], store: [])
        #expect(roots.inserts == [uuid(1), uuid(2)])
        let siblings = Self.plan([tag(1, "Haus"), tag(2, "Strom", parent: 1), tag(3, "Strom", parent: 1)], store: [])
        #expect(siblings.inserts == [uuid(1), uuid(2), uuid(3)])
        // With a store match both use it.
        let both = Self.plan(
            [correspondent(1, "Telekom"), correspondent(2, "telekom")], store: [correspondent(50, "Telekom")])
        #expect(both.decisions == [uuid(1): .used(uuid(50)), uuid(2): .used(uuid(50))])
    }

    // MARK: The tag tree

    /// Tags match only under the same parent: the same name under another parent is inserted.
    @Test func theSameNameUnderAnotherParentIsInserted() {
        let plan = Self.plan(
            [tag(1, "Haus"), tag(2, "Strom", parent: 1)],
            store: [tag(50, "Haus"), tag(51, "Auto"), tag(52, "Strom", parent: 51), tag(53, "Strom")])
        #expect(plan.decisions == [uuid(1): .used(uuid(50)), uuid(2): .insert(parent: uuid(50))])
    }

    /// Top down: a child under a matched parent is matched among that store record's children.
    @Test func aChildUnderAMatchedParentIsMatched() {
        let plan = Self.plan(
            [tag(1, "Haus"), tag(2, "Strom", parent: 1), tag(3, "2026", parent: 2)],
            store: [tag(50, "Haus"), tag(51, "strom", parent: 50), tag(52, "2026", parent: 51)])
        #expect(
            plan.decisions == [uuid(1): .used(uuid(50)), uuid(2): .used(uuid(51)), uuid(3): .used(uuid(52))])
        #expect(plan.inserts.isEmpty)
    }

    /// Under a parent this run inserts there is nothing to match: the whole subtree is inserted, also when the store
    /// has a root of the child's name.
    @Test func aChildUnderAnInsertedParentIsInserted() {
        let plan = Self.plan(
            [tag(1, "Neu"), tag(2, "Strom", parent: 1), tag(3, "2026", parent: 2)],
            store: [tag(50, "Strom"), tag(51, "2026", parent: 50)])
        #expect(
            plan.decisions == [
                uuid(1): .insert(parent: nil), uuid(2): .insert(parent: uuid(1)), uuid(3): .insert(parent: uuid(2)),
            ])
    }

    /// A child of a present parent is matched among the children of that record in the store.
    @Test func aChildUnderAPresentParentIsMatched() {
        let plan = Self.plan(
            [tag(1, "Haus"), tag(2, "Strom", parent: 1)], store: [tag(1, "Heim"), tag(51, "Strom", parent: 1)])
        #expect(plan.decisions == [uuid(1): .present, uuid(2): .used(uuid(51))])
    }

    /// Tags in an archive cycle are never reached from a root: inserted as archived, also when the store has roots of
    /// their names. A tag whose parent the archive lacks is inserted without one.
    @Test func cyclesAndMissingParentsAreInserted() {
        let plan = Self.plan(
            [tag(1, "A", parent: 2), tag(2, "B", parent: 1), tag(3, "C", parent: 1), tag(4, "Waise", parent: 99)],
            store: [tag(50, "A"), tag(51, "B"), tag(52, "C"), tag(53, "Waise")])
        #expect(
            plan.decisions == [
                uuid(1): .insert(parent: uuid(2)), uuid(2): .insert(parent: uuid(1)),
                uuid(3): .insert(parent: uuid(1)), uuid(4): .insert(parent: nil),
            ])
    }

    /// Two archive parents that end at one store parent each bring a child of one name: only the first is inserted,
    /// the second is joined to it, and so is what hangs below; the repair then has nothing to merge.
    @Test func twoParentsEndingAtOneRecordInsertASameNameChildOnce() {
        let archive = [
            tag(1, "Haus"), tag(2, "haus"), tag(3, "Strom", parent: 1), tag(4, "Strom", parent: 2),
            tag(5, "2026", parent: 3), tag(6, "2026", parent: 4),
        ]
        let store = [tag(50, "Haus")]
        let plan = Self.plan(archive, store: store)
        #expect(
            plan.decisions == [
                uuid(1): .used(uuid(50)), uuid(2): .used(uuid(50)), uuid(3): .insert(parent: uuid(50)),
                uuid(4): .joined(uuid(3)), uuid(5): .insert(parent: uuid(3)), uuid(6): .joined(uuid(5)),
            ])
        #expect(plan.target(of: uuid(4)) == uuid(3))
        #expect(plan.mapped(uuid(6)) == uuid(5))
        #expect(plan.used.map(\.archive) == [uuid(1), uuid(2)], "a joined tag uses no existing record")
        let after = Self.applying(plan, archive, to: store)
        #expect(RepairPlanner.mergeSameNames(in: RepairSnapshot(metadata: after)).isEmpty)
        // Imported again, the joined tags find the inserted ones in the store.
        let again = Self.plan(archive, store: after)
        #expect(again.inserts.isEmpty)
        for record in archive { #expect(again.target(of: record.instanceID) == plan.target(of: record.instanceID)) }
    }

    // MARK: Tombstones

    /// An archive tombstone whose chain ends at a record that was mapped is not inserted and maps to the same store
    /// record: inserted, its chain would end missing in the store and the repair would revive it.
    @Test func aTombstoneOfAMappedChainIsNotInserted() {
        let archive = [
            correspondent(1, "Telekom"), correspondent(2, "T-Com", mergedInto: 1),
            correspondent(3, "Bundespost", mergedInto: 2),
        ]
        let store = [correspondent(50, "Telekom")]
        let plan = Self.plan(archive, store: store)
        #expect(
            plan.decisions == [uuid(1): .used(uuid(50)), uuid(2): .used(uuid(50)), uuid(3): .used(uuid(50))])
        #expect(plan.used.map(\.archive) == [uuid(1)], "only the live record is reported as using the store's")
        let after = Self.applying(plan, archive, to: store)
        let context = RepairContext(now: at(100_000 * days), hasCompletedImport: true)
        #expect(RepairPlanner.reviveTombstones(in: RepairSnapshot(metadata: after), context: context).isEmpty)
    }

    /// A tombstone is never name-matched itself: one whose chain ends at an inserted or a present record, ends
    /// missing, or runs in a loop is inserted as archived.
    @Test func otherTombstonesAreInserted() {
        let inserted = Self.plan(
            [correspondent(1, "Telekom"), correspondent(2, "Post", mergedInto: 1)], store: [correspondent(50, "Post")])
        #expect(inserted.decisions == [uuid(1): .insert(parent: nil), uuid(2): .insert(parent: nil)])
        let present = Self.plan(
            [correspondent(1, "Telekom"), correspondent(2, "Post", mergedInto: 1)],
            store: [correspondent(1, "Telekom")])
        #expect(present.decisions == [uuid(1): .present, uuid(2): .insert(parent: nil)])
        let missing = Self.plan([correspondent(2, "Post", mergedInto: 9)], store: [correspondent(50, "Post")])
        #expect(missing.decisions == [uuid(2): .insert(parent: nil)])
        let loop = Self.plan(
            [correspondent(2, "Post", mergedInto: 3), correspondent(3, "Post", mergedInto: 2)],
            store: [correspondent(50, "Post")])
        #expect(loop.decisions == [uuid(2): .insert(parent: nil), uuid(3): .insert(parent: nil)])
    }

    /// A tag tombstone of a mapped chain is not inserted either, and a child that names it as its parent is matched
    /// under the store's record.
    @Test func aTagTombstoneOfAMappedChainLeadsItsChildrenToTheStoresRecord() {
        let plan = Self.plan(
            [tag(1, "Haus"), tag(2, "Heim", mergedInto: 1), tag(3, "Strom", parent: 2)],
            store: [tag(50, "Haus"), tag(51, "Strom", parent: 50)])
        #expect(
            plan.decisions == [uuid(1): .used(uuid(50)), uuid(2): .used(uuid(50)), uuid(3): .used(uuid(51))])
    }

    /// A tag in a parent cycle with a tombstone that is mapped (pklnx/dokumentum-legacy#289): the tag keeps the parent the tombstone's chain
    /// ends at, and never names a record that is neither inserted nor stored. The decision is the same whichever of the
    /// two is decided first (`created` sets keeper order), and so is the same-name matching (the tests below).
    @Test(arguments: [true, false])
    func aTagInAParentCycleWithAMappedTombstoneKeepsTheParentTheChainEndsAt(tombstoneFirst: Bool) {
        let archive = [
            tag(1, "Haus"), tag(2, "Heim", created: tombstoneFirst ? 2 : 3, parent: 3, mergedInto: 1),
            tag(3, "Strom", created: tombstoneFirst ? 3 : 2, parent: 2),
        ]
        let store = [tag(50, "Haus")]
        let plan = Self.plan(archive, store: store)
        #expect(plan.decisions[uuid(2)] == .used(uuid(50)))
        #expect(plan.decisions[uuid(3)] == .insert(parent: uuid(50)), "the parent the chain ends at, not the tombstone")
        let after = Self.applying(plan, archive, to: store)
        let known = Set(after.map(\.instanceID))
        for record in after { #expect(record.parentInstanceID.map(known.contains) ?? true, "\(record.instanceID)") }
    }

    /// As the case above, but the store already has the tag's name under the record the chain ends at, and a
    /// grandchild. The same-name rule (P2) must hold whichever record is decided first.
    @Test(arguments: [true, false])
    func aTagBesideAMappedTombstoneInACycleUsesTheStoresSameNameChild(tombstoneFirst: Bool) {
        let archive = [
            tag(1, "Haus"), tag(2, "Heim", created: tombstoneFirst ? 2 : 3, parent: 3, mergedInto: 1),
            tag(3, "Strom", created: tombstoneFirst ? 3 : 2, parent: 2), tag(4, "2026", created: 9, parent: 3),
        ]
        let store = [tag(50, "Haus"), tag(51, "Strom", parent: 50), tag(52, "2026", parent: 51)]
        let plan = Self.plan(archive, store: store)
        #expect(plan.decisions[uuid(3)] == .used(uuid(51)), "\(String(describing: plan.decisions[uuid(3)]))")
        #expect(plan.decisions[uuid(4)] == .used(uuid(52)), "\(String(describing: plan.decisions[uuid(4)]))")
        let after = Self.applying(plan, archive, to: store)
        #expect(RepairPlanner.mergeSameNames(in: RepairSnapshot(metadata: after)).isEmpty)
    }

    /// Two mapped tombstones, each in a parent cycle with a tag of one name. Both tags end under the same store
    /// record; by the rule for two archive parents ending at one parent only the first is inserted.
    @Test(arguments: [true, false])
    func twoTagsOfOneNameInCyclesWithMappedTombstonesAreInsertedOnce(tombstonesFirst: Bool) {
        let archive = [
            tag(1, "Haus"),
            tag(2, "Heim", created: tombstonesFirst ? 2 : 12, parent: 3, mergedInto: 1),
            tag(3, "Strom", created: 5, parent: 2),
            tag(4, "Zuhause", created: tombstonesFirst ? 3 : 13, parent: 5, mergedInto: 1),
            tag(5, "strom", created: 6, parent: 4),
        ]
        let store = [tag(50, "Haus")]
        let plan = Self.plan(archive, store: store)
        #expect(plan.decisions[uuid(3)] == .insert(parent: uuid(50)))
        #expect(plan.decisions[uuid(5)] == .joined(uuid(3)), "\(String(describing: plan.decisions[uuid(5)]))")
        let after = Self.applying(plan, archive, to: store)
        #expect(RepairPlanner.mergeSameNames(in: RepairSnapshot(metadata: after)).isEmpty)
    }

    /// A longer cycle through the mapped tombstone (2 -> 4 -> 3 -> 2), and the tombstone mapped to a tag this
    /// run inserts (`joined`). No dangling parent, no cycle, nothing under itself; a second plan inserts nothing.
    @Test func longerCyclesAndJoinedTargetsEndInATree() {
        let longer = [
            tag(1, "Haus"), tag(2, "Heim", created: 2, parent: 4, mergedInto: 1),
            tag(3, "Strom", created: 5, parent: 2),
            tag(4, "Zwischen", created: 6, parent: 3),
        ]
        let joined = [
            tag(1, "Haus"), tag(2, "haus"), tag(3, "Strom", parent: 1), tag(4, "Strom", parent: 2),
            tag(5, "Alt", parent: 6, mergedInto: 4), tag(6, "Kind", parent: 5),
        ]
        let store = [tag(50, "Haus")]
        let first = Self.plan(longer, store: store)
        #expect(first.decisions[uuid(3)] == .insert(parent: uuid(50)))
        #expect(first.decisions[uuid(4)] == .insert(parent: uuid(3)))
        let second = Self.plan(joined, store: store)
        #expect(second.decisions[uuid(5)] == .joined(uuid(3)))
        #expect(second.decisions[uuid(6)] == .insert(parent: uuid(3)))
        for (plan, archive) in [(first, longer), (second, joined)] {
            let after = Self.applying(plan, archive, to: store)
            let parents = Dictionary(uniqueKeysWithValues: after.map { ($0.instanceID, $0.parentInstanceID) })
            for record in after {
                var (seen, next): (Set<UUID>, UUID?) = ([record.instanceID], record.parentInstanceID)
                while let parent = next {
                    #expect(parents[parent] != nil, "dangling parent of \(record.instanceID)")
                    guard seen.insert(parent).inserted else {
                        Issue.record("cycle at \(record.instanceID)")
                        break
                    }
                    next = parents[parent] ?? nil
                }
            }
            #expect(Self.plan(archive, store: after).inserts.isEmpty)
        }
    }

    /// Every archive of up to three tags (each with any parent, any `mergedInto`, one of two names), against three
    /// stores: no inserted tag names a parent that the plan maps (it would have none in the store). Bounded, not a
    /// proof; with four tags (a sample of the 31 million) and with the redirect of pklnx/dokumentum-legacy#289 removed, no case was found
    /// either.
    @Test func noTagIsInsertedUnderAMappedParent() {
        let names = ["Haus", "haus"]
        let stores: [[MetadataSnapshot]] = [[], [tag(50, "Haus")], [tag(50, "Haus"), tag(51, "haus", parent: 50)]]
        let count = 3
        var failures: [String] = []
        func check(_ shape: [(parent: Int, merged: Int, name: Int)]) {
            let archive = shape.enumerated().map { index, entry in
                tag(
                    index + 1, names[entry.name], created: index,
                    parent: entry.parent == 0 || entry.parent == index + 1 ? nil : entry.parent,
                    mergedInto: entry.merged == 0 || entry.merged == index + 1 ? nil : entry.merged)
            }
            for store in stores {
                let plan = Self.plan(archive, store: store)
                for case .insert(let parent?) in plan.decisions.values where plan.mapped(parent) != nil {
                    failures.append("mapped parent \(shape) \(store.count)")
                }
            }
        }
        func enumerate(_ shape: [(parent: Int, merged: Int, name: Int)]) {
            if shape.count == count { return check(shape) }
            for parent in 0...count {
                for merged in 0...count {
                    for name in 0..<names.count { enumerate(shape + [(parent, merged, name)]) }
                }
            }
        }
        enumerate([])
        #expect(failures.isEmpty, "\(failures.prefix(3))")
    }

    // MARK: Idempotence

    /// The mapping is computed from the store each time: after the inserts, a second plan inserts nothing and every
    /// archive record ends at the same record.
    @Test func aSecondPlanInsertsNothing() {
        let archive = [
            tag(1, "Haus"), tag(2, "Strom", parent: 1), tag(3, "Auto"), tag(4, "Versicherung", parent: 3),
            tag(5, "KFZ", mergedInto: 3), tag(6, "Heim", mergedInto: 1), tag(7, "", parent: 3),
        ]
        let store = [tag(50, "Haus"), tag(51, "Wasser", parent: 50)]
        let first = Self.plan(archive, store: store)
        #expect(first.inserts == [uuid(2), uuid(3), uuid(4), uuid(5), uuid(7)])
        let after = Self.applying(first, archive, to: store)
        let second = Self.plan(archive, store: after)
        #expect(second.inserts.isEmpty)
        for record in archive { #expect(second.target(of: record.instanceID) == first.target(of: record.instanceID)) }
        #expect(RepairPlanner.plan(RepairSnapshot(metadata: after), context: settledContext).isEmpty)
    }

    // MARK: Documents

    static func record(
        _ instance: Int, id: Int? = nil, created: Int = 0, deleted: Bool = false, file: Int? = nil, text: Int? = nil
    ) -> ArchiveDocumentRecord {
        var record = F.document(title: "Brief \(instance)")
        (record.instanceID, record.id, record.createdAt) = (uuid(instance), uuid(id ?? instance + 1000), at(created))
        record.deletedAt = deleted ? at(5) : nil
        record.file = file.map { ArchiveBlobRecord(id: uuid($0 + 1000), instanceID: uuid($0), createdAt: at(0)) }
        record.text = text.map { ArchiveBlobRecord(id: uuid($0 + 1000), instanceID: uuid($0), createdAt: at(0)) }
        return record
    }

    /// B1 and B3: presence is by the document's `instanceID` only; a foreign file or text record is a conflict.
    @Test func aDocumentIsOneUnitDecidedByItsInstanceID() {
        let store = Plan.StoreDocuments(
            documents: [uuid(1): false, uuid(2): true], files: [uuid(20)], texts: [uuid(30)])
        #expect(Plan.unit(for: Self.record(1, file: 21, text: 31), store: store) == .present)
        #expect(Plan.unit(for: Self.record(2), store: store) == .presentInTrash, "trashed here, live in the archive")
        #expect(Plan.unit(for: Self.record(2, deleted: true), store: store) == .present, "trashed on both sides")
        #expect(Plan.unit(for: Self.record(1, deleted: true), store: store) == .present, "live here")
        #expect(Plan.unit(for: Self.record(3, file: 21, text: 31), store: store) == .insert)
        #expect(Plan.unit(for: Self.record(3), store: store) == .insert, "no file and no text")
        #expect(Plan.unit(for: Self.record(3, file: 20, text: 31), store: store) == .conflict)
        #expect(Plan.unit(for: Self.record(3, file: 21, text: 30), store: store) == .conflict)
        #expect(Plan.unit(for: Self.record(1, file: 20), store: store) == .present, "present comes first")
        #expect(Plan.unit(for: Self.record(3), isFirstOfItsInstance: false, store: store) == .duplicate)
        // A file's `instanceID` among the texts, or a text's among the files, is no conflict.
        #expect(Plan.unit(for: Self.record(3, file: 30, text: 20), store: store) == .insert)
    }

    /// pklnx/dokumentum-legacy#381: an archive document whose `id` the store holds under another `instanceID` is another copy, skipped also
    /// when it differs; listed apart only when every entry of the `id` is in the Trash here and the archive's is not.
    @Test func aDocumentWhoseIDTheStoreHoldsIsAnotherCopy() {
        // `id` 1001 has a live entry; 1002 only trashed entries; 1003 a live and a trashed one (the store layer gives
        // `false`: not every entry is trashed).
        let store = Plan.StoreDocuments(
            documents: [uuid(1): false], ids: [uuid(1001): false, uuid(1002): true, uuid(1003): false],
            files: [uuid(20)], texts: [uuid(30)])
        #expect(Plan.unit(for: Self.record(4, id: 1001), store: store) == .anotherCopy)
        #expect(Plan.unit(for: Self.record(4, id: 1002), store: store) == .anotherCopyInTrash, "every entry trashed")
        #expect(Plan.unit(for: Self.record(4, id: 1003), store: store) == .anotherCopy, "one entry live")
        #expect(Plan.unit(for: Self.record(4, id: 1002, deleted: true), store: store) == .anotherCopy, "both trashed")
        #expect(Plan.unit(for: Self.record(4, id: 1001, deleted: true), store: store) == .anotherCopy, "live here")
        #expect(Plan.unit(for: Self.record(1, id: 1002), store: store) == .present, "the instanceID comes first")
        #expect(Plan.unit(for: Self.record(4, id: 1001, file: 20), store: store) == .anotherCopy, "before a conflict")
        #expect(Plan.unit(for: Self.record(4, id: 1001), isFirstOfItsInstance: false, store: store) == .duplicate)
        #expect(Plan.unit(for: Self.record(4, id: 1004), store: store) == .insert, "an id the store lacks")
        #expect(Plan.unit(for: Self.record(4, id: 1004, file: 20), store: store) == .conflict)
    }

    /// Oldest first (not by `instanceID`: the oldest here has the highest), then by `instanceID`; of two folders with
    /// one `instanceID` the first is the unit.
    @Test func documentsAreOrderedOldestFirst() {
        func document(_ name: String, _ record: ArchiveDocumentRecord, trash: Bool = false) -> ArchiveFolder.Document {
            .init(folderName: name, isInTrash: trash, record: record, pdf: nil, text: nil)
        }
        let ordered = Plan.order([
            document("c", Self.record(3, created: 1)), document("b", Self.record(2, created: 5)),
            document("z", Self.record(1, created: 5), trash: true), document("a", Self.record(1, created: 5)),
        ])
        #expect(ordered.map(\.document.path) == ["documents/c", "documents/a", "trash/z", "documents/b"])
        #expect(ordered.map(\.isFirst) == [true, true, false, true])
    }

    /// pklnx/dokumentum-legacy#381: the documents of one `id` are one group at the place of its oldest member, whole, before a document of
    /// another `id` that is older than the group's other members.
    @Test func aGroupOfOneIDTakesThePlaceOfItsOldestMember() {
        func document(_ name: String, _ record: ArchiveDocumentRecord) -> ArchiveFolder.Document {
            .init(folderName: name, isInTrash: false, record: record, pdf: nil, text: nil)
        }
        let documents = [
            document("x10", Self.record(2, id: 900, created: 10)), document("y5", Self.record(3, created: 5)),
            document("x1", Self.record(1, id: 900, created: 1)),
        ]
        let groups = Plan.groups(documents)
        #expect(groups.map { $0.map(\.document.folderName) } == [["x1", "x10"], ["y5"]])
        #expect(Plan.order(documents).map(\.document.folderName) == ["x1", "x10", "y5"])
        #expect(Plan.order(documents).map(\.isFirst) == [true, true, true])
    }

    /// pklnx/dokumentum-legacy#381: `isFirst` is set on the plain order, not on the grouped one. B (`id` X, instance 2, t=1), C (`id` Y,
    /// instance 1, t=5) and A (`id` X, instance 1, t=10): grouping hands A its turn before C, but C is the older folder
    /// of instance 1, so C counts and A is the duplicate, as without groups.
    @Test func theOlderFolderOfAnInstanceCountsAlsoWhenGroupingMovesTheOther() {
        func document(_ name: String, _ record: ArchiveDocumentRecord) -> ArchiveFolder.Document {
            .init(folderName: name, isInTrash: false, record: record, pdf: nil, text: nil)
        }
        let ordered = Plan.order([
            document("A", Self.record(1, id: 800, created: 10)), document("C", Self.record(1, id: 801, created: 5)),
            document("B", Self.record(2, id: 800, created: 1)),
        ])
        #expect(ordered.map(\.document.folderName) == ["B", "A", "C"])
        #expect(ordered.map(\.isFirst) == [true, false, true])
    }

    // MARK: Saved views

    static func mapping(_ pairs: [MetadataKind: [Int: Int]]) -> (MetadataKind, UUID) -> UUID? {
        { kind, id in
            pairs[kind]?.first { uuid($0.key) == id }.map { uuid($0.value) }
        }
    }

    /// No chip names a mapped record: the stored string stays byte for byte, also in a form `storedValue` would not
    /// write (spaces, another key order, lower-case UUIDs).
    @Test func aFilterWithoutAMappedChipStaysByteForByte() {
        let stored = """
            { "v" : 1, "tokens" : [ {"kind":"tag","id":"\(uuid(7).uuidString.lowercased())"}, {"kind":"inbox"} ],
              "text" : "strom" }
            """
        let filter = Plan.filter(stored, mapped: Self.mapping([.tag: [8: 50], .correspondent: [7: 51]]))
        #expect(filter == .verbatim(stored))
        #expect(filter.storedValue == stored)
        let empty = #"{"text":"","tokens":[],"v":1}"#
        #expect(Plan.filter(empty, mapped: { _, _ in uuid(1) }) == .verbatim(empty), "no chip, nothing to rewrite")
    }

    /// A chip that names a mapped record gets the store record's `instanceID`; the rest stays, in its order.
    @Test func aMappedChipIsRewritten() throws {
        let criteria = try #require(
            SavedViewCriteria(
                text: "strom", tokens: [.inbox, .tag(uuid(7)), .correspondent(uuid(8)), .documentType(uuid(9))]))
        let filter = Plan.filter(
            criteria.storedValue, mapped: Self.mapping([.tag: [7: 50], .documentType: [9: 52], .correspondent: [7: 1]]))
        let expected = try #require(
            SavedViewCriteria(
                text: "strom", tokens: [.inbox, .tag(uuid(50)), .correspondent(uuid(8)), .documentType(uuid(52))]))
        #expect(filter == .rewritten(expected.storedValue))
        #expect(SavedViewFilter(storedValue: filter.storedValue) == .filter(expected))
    }

    /// Two chips that end at the same record become one.
    @Test func twoChipsEndingAtOneRecordBecomeOne() throws {
        let criteria = try #require(
            SavedViewCriteria(text: "", tokens: [.tag(uuid(7)), .tag(uuid(50)), .tag(uuid(8)), .favorites]))
        let filter = Plan.filter(criteria.storedValue, mapped: Self.mapping([.tag: [7: 50, 8: 50]]))
        let expected = try #require(SavedViewCriteria(text: "", tokens: [.tag(uuid(50)), .favorites]))
        #expect(filter == .rewritten(expected.storedValue))
    }

    /// A filter this build cannot read is never rewritten: byte for byte, and told apart so it is counted.
    @Test func aNewerOrUnreadableFilterStaysVerbatim() {
        let newer = #"{"text":"","tokens":[{"id":"\#(uuid(7).uuidString)","kind":"tag"}],"v":2}"#
        let newKind = #"{"text":"","tokens":[{"id":"\#(uuid(7).uuidString)","kind":"folder"}],"v":1}"#
        for stored in [newer, newKind, "", "not json"] {
            #expect(Plan.filter(stored, mapped: Self.mapping([.tag: [7: 50]])) == .unreadable(stored))
        }
    }

    /// The rewrite reads without the caps (`init(reading:tokens:)`): a stored filter over the chip cap keeps every
    /// chip.
    @Test func aFilterOverACapIsRewrittenNotDropped() {
        let tokens = (1...(SavedViewCriteria.maxTokens + 5)).map { #"{"id":"\#(uuid($0).uuidString)","kind":"tag"}"# }
        let stored = #"{"text":"","tokens":[\#(tokens.joined(separator: ","))],"v":1}"#
        let filter = Plan.filter(stored, mapped: Self.mapping([.tag: [1: 500]]))
        guard case .rewritten(let value) = filter, case .filter(let criteria) = SavedViewFilter(storedValue: value)
        else {
            Issue.record("\(filter)")
            return
        }
        #expect(criteria.tokens.count == SavedViewCriteria.maxTokens + 5)
        #expect(criteria.tokens.first == .tag(uuid(500)))
    }

    // MARK: Integrity

    /// The folder's kind decides the refusal: a `….partial` name or a manifest that is not complete is incomplete; a
    /// folder without a manifest, or with another format, is not an archive (not "export again").
    @Test func theRefusalFollowsTheFoldersKind() throws {
        let partial = try F.writeFolder(documents: [], name: "Dokumentum Archive 2026-11-16 1432.partial")
        #expect(throws: ArchiveIntegrity.Refusal.incomplete) { try ArchiveIntegrity.read(at: partial) }
        let partialWithoutManifest = try F.writeFolder(documents: [], name: "X.partial", manifest: .none)
        #expect(throws: ArchiveIntegrity.Refusal.incomplete) { try ArchiveIntegrity.read(at: partialWithoutManifest) }
        let stopped = try F.writeFolder(
            documents: [], manifest: #"{"complete":false,"format":"dokumentum-archive","version":"1.0"}"#)
        #expect(throws: ArchiveIntegrity.Refusal.incomplete) { try ArchiveIntegrity.read(at: stopped) }
        let noManifest = try F.writeFolder(documents: [("d", F.document(title: "A"))], manifest: .none)
        #expect(throws: ArchiveIntegrity.Refusal.notAnArchive) { try ArchiveIntegrity.read(at: noManifest) }
        #expect(throws: ArchiveIntegrity.Refusal.notAnArchive, "a folder inside an archive") {
            try ArchiveIntegrity.read(at: noManifest.appending(path: "documents"))
        }
        let other = try F.writeFolder(
            documents: [], manifest: #"{"complete":true,"format":"paperless","version":"1.0"}"#)
        #expect(throws: ArchiveIntegrity.Refusal.notAnArchive) { try ArchiveIntegrity.read(at: other) }
        let newer = try F.writeFolder(
            documents: [], manifest: #"{"complete":true,"format":"dokumentum-archive","version":"2.0"}"#)
        #expect(throws: ArchiveIntegrity.Refusal.newerVersion("2.0")) { try ArchiveIntegrity.read(at: newer) }
        let broken = try F.writeFolder(documents: [("d", F.document(title: "A"))])
        try Data("{}".utf8).write(to: broken.appending(path: "documents/d/document.json"))
        #expect(throws: ArchiveIntegrity.Refusal.unreadable("documents/d/document.json")) {
            try ArchiveIntegrity.read(at: broken)
        }
    }

    /// A later 1.x with keys this build does not know reads.
    @Test func aLaterMinorVersionReads() throws {
        let manifest = try F.manifestJSON(version: "1.7", extra: ["newKey": "value"])
        let folder = try F.writeFolder(documents: [], manifest: manifest)
        #expect(try ArchiveIntegrity.read(at: folder).manifest.version == "1.7")
    }

    /// The manifest's counts against what the folder holds; `writeFolder`'s manifest counts nothing.
    @Test func countsAreCheckedAgainstTheFolder() throws {
        let empty = try ArchiveIntegrity.read(at: F.writeFolder(documents: []))
        #expect(ArchiveIntegrity.countMismatches(in: empty).isEmpty)
        let folder = try ArchiveIntegrity.read(
            at: F.writeFolder(
                documents: [("a", F.document(title: "A")), ("b", F.document(title: "B"))],
                trash: [("c", F.document(title: "C"))], tags: [F.tag(name: "Haus")],
                documentTypes: [F.metadata(name: "Rechnung")]))
        #expect(
            ArchiveIntegrity.countMismatches(in: folder) == [
                .init(kind: .documents, manifest: 0, found: 2), .init(kind: .trash, manifest: 0, found: 1),
                .init(kind: .tags, manifest: 0, found: 1), .init(kind: .documentTypes, manifest: 0, found: 1),
            ])
    }

    @Test func duplicateInstanceIDsInsideTheFolderAreFound() throws {
        var first = F.document(title: "A")
        var second = F.document(title: "B")
        second.instanceID = first.instanceID
        let blob = ArchiveBlobRecord(id: UUID(), instanceID: uuid(20), createdAt: at(0))
        first.file = blob
        second.file = blob
        first.text = blob
        var tag = F.tag(name: "Haus")
        tag.instanceID = uuid(3)
        let folder = try ArchiveIntegrity.read(
            at: F.writeFolder(documents: [("a", first)], trash: [("b", second)], tags: [tag, tag]))
        #expect(
            ArchiveIntegrity.duplicateInstances(in: folder) == [
                .init(entity: .document, instanceID: first.instanceID), .init(entity: .file, instanceID: uuid(20)),
                .init(entity: .tag, instanceID: uuid(3)),
            ])
        let clean = try ArchiveIntegrity.read(at: F.writeFolder(documents: [("a", F.document(title: "A"))]))
        #expect(ArchiveIntegrity.duplicateInstances(in: clean).isEmpty)
    }

    /// What makes a document damaged: a PDF that is missing though `document.json` describes one, one it does not
    /// describe, another size, another checksum.
    @Test func aDocumentsPDFIsCheckedAgainstItsRecord() {
        var record = Self.record(1, file: 20)
        (record.pdfByteCount, record.pdfSHA256) = (4, "abc")
        let pdf = URL(filePath: "/tmp/document.pdf")
        func document(_ record: ArchiveDocumentRecord, pdf: URL?) -> ArchiveFolder.Document {
            .init(folderName: "d", isInTrash: false, record: record, pdf: pdf, text: nil)
        }
        #expect(ArchiveIntegrity.damage(of: document(record, pdf: pdf)) == nil)
        #expect(ArchiveIntegrity.damage(of: document(record, pdf: nil)) == .missingPDF)
        #expect(ArchiveIntegrity.damage(of: document(Self.record(1, file: 20), pdf: nil)) == nil, "no data yet")
        #expect(ArchiveIntegrity.damage(of: document(Self.record(1), pdf: nil)) == nil, "no file record")
        #expect(ArchiveIntegrity.damage(of: document(Self.record(1, file: 20), pdf: pdf)) == .undescribedPDF)
        var withoutFile = record
        withoutFile.file = nil
        #expect(ArchiveIntegrity.damage(of: document(withoutFile, pdf: pdf)) == .undescribedPDF)

        #expect(ArchiveIntegrity.damage(of: record, pdfByteCount: 4, pdfSHA256: "abc") == nil)
        #expect(ArchiveIntegrity.damage(of: record, pdfByteCount: 5, pdfSHA256: "abc") == .byteCount)
        #expect(ArchiveIntegrity.damage(of: record, pdfByteCount: 4, pdfSHA256: "abd") == .checksum)
    }
}
