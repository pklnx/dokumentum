import CoreData
import DokumentumKit
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// `MetadataCopies` (pklnx/dokumentum-legacy#331): the pick of tags, correspondents and document types sharing an `instanceID` (test 2), and
/// the counts and field rules of copies that differ (test 14).
struct MetadataCopiesTests {
    static let created = Date(timeIntervalSince1970: 1_794_571_200)

    // MARK: 2. The pick and the order

    /// Two copies of one `instanceID`, the smaller token on `a`; `b` gets the larger token and is `olderBy` older.
    private static func pair<T: MetadataCopy>(
        _ make: (Date) -> T, _ instanceID: ReferenceWritableKeyPath<T, UUID>,
        _ tiebreaker: ReferenceWritableKeyPath<T, UUID?>, olderBy: TimeInterval
    ) -> (a: T, b: T) {
        let a = make(created)
        let b = make(created.addingTimeInterval(-olderBy))
        b[keyPath: instanceID] = a[keyPath: instanceID]
        a[keyPath: tiebreaker] = CopyTokens.smaller
        b[keyPath: tiebreaker] = CopyTokens.larger
        return (a, b)
    }

    /// The pick of `a` and `b` in both orders, and `ordered` with another record before and after them.
    private static func expectPick<T: MetadataCopy>(
        _ a: T, _ b: T, other: (Date) -> T, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(MetadataCopies.pick([a, b]) === a, sourceLocation: sourceLocation)
        #expect(MetadataCopies.pick([b, a]) === a, sourceLocation: sourceLocation)
        #expect(MetadataCopies.uniquePick([b, a]) === a, sourceLocation: sourceLocation)
        let (x, y) = (other(created), other(created))
        let ordered = MetadataCopies.ordered([x, b, y, a])
        func ids(_ rows: [T]) -> [ObjectIdentifier] { rows.map { ObjectIdentifier($0) } }
        #expect(ids(ordered) == ids([x, a, b, y]), sourceLocation: sourceLocation)
        #expect(ids(MetadataCopies.picks([x, b, y, a])) == ids([x, a, y]), sourceLocation: sourceLocation)
    }

    /// Test 2: for each kind, two copies in both orders, with `createdAt` equal and with the larger token's
    /// `createdAt` older: the pick is the smaller token every time, and `ordered` puts it first next to the other
    /// copies of its `instanceID`. A tombstone with the smaller token is the pick next to a live copy (counter-proofs:
    /// keeping the first fetched fails one order; keeping the oldest `createdAt` fails the second fixture; picking
    /// among live rows only fails the tombstone case).
    @Test(arguments: [0, 60] as [TimeInterval])
    func thePickIsTheSmallerTokenInEveryOrder(olderBy: TimeInterval) {
        let tags = Self.pair(
            { DokumentumCore.Tag(name: "Strom", createdAt: $0) }, \.instanceID, \.tiebreaker, olderBy: olderBy)
        Self.expectPick(tags.a, tags.b, other: { DokumentumCore.Tag(name: "Andere", createdAt: $0) })
        let correspondents = Self.pair(
            { Correspondent(name: "Stadtwerke", createdAt: $0) }, \.instanceID, \.tiebreaker, olderBy: olderBy)
        Self.expectPick(correspondents.a, correspondents.b, other: { Correspondent(name: "Andere", createdAt: $0) })
        let types = Self.pair(
            { DocumentType(name: "Rechnung", createdAt: $0) }, \.instanceID, \.tiebreaker, olderBy: olderBy)
        Self.expectPick(types.a, types.b, other: { DocumentType(name: "Andere", createdAt: $0) })

        // Pick, then filter: a tombstone with the smaller token is the pick.
        tags.a.mergedIntoID = UUID()
        correspondents.a.mergedIntoID = UUID()
        types.a.mergedIntoID = UUID()
        #expect(MetadataCopies.pick([tags.b, tags.a]) === tags.a)
        #expect(MetadataCopies.pick([correspondents.b, correspondents.a]) === correspondents.a)
        #expect(MetadataCopies.pick([types.b, types.a]) === types.a)
    }

