import DokumentumKit
import Foundation
import Testing

/// `DedupeFieldRules` (#281, part 2, B10) against `DedupeSnapshot`. The table's other half, against
/// `RowState.DocumentRow`, is `DedupeClassificationTests` in `DokumentumCoreTests`.
struct DedupeFieldRulesTests {
    private static func labels<T>(of value: T) -> Set<String> {
        Set(Mirror(reflecting: value).children.compactMap(\.label))
    }

    /// Every property of the snapshot is carried by a field of the table (or is the opaque key), and every property the
    /// table names exists, so a field cannot be added to the snapshot without a rule.
    @Test func everyPropertyOfTheSnapshotHasARule() {
        let properties = Self.labels(of: DedupeFixture.row(1, token: 1))
        let named = Set(DedupeFieldRules.documentRow.values.flatMap(\.snapshot))
        #expect(properties == named.union(DedupeFieldRules.snapshotOnly))
        #expect(named.isDisjoint(with: DedupeFieldRules.snapshotOnly))
    }

    /// An ignored field says why, and the reason is not empty.
    @Test func everyIgnoredFieldNamesItsReason() {
        for (field, entry) in DedupeFieldRules.documentRow {
            if case .ignored(let reason) = entry.rule { #expect(!reason.isEmpty, "\(field)") }
        }
    }

    /// `modifiedAt` is read, to defer only; `createdAt` is not read.
    @Test func modifiedAtIsReadOnlyToDefer() {
        #expect(DedupeFieldRules.documentRow["modifiedAt"]?.rule == .readOrder)
        if case .ignored? = DedupeFieldRules.documentRow["createdAt"]?.rule {
        } else {
            Issue.record("createdAt is read")
        }
    }

    /// A field a decision reads is carried by a snapshot property; an ignored one may be carried or not.
    @Test func everyDecidingFieldIsCarried() {
        for (field, entry) in DedupeFieldRules.documentRow {
            if case .ignored = entry.rule { continue }
            #expect(!entry.snapshot.isEmpty, "\(field)")
        }
    }
}
