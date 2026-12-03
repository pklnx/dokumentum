import DokumentumKit
import Foundation
import SwiftData

/// A record's matching rule as the editor shows and saves it (plan of pklnx/dokumentum-legacy#10, §8).
public struct MatchingRuleValue: Sendable, Equatable {
    public var mode: MatchMode
    public var pattern: String

    public init(mode: MatchMode, pattern: String) {
        self.mode = mode
        self.pattern = pattern
    }
}

/// The one place that saves a tag's, correspondent's or document type's matching rule (plan of pklnx/dokumentum-legacy#10, §8): the model
/// side of the rule sheet (pklnx/dokumentum-legacy#10, part 2), in the main context, like `DocumentEditor`.
///
/// - **Only the fields the user changed** are written (`nil` leaves a field alone): a draft can be older than the
///   store (review A of pklnx/dokumentum-legacy#57), and CloudKit's last writer wins per field.
/// - **Only on a live record:** a record merged away or gone meanwhile is left alone (`noMetadata`).
/// - **Copies sharing the `instanceID`** (pklnx/dokumentum-legacy#331): the sheet shows and edits the **pick** (`MetadataCopies`), the copy
///   matching applies, and a save writes the pick's resulting mode and pattern to **every row** of the `instanceID`, so
///   the copies on this device agree. A tombstone pick is `gone`, even next to a live hidden copy (pick, then filter);
///   only **tied** copies, with no unique pick, are `copies` and are refused.
/// - **`unknown`** (a newer build's mode) is kept unless the user picks a mode: passing it writes nothing.
/// - **Validated** (`MatchingRuleValidation.check`) on the values the record will hold; the sheet disables Save
///   before, this refuses what it would not allow.
/// - **One save; a failed save is rolled back**, so nothing stays pending for a later save. No `touch()`: a record
///   has no modification date, and the documents are not changed.
@MainActor
public struct MatchingRuleEditor {
    public enum Outcome: Sendable, Equatable {
        case saved
        /// The record already holds these values: nothing was written.
        case unchanged
        /// No live pick with that `instanceID` (gone or merged meanwhile), or tied copies.
        case noMetadata
        /// The values would not be a valid rule; nothing was written.
        case invalid(MatchingRuleValidation.Problem)
    }

    public let context: ModelContext
    private let saveContext: (ModelContext) throws -> Void

    /// - Parameters:
    ///   - context: the main context, so the library's read sees the change at once.
    ///   - save: saves the context; tests pass one that fails.
    public init(context: ModelContext, save: @escaping (ModelContext) throws -> Void = { try $0.save() }) {
        self.context = context
        saveContext = save
    }

    /// The rule of the live pick of `kind` with `instanceID`, or `nil` when there is none.
    public func rule(of kind: MetadataKind, _ instanceID: UUID) throws -> MatchingRuleValue? {
        try StoreLibrarySource.matchingRule(of: kind, instanceID, in: context)
    }

    /// What the rule sheet (pklnx/dokumentum-legacy#200) shows for a record.
    public enum RecordState: Sendable, Equatable {
        /// The live pick's rule: the sheet edits it.
        case rule(MatchingRuleValue)
        /// Tied copies with a live row (no unique pick: CloudKit Development data only, pklnx/dokumentum-legacy#331): matching never
        /// applies their rule (`MatchingStore.picks`), and `save` refuses them (`noMetadata`), so the sheet says so
        /// instead of offering an edit that would change nothing (review A of pklnx/dokumentum-legacy#205, N6).
        case copies
        /// No row with that `instanceID`, a tombstone pick (merged away, even next to a live hidden copy), or tied
        /// copies without a live row.
        case gone
    }

    /// The state of the record of `kind` with `instanceID`: its pick's rule, `copies`, or `gone`.
    public func state(of kind: MetadataKind, _ instanceID: UUID) throws -> RecordState {
        let records = try Self.records(kind, instanceID, in: context)
        guard !records.isEmpty else { return .gone }
        guard let pick = Self.uniquePick(records) else {
            return records.contains(where: \.isLive) ? .copies : .gone
        }
        guard pick.isLive else { return .gone }
        return .rule(MatchingRuleValue(mode: pick.matchMode, pattern: pick.matchPattern))
    }

