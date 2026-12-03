import DokumentumKit
import Foundation
import SwiftData

// Matching rules on the store (pklnx/dokumentum-legacy#10, part 1b): the rules as values, and the shared fill of a background write.
// docs/development/matching.md, "Matching rules", has the whole picture.

/// The rule records of the store as values.
enum MatchingStore {
    /// The rule records as values, and how many rule records were left out because their copies are tied.
    struct RuleRecords {
        var rules: [MatchingRule] = []
        /// Distinct `instanceID`s with a live record with a rule whose copies are **tied** (no unique pick,
        /// `MatchingStore.picks`; CloudKit Development data only, pklnx/dokumentum-legacy#331).
        var copied = 0
    }

    /// The rules of the records with a rule (a `matchModeRaw` that is not `""`), in a context that ends with the read:
    /// one fetch per entity with a predicate on the rule field, so a store without rules reads no row (review N4).
    /// Copies sharing an `instanceID` are met through their **pick** (`MetadataCopies`, pklnx/dokumentum-legacy#331), taken among **all**
    /// records of those `instanceID`s, tombstones included, as the fill takes it (review A of pklnx/dokumentum-legacy#205, N5): a second fetch
    /// by `instanceID`, only when rules exist. A rule applies when the pick is live and has a rule, whatever a hidden
    /// copy holds; a tombstone pick is never a rule (T10), and a **tied** group is left out and counted.
    static func readRules(in container: ModelContainer) throws -> [MatchingRule] {
        try readRuleRecords(in: container).rules
    }