    /// Tied copies (no token on either row) have no unique pick and are named by `tied`; a row with a token comes
    /// before one without (counter-proof: `uniquePick` as `pick` fails the tied case).
    @Test func tiedCopiesHaveNoUniquePick() {
        let tied = Self.pair({ Correspondent(name: "A", createdAt: $0) }, \.instanceID, \.tiebreaker, olderBy: 0)
        (tied.a.tiebreaker, tied.b.tiebreaker) = (nil, nil)
        #expect(MetadataCopies.uniquePick([tied.a, tied.b]) == nil)
        #expect(MetadataCopies.pick([tied.b, tied.a]) === tied.b, "the readers' last resort: the place")
        #expect(MetadataCopies.tied([tied.a, tied.b]) == [tied.a.instanceID])
        #expect(MetadataCopies.uniquePicks([tied.a, tied.b]).isEmpty)
        tied.b.tiebreaker = CopyTokens.larger
        #expect(MetadataCopies.uniquePick([tied.a, tied.b]) === tied.b, "a token comes before none")
        #expect(MetadataCopies.tied([tied.a, tied.b]).isEmpty)
    }

    /// Test 2 on a store: `RowRecords.fetchMetadata` and `RowRecords.read` keep the pick of every kind, in both
    /// insertion orders (counter-proof: `fetchMetadata` without `MetadataCopies.ordered` keeps the first-inserted
    /// copy in `.pickSecond`).
    @Test(arguments: CopyTokens.picked)
    func theRowRecordsKeepThePick(tokens: CopyTokens) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        var picks: [MetadataKind: (instanceID: UUID, pick: UUID)] = [:]
        for kind in MetadataKind.allCases {
            let copies = try store.insertCopies(kind, "Privat", tokens: tokens)
            picks[kind] = (copies.instanceID, ProcessingStore.pickAndHidden(copies, tokens).pick)
        }
        let context = ModelContext(store.container)
        let fetched = try RowRecords.fetchMetadata(in: context)
        let records = try RowRecords.read([], in: ModelContext(store.container))