    /// Saves the changed fields of the rule of the live pick of `kind` with `instanceID`, and the pick's resulting
    /// mode and pattern to every other copy of that `instanceID` that holds other values (pklnx/dokumentum-legacy#331).
    /// - Parameters:
    ///   - mode: the mode the user picked, `nil` when untouched; `.unknown` writes nothing.
    ///   - pattern: the pattern as typed, `nil` when untouched.
    @discardableResult
    public func save(_ kind: MetadataKind, _ instanceID: UUID, mode: MatchMode? = nil, pattern: String? = nil) throws
        -> Outcome
    {
        guard let editable = try Self.editable(kind, instanceID, in: context) else { return .noMetadata }
        let (record, rows) = editable
        let mode = mode == .unknown ? nil : mode
        if let problem = MatchingRuleValidation.check(
            mode: mode ?? record.matchMode, pattern: pattern ?? record.matchPattern)
        {
            return .invalid(problem)
        }
        var changed = false
        if let mode, record.matchMode != mode {
            record.matchMode = mode
            changed = true
        }
        if let pattern, record.matchPattern != pattern {
            record.matchPattern = pattern
            changed = true
        }
        // The other copies take the pick's values, so a rule edited on one device before the other copy arrived ends
        // with this save (the conflict of pklnx/dokumentum-legacy#331).
        for row in rows where row !== record {
            if row.matchModeRaw != record.matchModeRaw {
                row.matchModeRaw = record.matchModeRaw
                changed = true
            }
            if row.matchPattern != record.matchPattern {
                row.matchPattern = record.matchPattern
                changed = true
            }
        }
        guard changed else { return .unchanged }
        do {
            try saveContext(context)
        } catch {
            context.rollback()
            throw error
        }
        return .saved
    }

    /// The pick of `instanceID` when it is unique and live (review B of pklnx/dokumentum-legacy#205, N5; pklnx/dokumentum-legacy#331): the same record matching
    /// uses. A tied group has none (`MatchingStore.picks`): matching ignores it, and which copy a fetch returns first is
    /// not stable.
    nonisolated static func live(_ kind: MetadataKind, _ instanceID: UUID, in context: ModelContext) throws
        -> (any MatchingRuleRecord)?
    {
        try editable(kind, instanceID, in: context)?.pick
    }

    /// The live unique pick of `instanceID` and every row of it, tombstones included; `nil` without a live unique
    /// pick.
    private nonisolated static func editable(_ kind: MetadataKind, _ instanceID: UUID, in context: ModelContext) throws
        -> (pick: any MatchingRuleRecord, rows: [any MatchingRuleRecord])?
    {
        let records = try records(kind, instanceID, in: context)
        guard let pick = uniquePick(records), pick.isLive else { return nil }
        return (pick, records)
    }

    /// The unique pick among `records` (one `instanceID`; `MetadataCopies.uniquePick`).
    private nonisolated static func uniquePick(_ records: [any MatchingRuleRecord]) -> (any MatchingRuleRecord)? {
        CopyOrder.uniquePick(records.map { MetadataCopies.copy($0) }).map { records[$0] }
    }

    /// Every record of `kind` with `instanceID`, tombstones and copies included.
    private nonisolated static func records(_ kind: MetadataKind, _ instanceID: UUID, in context: ModelContext) throws
        -> [any MatchingRuleRecord]
    {
        switch kind {
        case .tag:
            return try context.fetch(FetchDescriptor<Tag>(predicate: #Predicate { $0.instanceID == instanceID }))
        case .correspondent:
            return try context.fetch(
                FetchDescriptor<Correspondent>(predicate: #Predicate { $0.instanceID == instanceID }))
        case .documentType:
            return try context.fetch(
                FetchDescriptor<DocumentType>(predicate: #Predicate { $0.instanceID == instanceID }))
        }
    }
}

/// A record with a matching rule: a tag, correspondent or document type.
protocol MatchingRuleRecord: MetadataCopy {
    var matchMode: MatchMode { get set }
    var matchModeRaw: String { get set }
    var matchPattern: String { get set }
}

extension Tag: MatchingRuleRecord {}
extension Correspondent: MatchingRuleRecord {}
extension DocumentType: MatchingRuleRecord {}