    static func readRuleRecords(in container: ModelContainer) throws -> RuleRecords {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let none = MatchMode.none.storedValue ?? ""
        let tags = try context.fetch(FetchDescriptor<Tag>(predicate: #Predicate { $0.matchModeRaw != none }))
        let correspondents = try context.fetch(
            FetchDescriptor<Correspondent>(predicate: #Predicate { $0.matchModeRaw != none }))
        let types = try context.fetch(
            FetchDescriptor<DocumentType>(predicate: #Predicate { $0.matchModeRaw != none }))
        var records = RuleRecords()
        if !tags.isEmpty {
            let ids = Array(Set(tags.map(\.instanceID)))
            let all = try context.fetch(FetchDescriptor<Tag>(predicate: #Predicate { ids.contains($0.instanceID) }))
            records.add(tags, all: all, rule: rule)
        }
        if !correspondents.isEmpty {
            let ids = Array(Set(correspondents.map(\.instanceID)))
            let all = try context.fetch(
                FetchDescriptor<Correspondent>(predicate: #Predicate { ids.contains($0.instanceID) }))
            records.add(correspondents, all: all, rule: rule)
        }
        if !types.isEmpty {
            let ids = Array(Set(types.map(\.instanceID)))
            let all = try context.fetch(
                FetchDescriptor<DocumentType>(predicate: #Predicate { ids.contains($0.instanceID) }))
            records.add(types, all: all, rule: rule)
        }
        return records
    }

    /// The pick of each `instanceID` among `records`, tombstones included (`MetadataCopies.uniquePicks`, pklnx/dokumentum-legacy#331), and
    /// none for a **tied** group, whose copies have no unique pick (review A of pklnx/dokumentum-legacy#205, B1).
    ///
    /// Why not the first one read: the order of a fetch without sort descriptors is not stable between contexts
    /// (measured: of two live copies, the write's context read the younger one first in 3 of 10 runs, the check's
    /// context the older one), so the fill would link one copy and the check read the other, and the write would back
    /// off on every attempt. The pick does not depend on the order, and `RowRecords` keeps it, so the fill and the
    /// check meet the same row. A tied group has no such row, so it is treated like a tombstone in matching: never a
    /// rule, never linked, so no check ever has to meet it. A copy without a rule next to a pick with a rule is not
    /// fetched in `readRuleRecords`, which fetches every row of those `instanceID`s.
    static func picks<T: MetadataCopy>(_ records: [T]) -> [T] {
        MetadataCopies.uniquePicks(records)
    }

    /// The `instanceID`s of `records` whose copies are tied (`MetadataCopies.tied`): **the one counting rule** for
    /// copies left out, which `picks` and the classification write (`MetadataFill.copies()`, pklnx/dokumentum-legacy#207, pklnx/dokumentum-legacy#331) both use.
    static func copied<T: MetadataCopy>(_ records: [T]) -> Set<UUID> {
        MetadataCopies.tied(records)
    }

    /// The rules of live records among `records`: what the write context fetched, as values.
    static func rules(of metadata: MetadataFill.Live) -> [MatchingRule] {
        unique(
            metadata.tags.values.compactMap(liveRule) + metadata.correspondents.values.compactMap(liveRule)
                + metadata.documentTypes.values.compactMap(liveRule))
    }

    static func rule(_ record: Tag) -> MatchingRule {
        MatchingRule(
            id: record.instanceID, kind: .tag, name: record.name, mode: record.matchMode, pattern: record.matchPattern)
    }

    static func rule(_ record: Correspondent) -> MatchingRule {
        MatchingRule(
            id: record.instanceID, kind: .correspondent, name: record.name, mode: record.matchMode,
            pattern: record.matchPattern)
    }

    static func rule(_ record: DocumentType) -> MatchingRule {
        MatchingRule(
            id: record.instanceID, kind: .documentType, name: record.name, mode: record.matchMode,
            pattern: record.matchPattern)
    }

    /// The rule of a live record with a rule; `nil` for no rule or a tombstone.
    static func liveRule(_ record: Tag) -> MatchingRule? {
        record.isLive && record.matchMode != .none ? rule(record) : nil
    }

    static func liveRule(_ record: Correspondent) -> MatchingRule? {
        record.isLive && record.matchMode != .none ? rule(record) : nil
    }

    static func liveRule(_ record: DocumentType) -> MatchingRule? {
        record.isLive && record.matchMode != .none ? rule(record) : nil
    }

    private static func unique(_ rules: [MatchingRule]) -> [MatchingRule] {
        var seen: Set<UUID> = []
        return rules.filter { seen.insert($0.id).inserted }
    }
}

extension MatchingStore.RuleRecords {
    /// For each `instanceID` of `ruled` (records with a rule), the pick among `all` (every row of those
    /// `instanceID`s, tombstones included): its rule when it is live and has one. A tied group adds no rule and is
    /// counted when one of its rows with a rule is live.
    fileprivate mutating func add<T: MatchingRuleRecord>(_ ruled: [T], all: [T], rule: (T) -> MatchingRule) {
        let rows = Dictionary(grouping: all, by: \.instanceID)
        var copied: Set<UUID> = []
        var seen: Set<UUID> = []
        for record in ruled where seen.insert(record.instanceID).inserted {
            let group = rows[record.instanceID] ?? [record]
            guard let pick = MetadataCopies.uniquePick(group) else {
                if ruled.contains(where: { $0.instanceID == record.instanceID && $0.isLive }) {
                    copied.insert(record.instanceID)
                }
                continue
            }
            if pick.isLive && pick.matchMode != .none { rules.append(rule(pick)) }
        }
        self.copied += copied.count
    }
}

/// The text result write's rules (plan of pklnx/dokumentum-legacy#10, §4, N6): read and evaluated before the write, outside its window.
struct TextWriteRules: Sendable {
    /// The live rules as the snapshot read them.
    var rules: [MatchingRule]
    var outcome: RuleOutcome
    /// The text they were evaluated on: the text the write stores.
    var text: String
    var budget: MatchingBudget
}

/// What a fill did to one document.
struct RuleFill: Equatable, Sendable {
    /// The rules linked something.
    var changed = false
    /// A correspondent or type stayed empty because several records matched (P2).
    var ambiguous = false
    /// Rules skipped as invalid or timed out on this document.
    var invalid = 0
    var timedOut = 0
}

/// **The fill of a document's correspondent, type and tags in a background write** (plan of pklnx/dokumentum-legacy#10, §3, §4a): the one
/// seam the text result write and the bulk run (`MatchingRun`) share, and pklnx/dokumentum-legacy#11's detection extends.
///
/// - **One fetch** of the correspondents, types and tags (`RowRecords.fetchMetadata`, in the order the store returns
///   them with each `instanceID`'s pick first, pklnx/dokumentum-legacy#331; a step that needs keeper order sorts with `keeperOrder`) in the write's context, only when a step needs it
///   (review N4: a text write without rules fetches nothing).
/// - **Rules first** (`applyRules`): the correspondent and the type only when the document has none, matching tags
///   added; nothing is removed or replaced, `touch()` is never called, and an outcome that changes nothing writes
///   nothing (T4). Only live records are linked.
/// - **Detection** (pklnx/dokumentum-legacy#11, part 2; `applyDetection`, `DetectionFill.swift`) runs on the row as the rules left it: on
///   the `done` path in the text write, on the `classify` path after the classifier, in both classification exits
///   (pklnx/dokumentum-legacy#11's Q3: the classifier wins).
/// - **One related-row map** (`related`) collects every metadata row a step links. A link writes the record's
///   inverse relationship, so the write's check reads each of them again with the document row
///   (`RowState.read`); a rule edited, renamed or merged in the window makes the write back off. The rows a
///   document had linked before are not in it: no decision of a fill reads them (emptiness is the document row's
///   link, which the check compares).
struct MetadataFill {
    /// The live picks of the write's context, by `instanceID` (`picks()` filtered by `isLive`): of each `instanceID`
    /// the pick among all its rows, only if the pick is live, and none for a tied group (`MatchingStore.picks`,
    /// review A of pklnx/dokumentum-legacy#205, B1, pklnx/dokumentum-legacy#331): for a tied group the write's check (`RowState.read`) could read another copy than
    /// the fill linked, and the write would back off for ever.
    struct Live {
        var tags: [UUID: Tag] = [:]
        var correspondents: [UUID: Correspondent] = [:]
        var documentTypes: [UUID: DocumentType] = [:]
    }

    /// Every tag, correspondent and type of the write's context, tombstones and copies included.
    typealias Records = (tags: [Tag], correspondents: [Correspondent], documentTypes: [DocumentType])

    /// The `instanceID`s per kind whose copies in the write's context are tied (`MatchingStore.copied`, pklnx/dokumentum-legacy#331).
    struct Copies {
        var tags: Set<UUID> = []
        var correspondents: Set<UUID> = []
        var documentTypes: Set<UUID> = []
    }

    let context: ModelContext
    /// Every metadata row a step linked, as this context read it.
    private(set) var related: [RowKey: RowState] = [:]
    private var fetchedRecords: Records?
    private var fetchedPicks: Live?
    private var fetched: Live?

    init(context: ModelContext) {
        self.context = context
    }

    /// Every metadata record of the write's context, fetched once per fill (`RowRecords.fetchMetadata`): the
    /// classification write resolves the classifier's names on them, and `live()` is built from them, so a write
    /// with both fetches once (review A of pklnx/dokumentum-legacy#205 for pklnx/dokumentum-legacy#11).
    mutating func records() throws -> Records {
        if let fetchedRecords { return fetchedRecords }
        let records = try RowRecords.fetchMetadata(in: context)
        fetchedRecords = records
        return records
    }

    /// The `instanceID`s with tied copies among `records()`, counted on every record of the write's context,
    /// tombstones included, as `picks()` leaves them out (pklnx/dokumentum-legacy#207, pklnx/dokumentum-legacy#331): the classification write neither captures nor
    /// reads the rule of a linked record whose copies are tied.
    mutating func copies() throws -> Copies {
        let metadata = try records()
        return Copies(
            tags: MatchingStore.copied(metadata.tags),
            correspondents: MatchingStore.copied(metadata.correspondents),
            documentTypes: MatchingStore.copied(metadata.documentTypes))
    }

    /// The pick of each `instanceID` among `records()`, tombstones included, tied groups left out
    /// (`MatchingStore.picks`, pklnx/dokumentum-legacy#331): the row the write's check reads for that `instanceID` (`RowRecords` puts the
    /// pick first), so the classification write captures it for a linked record whichever copy the document links.
    /// Fetched once per fill.
    mutating func picks() throws -> Live {
        if let fetchedPicks { return fetchedPicks }
        let metadata = try records()
        var picks = Live()
        for record in MatchingStore.picks(metadata.tags) { picks.tags[record.instanceID] = record }
        for record in MatchingStore.picks(metadata.correspondents) { picks.correspondents[record.instanceID] = record }
        for record in MatchingStore.picks(metadata.documentTypes) { picks.documentTypes[record.instanceID] = record }
        fetchedPicks = picks
        return picks
    }

    /// Links a live correspondent to `document` and adds its row to `related`, so the write's check reads it again.
    mutating func link(_ record: Correspondent, to document: Document) {
        related[RowKey(entity: .correspondent, instanceID: record.instanceID)] = RowState.capture(record)
        document.correspondent = record
    }

    /// The live picks: `picks()` filtered by `isLive`, so the pick is taken before liveness is read (pklnx/dokumentum-legacy#331): a
    /// tombstone pick next to a live hidden copy is not here. Fetched once per fill.
    mutating func live() throws -> Live {
        if let fetched { return fetched }
        let picks = try picks()
        let live = Live(
            tags: picks.tags.filter { $0.value.isLive },
            correspondents: picks.correspondents.filter { $0.value.isLive },
            documentTypes: picks.documentTypes.filter { $0.value.isLive })
        fetched = live
        return live
    }

    /// The text write's rules (§4, N6): when the live rules this context fetched differ from the snapshot (a rule
    /// added, edited, merged or removed in between), the outcome is evaluated again on the fetched rules.
    mutating func applyRules(_ rules: TextWriteRules, to document: Document) throws -> RuleFill {
        var outcome = rules.outcome
        let current = MatchingStore.rules(of: try live())
        if Set(current) != Set(rules.rules) {
            outcome = MatchingRules.evaluate(text: rules.text, rules: current, budget: rules.budget)
        }
        return try applyRules(outcome, to: document)
    }

    /// Rules first (§3): applies `outcome` to the document as this context fetched it.
    mutating func applyRules(_ outcome: RuleOutcome, to document: Document) throws -> RuleFill {
        var fill = RuleFill(invalid: outcome.invalid.count, timedOut: outcome.timedOut.count)
        fill.ambiguous =
            (outcome.ambiguous.contains(.correspondent) && document.correspondent == nil)
            || (outcome.ambiguous.contains(.documentType) && document.documentType == nil)
        guard outcome.correspondent != nil || outcome.documentType != nil || !outcome.tags.isEmpty else { return fill }
        let live = try live()
        if document.correspondent == nil, let id = outcome.correspondent, let record = live.correspondents[id] {
            link(record, to: document)
            fill.changed = true
        }
        if document.documentType == nil, let id = outcome.documentType, let record = live.documentTypes[id] {
            related[RowKey(entity: .documentType, instanceID: id)] = RowState.capture(record)
            document.documentType = record
            fill.changed = true
        }
        let tags = document.tags ?? []
        let linked = Set(tags.map(\.instanceID))
        let added = outcome.tags.subtracting(linked).sorted { $0.uuidString < $1.uuidString }.compactMap {
            live.tags[$0]
        }
        if !added.isEmpty {
            for record in added {
                related[RowKey(entity: .tag, instanceID: record.instanceID)] = RowState.capture(record)
            }
            document.tags = tags + added
            fill.changed = true
        }
        return fill
    }
}

/// `records` in the repair's keeper order: oldest `createdAt`, then the smaller `instanceID.uuidString`.
func keeperOrder<T>(_ records: [T], _ createdAt: KeyPath<T, Date>, _ instanceID: KeyPath<T, UUID>) -> [T] {
    records.sorted { lhs, rhs in
        lhs[keyPath: createdAt] != rhs[keyPath: createdAt]
            ? lhs[keyPath: createdAt] < rhs[keyPath: createdAt]
            : lhs[keyPath: instanceID].uuidString < rhs[keyPath: instanceID].uuidString
    }
}
