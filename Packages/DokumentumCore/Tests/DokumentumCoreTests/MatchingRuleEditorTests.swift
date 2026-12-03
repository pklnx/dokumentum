import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The model side of the rule sheet (plan of pklnx/dokumentum-legacy#10, §8): only changed fields, live records only, `unknown` kept, a
/// failed save rolled back, invalid values refused.
@MainActor
struct MatchingRuleEditorTests {
    struct SaveFailed: Error {}

    /// A draft older than the store: another context changed the mode after the sheet opened; saving only the
    /// pattern keeps that mode (counter-proof: write both fields).
    @Test(arguments: MetadataKind.allCases)
    func onlyTheChangedFieldsAreWritten(kind: MetadataKind) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertRule(kind, "Stadtwerke", .any, "Stadtwerke")
        let draft = try StoreLibrarySource.matchingRule(of: kind, id, in: ModelContext(store.container))
        #expect(draft == MatchingRuleValue(mode: .any, pattern: "Stadtwerke"))
        try store.setRule(kind, id, .all, "Stadtwerke")
        let editor = MatchingRuleEditor(context: ModelContext(store.container))

        #expect(try editor.save(kind, id, pattern: "Stadtwerke Musterstadt") == .saved)

        #expect(try store.rawRule(kind, id)! == ("all", "Stadtwerke Musterstadt"))
        #expect(try editor.save(kind, id, mode: .all, pattern: "Stadtwerke Musterstadt") == .unchanged)
    }

    @Test func aTombstoneOrAGoneRecordIsNotEdited() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let keeper = try store.insertMetadata(.correspondent, "Stadtwerke")
        let tombstone = try store.insertRule(.correspondent, "Stadtwerke alt", .any, "x", mergedInto: keeper)
        let editor = MatchingRuleEditor(context: ModelContext(store.container))

        #expect(try editor.save(.correspondent, tombstone, pattern: "y") == .noMetadata)
        #expect(try editor.save(.tag, UUID(), mode: .any, pattern: "y") == .noMetadata)
        #expect(try editor.rule(of: .correspondent, tombstone) == nil)
        #expect(try store.rawRule(.correspondent, tombstone)! == ("any", "x"))
    }

    @Test func aFailedSaveIsRolledBack() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertRule(.tag, "Strom", .any, "Strom")
        let context = ModelContext(store.container)
        let editor = MatchingRuleEditor(context: context, save: { _ in throw SaveFailed() })

        #expect(throws: SaveFailed.self) { try editor.save(.tag, id, mode: .regex, pattern: "Strom\\s+\\d+") }

        #expect(!context.hasChanges, "nothing stays pending for a later save")
        #expect(try editor.rule(of: .tag, id) == MatchingRuleValue(mode: .any, pattern: "Strom"))
        #expect(try store.rawRule(.tag, id)! == ("any", "Strom"))
    }

    /// A newer build's mode is kept unless the user picks one.
    @Test func anUnknownModeIsKeptUnlessAModeIsChosen() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertRule(.documentType, "Rechnung", .any, "Rechnung")
        try store.setRawMode(.documentType, id, "fuzzy")
        let editor = MatchingRuleEditor(context: ModelContext(store.container))
        #expect(try editor.rule(of: .documentType, id)?.mode == .unknown)

        #expect(try editor.save(.documentType, id, mode: .unknown, pattern: "Rechnungen") == .saved)
        #expect(try store.rawRule(.documentType, id)! == ("fuzzy", "Rechnungen"))

        #expect(try editor.save(.documentType, id, mode: .exact) == .saved)
        #expect(try store.rawRule(.documentType, id)! == ("exact", "Rechnungen"))
    }

    /// T8: what the sheet would not allow is refused here too, on the values the record would hold.
    @Test func invalidValuesAreRefused() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertRule(.tag, "Strom", .any, "(Strom")
        let editor = MatchingRuleEditor(context: ModelContext(store.container))

        #expect(try editor.save(.tag, id, mode: .regex) == .invalid(.invalidRegularExpression))
        let long = String(repeating: "a", count: MatchingLimits.patternLength + 1)
        #expect(try editor.save(.tag, id, pattern: long) == .invalid(.tooLong))
        #expect(try store.rawRule(.tag, id)! == ("any", "(Strom"))
        #expect(try editor.save(.tag, id, mode: MatchMode.none) == .saved, "no rule: the pattern is not checked")
    }

    /// Review A of pklnx/dokumentum-legacy#205, N6: tied copies sharing an `instanceID` (no unique pick) are not edited, as matching never
    /// uses them (counter-proof: edit the first live copy).
    @Test func tiedCopiesAreNotEdited() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insertCopiedCorrespondent(tombstoneFirst: false, tokens: .tied)
        let editor = MatchingRuleEditor(context: ModelContext(store.container))

        #expect(try editor.rule(of: .correspondent, id) == nil)
        #expect(try editor.save(.correspondent, id, pattern: "Telekom") == .noMetadata)
        #expect(try store.rawRules(.correspondent, id) == [RawRule("any", "Stadtwerke"), RawRule("any", "Stadtwerke")])
    }

    /// pklnx/dokumentum-legacy#200: the sheet tells tied copies from a gone record and from a record it edits (counter-proof: tied copies
    /// read as gone, as `rule(of:)` gives `nil` for both).
    @Test(arguments: [false, true])
    func theStateTellsCopiesFromAGoneRecord(tombstoneFirst: Bool) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let copied = try store.insertCopiedCorrespondent(tombstoneFirst: tombstoneFirst, tokens: .tied)
        let keeper = try store.insertMetadata(.correspondent, "Telekom")
        let tombstone = try store.insertRule(.correspondent, "Telekom alt", .any, "x", mergedInto: keeper)
        let ruled = try store.insertRule(.tag, "Strom", .regex, "Strom\\s+\\d+")
        let editor = MatchingRuleEditor(context: ModelContext(store.container))

        #expect(try editor.state(of: .correspondent, copied) == .copies)
        #expect(try editor.state(of: .correspondent, tombstone) == .gone)
        #expect(try editor.state(of: .tag, UUID()) == .gone)
        #expect(try editor.state(of: .tag, ruled) == .rule(MatchingRuleValue(mode: .regex, pattern: "Strom\\s+\\d+")))
        #expect(try editor.state(of: .correspondent, keeper) == .rule(MatchingRuleValue(mode: .none, pattern: "")))
    }

    // MARK: Copies with a pick (pklnx/dokumentum-legacy#331, test 6)

    /// Two live copies whose rules differ (the pick's or the hidden copy's edited before the other arrived), in both
    /// insertion orders: the sheet shows the pick's rule, and a save writes the new rule to both copies, which then
    /// agree; a second save of the same values writes nothing (counter-proofs: writing only the pick leaves the hidden
    /// copy's rule old and fails on that copy; the old `records.count == 1` check gives `.copies` and refuses).
    @Test(arguments: CopyTokens.picked)
    func copiesWithAPickShowThePicksRuleAndSaveEveryCopy(tokens: CopyTokens) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let copies = try store.insertCopies(.correspondent, "Stadtwerke", rule: (.any, "Stadtwerke"), tokens: tokens)
        let (pick, hidden) = ProcessingStore.pickAndHidden(copies, tokens)
        try store.setRowRule(.correspondent, row: hidden, .exact, "Stadtwerke alt")
        let editor = MatchingRuleEditor(context: ModelContext(store.container))

        let shown = MatchingRuleValue(mode: .any, pattern: "Stadtwerke")
        #expect(try editor.state(of: .correspondent, copies.instanceID) == .rule(shown))
        #expect(try editor.rule(of: .correspondent, copies.instanceID) == shown)
        #expect(try editor.save(.correspondent, copies.instanceID, pattern: "Stadtwerke Musterstadt") == .saved)

        #expect(try store.rowRule(.correspondent, row: pick) == RawRule("any", "Stadtwerke Musterstadt"))
        #expect(
            try store.rowRule(.correspondent, row: hidden) == RawRule("any", "Stadtwerke Musterstadt"), "every copy")
        #expect(try editor.save(.correspondent, copies.instanceID, pattern: "Stadtwerke Musterstadt") == .unchanged)
    }

    /// N2 of the plan review of pklnx/dokumentum-legacy#331: the pick is a merge's tombstone next to a live hidden copy with a rule, in both
    /// insertion orders: the sheet says `.gone`, and a save returns `.noMetadata` and writes nothing (counter-proof:
    /// today's "any live row" check gives `.rule` for the tombstone pick).
    @Test(arguments: CopyTokens.picked)
    func aTombstonePickIsGoneAndRefused(tokens: CopyTokens) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let keeper = try store.insertMetadata(.correspondent, "Woanders")
        let copies = try store.insertCopies(.correspondent, "Stadtwerke", rule: (.any, "Stadtwerke"), tokens: tokens)
        let (pick, hidden) = ProcessingStore.pickAndHidden(copies, tokens)
        try store.mergeCopy(.correspondent, row: pick, into: keeper)
        let editor = MatchingRuleEditor(context: ModelContext(store.container))

        #expect(try editor.state(of: .correspondent, copies.instanceID) == .gone)
        #expect(try editor.rule(of: .correspondent, copies.instanceID) == nil)
        #expect(try editor.save(.correspondent, copies.instanceID, pattern: "Telekom") == .noMetadata)
        #expect(try store.rowRule(.correspondent, row: hidden) == RawRule("any", "Stadtwerke"))
        #expect(try store.rowRule(.correspondent, row: pick) == RawRule("any", "Stadtwerke"))
    }
}
