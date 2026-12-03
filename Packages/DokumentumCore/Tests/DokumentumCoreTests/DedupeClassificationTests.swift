import DokumentumKit
import Foundation
import Testing

@testable import DokumentumCore

/// The dedupe's rule for every field of a document row (#32, part 2, pklnx/dokumentum-legacy#336, B10), next to `RowStateTests`. Every field
/// of `RowState.DocumentRow` is exactly one of: order key, must be equal, equal or default, subset, trash, processing,
/// processing result, or ignored with a stated reason (`DedupeFieldRules.documentRow`, Kit). A field added to the
/// row later fails this test until it is classified, so a decision about what a copy holds cannot silently miss it.
/// It reads `RowState.DocumentRow`, which is Core, so this one test does not run on Linux; the rest of the dedupe's
/// tests are in Kit.
struct DedupeClassificationTests {
    private struct CaptureKindMismatch: Error {}

    /// The field names of a real row, read through `RowState.capture`.
    private static func fieldsOfDocumentRow() throws -> Set<String> {
        guard case .document(let row) = RowState.capture(Document(title: "Probe")) else { throw CaptureKindMismatch() }
        return Set(Mirror(reflecting: row).children.compactMap(\.label))
    }

    @Test func everyFieldOfADocumentRowHasExactlyOneRule() throws {
        let fields = try Self.fieldsOfDocumentRow()
        let classified = Set(DedupeFieldRules.documentRow.keys)
        #expect(fields.subtracting(classified).isEmpty, "unclassified: \(fields.subtracting(classified).sorted())")
        #expect(classified.subtracting(fields).isEmpty, "no such field: \(classified.subtracting(fields).sorted())")
        // The table is a dictionary, so a field has one entry; and a decision's field says which property carries it.
        for (field, entry) in DedupeFieldRules.documentRow {
            if case .ignored(let reason) = entry.rule {
                #expect(!reason.isEmpty, "\(field)")
            } else {
                #expect(!entry.snapshot.isEmpty, "\(field)")
            }
        }
    }
}