        let tag = try #require(picks[.tag])
        let correspondent = try #require(picks[.correspondent])
        let type = try #require(picks[.documentType])
        #expect(fetched.tags.first { $0.instanceID == tag.instanceID }?.id == tag.pick)
        #expect(fetched.correspondents.first { $0.instanceID == correspondent.instanceID }?.id == correspondent.pick)
        #expect(fetched.documentTypes.first { $0.instanceID == type.instanceID }?.id == type.pick)
        #expect(records.tags[tag.instanceID]?.id == tag.pick)
        #expect(records.correspondents[correspondent.instanceID]?.id == correspondent.pick)
        #expect(records.documentTypes[type.instanceID]?.id == type.pick)
    }

    // MARK: 14. Counts and field rules

    /// What a case changes on the pair of tags or correspondents before the count.
    enum Difference: String, CaseIterable, CustomTestStringConvertible {
        case none, tied, colorHex, name, matchPattern, matchModeRaw, mergedPick, reparentedPick, rawParent
        var testDescription: String { rawValue }
    }

    /// Test 14: `MetadataCopies.counts` on the repair's planning read (`RepairStore.read`). Each case makes one pair of
    /// copies (a tag, or for the rule fields a correspondent) and changes one thing. Groups count every pair, tied the
    /// pair without tokens, differing a difference in a compared field. Two cases (N3 of the plan review of pklnx/dokumentum-legacy#331) are
    /// **not** differing: a merged pick next to a live hidden copy (`mergedIntoID` ignored), and a tag whose pick's
    /// parent a merge re-pointed while the hidden copy keeps the loser as its parent (`parent` compared after the merge
    /// chains). A raw parent that differs without a merge is differing (counter-proofs: removing `colorHex` from the
    /// compared fields fails its case; comparing `mergedIntoID` counts the merged pick; comparing the raw parent
    /// `instanceID` counts the re-pointed child).
    @Test(arguments: Difference.allCases)
    func theCountsTellGroupsTiedAndDiffering(difference: Difference) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let context = ModelContext(store.container)
        let kind: MetadataKind = [.name, .matchPattern, .matchModeRaw].contains(difference) ? .correspondent : .tag
        let tokens: CopyTokens = difference == .tied ? .tied : .pickFirst
        let copies = try store.insertCopies(kind, "Privat", rule: (.any, "Privat"), tokens: tokens)
        let (pick, hidden) = ProcessingStore.pickAndHidden(copies, tokens)
        let rows = try ProcessingStore.rows(kind, in: context)
        let pickRow = try #require(rows.first { $0.id == pick })
        let hiddenRow = try #require(rows.first { $0.id == hidden })
        // Importer copies share their `id`; the fixture's rows are told apart by it until here.
        hiddenRow.id = pickRow.id
        switch difference {
        case .none, .tied: break
        case .colorHex: (hiddenRow as? DokumentumCore.Tag)?.colorHex = "#FF0000"
        case .name: (hiddenRow as? Correspondent)?.name = "Privat alt"
        case .matchPattern: hiddenRow.matchPattern = "Anders"
        case .matchModeRaw: hiddenRow.matchModeRaw = "exact"
        case .mergedPick:
            let keeper = DokumentumCore.Tag(name: "Woanders", createdAt: Self.created)
            context.insert(keeper)
            (pickRow as? DokumentumCore.Tag)?.mergedIntoID = keeper.id
            (pickRow as? DokumentumCore.Tag)?.mergedAt = Self.created
        case .reparentedPick, .rawParent:
            let loser = DokumentumCore.Tag(name: "Eltern alt", createdAt: Self.created)
            let keeper = DokumentumCore.Tag(name: "Eltern", createdAt: Self.created)
            context.insert(loser)
            context.insert(keeper)
            if difference == .reparentedPick {
                (loser.mergedIntoID, loser.mergedAt) = (keeper.id, Self.created)
            }
            (pickRow as? DokumentumCore.Tag)?.parent = keeper
            (hiddenRow as? DokumentumCore.Tag)?.parent = loser
        }
        try context.save()

        let counts = try RepairStore.read(in: ModelContext(store.container)).metadataCopies

        let differing: Set<Difference> = [.colorHex, .name, .matchPattern, .matchModeRaw, .rawParent]
        #expect(
            counts
                == MetadataCopies.Counts(
                    groups: 1, tied: difference == .tied ? 1 : 0, differing: differing.contains(difference) ? 1 : 0),
            "\(counts)")
    }

    /// The repair reports the counts, and a store without copies counts none.
    @Test func aRunReportsTheCounts() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertMetadata(.tag, "Allein")
        let none = try RepairRun.perform(
            in: store.container, now: processingStart, hasCompletedImport: true, dedupe: .never, sightings: nil)
        #expect(none.metadataCopies == MetadataCopies.Counts())
        for (kind, tokens) in [(MetadataKind.documentType, CopyTokens.tied), (.tag, .pickSecond)] {
            let copies = try store.insertCopies(kind, "Privat", tokens: tokens)
            try store.shareID(kind, copies)
        }
        let two = try RepairRun.perform(
            in: store.container, now: processingStart, hasCompletedImport: true, dedupe: .never, sightings: nil)
        #expect(two.metadataCopies == MetadataCopies.Counts(groups: 2, tied: 1, differing: 0))
    }

    /// Test 14's counter-proof for `id` and the report: two copies that differ only in `id` differ.
    @Test func copiesThatDifferInTheirIDDiffer() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        try store.insertCopies(.correspondent, "Privat", tokens: .pickFirst)
        let report = try RepairRun.perform(
            in: store.container, now: processingStart, hasCompletedImport: true, dedupe: .never, sightings: nil)
        #expect(report.metadataCopies == MetadataCopies.Counts(groups: 1, tied: 0, differing: 1))
    }

    /// Test 14: every attribute and relationship of `Tag`, `Correspondent` and `DocumentType` in the current schema
    /// has exactly one rule (`MetadataCopies.fieldRules`): compared, compared after the merge chains, or ignored with a
    /// reason, so a new field cannot be left out of the comparison silently (counter-proof: removing a rule entry
    /// fails it).
    @Test func everyFieldOfACopyHasARule() throws {
        let model = try #require(
            NSManagedObjectModel.makeManagedObjectModel(for: DokumentumMigrationPlan.current.models))
        let names = ["Tag", "Correspondent", "DocumentType"]
        #expect(Set(MetadataCopies.fieldRules.keys) == Set(names))
        for name in names {
            let entity = try #require(model.entitiesByName[name])
            let fields = Set(entity.attributesByName.keys).union(entity.relationshipsByName.keys)
            let rules = MetadataCopies.fieldRules[name] ?? [:]
            #expect(Set(rules.keys) == fields, "\(name): \(fields.symmetricDifference(rules.keys).sorted())")
            for (field, rule) in rules {
                if case .ignored(let reason) = rule { #expect(!reason.isEmpty, "\(name).\(field)") }
            }
        }
    }
}

extension ProcessingStore {
    /// Gives the second row of a pair `insertCopies` made the first row's `id`, as importer copies have.
    func shareID(_ kind: MetadataKind, _ copies: (instanceID: UUID, first: UUID, second: UUID)) throws {
        let context = ModelContext(container)
        let rows = try Self.rows(kind, in: context)
        try #require(rows.first { $0.id == copies.second }).id = copies.first
        try context.save()
    }
}
