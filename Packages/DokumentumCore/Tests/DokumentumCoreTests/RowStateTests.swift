import CoreData
import DokumentumKit
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// `RowState` (`Store/RowStates.swift`) holds every field a save can write, so the check before a background
/// writer's save compares whole rows (`RepairRun`, `ProcessingQueue`). A field added to a model later must be added
/// there or named in `RowState.excluded`, or this fails.
struct RowStateTests {
    private static let sample = UUID()

    /// The field names of the row type that holds `entity`.
    private static func captured(_ entity: String) -> Set<String> {
        let date = Date()
        func labels(_ value: Any) -> Set<String> { Set(Mirror(reflecting: value).children.compactMap(\.label)) }
        let blob = labels(
            RowState.BlobRow(id: sample, instanceID: sample, createdAt: date, documentID: nil, document: nil))
        switch entity {
        case "Document":
            return labels(
                RowState.DocumentRow(
                    id: sample, instanceID: sample, title: "", createdAt: date, modifiedAt: date, documentDate: date,
                    isInbox: true, pageCount: 0, fileSize: 0, textSourceRaw: "", processingStateRaw: "",
                    processingDeviceID: "", contentHash: "", originalFileName: "", sourceRaw: "", deadlineDay: "",
                    deadlineLabel: "", deadlineDismissedDay: "", notes: "", isFavorite: false, archiveSerialNumber: 0,
                    tiebreaker: nil, tags: []))
        case "Tag":
            return labels(
                RowState.TagRow(
                    id: sample, instanceID: sample, name: "", colorHex: "", createdAt: date, matchModeRaw: "",
                    matchPattern: "", tiebreaker: nil))
        case "Correspondent", "DocumentType":
            return labels(
                RowState.MetadataRow(
                    id: sample, instanceID: sample, name: "", createdAt: date, matchModeRaw: "", matchPattern: "",
                    tiebreaker: nil))
        case "DocumentText":
            return blob
        case "SavedView":
            // No row type: `RowState.excluded` names all of its fields.
            return []
        default:
            return blob.subtracting(["extractedText"])
        }
    }

    /// Checked against the current schema (`DokumentumMigrationPlan.current`), so a new version's fields are
    /// checked without an edit here.
    @Test func everyFieldOfEveryEntityIsCapturedOrExcluded() throws {
        let model = try #require(
            NSManagedObjectModel.makeManagedObjectModel(for: DokumentumMigrationPlan.current.models))
        #expect(Set(model.entities.compactMap(\.name)) == Set(RowState.excluded.keys))
        for entity in model.entities {
            let name = try #require(entity.name)
            let fields = Set(entity.attributesByName.keys).union(entity.relationshipsByName.keys)
            let excluded = RowState.excluded[name] ?? []
            #expect(Self.captured(name).union(excluded) == fields, "\(name)")
            #expect(Self.captured(name).isDisjoint(with: excluded), "\(name)")
        }
    }

    /// The rule fields (pklnx/dokumentum-legacy#10) are captured with their values, so a rule edited in a background writer's window shows
    /// as a changed row: for a tag, a correspondent and a document type, the captured row holds the record's mode
    /// and pattern, and changing either changes the row.
    @Test func theRuleFieldsAreCapturedWithTheirValues() throws {
        let tag = DokumentumCore.Tag(name: "Strom")
        (tag.matchModeRaw, tag.matchPattern) = ("any", "Strom Stadtwerke")
        let correspondent = Correspondent(name: "Stadtwerke")
        (correspondent.matchModeRaw, correspondent.matchPattern) = ("exact", "Stadtwerke Musterstadt")
        let type = DocumentType(name: "Rechnung")
        (type.matchModeRaw, type.matchPattern) = ("regex", #"IBAN\s*DE\d{20}"#)

        func tagRule() throws -> [String] {
            guard case .tag(let row) = RowState.capture(tag) else { throw CaptureKindMismatch() }
            return [row.matchModeRaw, row.matchPattern]
        }
        func metadataRule(_ state: RowState) throws -> [String] {
            guard case .metadata(let row) = state else { throw CaptureKindMismatch() }
            return [row.matchModeRaw, row.matchPattern]
        }
        #expect(try tagRule() == ["any", "Strom Stadtwerke"])
        #expect(try metadataRule(RowState.capture(correspondent)) == ["exact", "Stadtwerke Musterstadt"])
        #expect(try metadataRule(RowState.capture(type)) == ["regex", #"IBAN\s*DE\d{20}"#])

        // An edit of either field changes the captured row.
        let tagBefore = RowState.capture(tag)
        tag.matchPattern = "Strom"
        #expect(RowState.capture(tag) != tagBefore)
        tag.matchModeRaw = "all"
        #expect(try tagRule() == ["all", "Strom"])
        let correspondentBefore = RowState.capture(correspondent)
        correspondent.matchPattern = "Stadtwerke"
        #expect(RowState.capture(correspondent) != correspondentBefore)
        let typeBefore = RowState.capture(type)
        type.matchModeRaw = ""
        #expect(RowState.capture(type) != typeBefore)
        #expect(try metadataRule(RowState.capture(type)) == ["", #"IBAN\s*DE\d{20}"#])
    }

    /// The copy-order token (pklnx/dokumentum-legacy#335, V5) is captured with its value for a document, a tag, a correspondent and a
    /// document type, so a whole-row save backs off when another context changed the row's token; each token alone
    /// changes its row.
    @Test func theTiebreakerIsCapturedWithItsValue() throws {
        let document = Document(title: "Mietvertrag")
        let tag = DokumentumCore.Tag(name: "Strom")
        let correspondent = Correspondent(name: "Stadtwerke")
        let type = DocumentType(name: "Rechnung")
        let token = UUID()

        guard case .document(let documentRow) = RowState.capture(document),
            case .tag(let tagRow) = RowState.capture(tag),
            case .metadata(let correspondentRow) = RowState.capture(correspondent),
            case .metadata(let typeRow) = RowState.capture(type)
        else { throw CaptureKindMismatch() }
        #expect(documentRow.tiebreaker == document.tiebreaker)
        #expect(tagRow.tiebreaker == tag.tiebreaker)
        #expect(correspondentRow.tiebreaker == correspondent.tiebreaker)
        #expect(typeRow.tiebreaker == type.tiebreaker)
        #expect(
            [documentRow.tiebreaker, tagRow.tiebreaker, correspondentRow.tiebreaker, typeRow.tiebreaker].allSatisfy {
                $0 != nil
            })

        let documentBefore = RowState.capture(document)
        document.tiebreaker = token
        #expect(RowState.capture(document) != documentBefore)
        let tagBefore = RowState.capture(tag)
        tag.tiebreaker = token
        #expect(RowState.capture(tag) != tagBefore)
        let correspondentBefore = RowState.capture(correspondent)
        correspondent.tiebreaker = token
        #expect(RowState.capture(correspondent) != correspondentBefore)
        let typeBefore = RowState.capture(type)
        type.tiebreaker = nil
        #expect(RowState.capture(type) != typeBefore)
    }

    /// The deadline fields (pklnx/dokumentum-legacy#12, part 1) are captured with their values, so a deadline set, moved, labelled, done or
    /// dismissed in a background writer's window shows as a changed row and the writer's whole-row save backs off
    /// instead of writing the old deadline back. Each field is changed alone, and each change alone changes the row.
    @Test func theDeadlineFieldsAreCapturedWithTheirValues() throws {
        let document = Document(title: "Wasserrechnung")
        let setAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let doneAt = Date(timeIntervalSinceReferenceDate: 800_086_400)
        (document.deadlineDay, document.deadlineLabel) = ("2026-11-27T14:00", "Pay")
        (document.deadlineSetAt, document.deadlineDoneAt) = (setAt, doneAt)
        document.deadlineDismissedDay = "2026-12-15"

        func row() throws -> RowState.DocumentRow {
            guard case .document(let row) = RowState.capture(document) else { throw CaptureKindMismatch() }
            return row
        }
        let captured = try row()
        #expect(captured.deadlineDay == "2026-11-27T14:00")
        #expect(captured.deadlineLabel == "Pay")
        #expect(captured.deadlineSetAt == setAt)
        #expect(captured.deadlineDoneAt == doneAt)
        #expect(captured.deadlineDismissedDay == "2026-12-15")

        let edits: [(String, (Document) -> Void)] = [
            ("deadlineDay", { $0.deadlineDay = "2026-12-04" }),
            ("deadlineLabel", { $0.deadlineLabel = "Kündigen" }),
            ("deadlineSetAt", { $0.deadlineSetAt = setAt.addingTimeInterval(60) }),
            ("deadlineDoneAt", { $0.deadlineDoneAt = nil }),
            ("deadlineDismissedDay", { $0.deadlineDismissedDay = "2026-12-31" }),
        ]
        for (name, edit) in edits {
            let before = RowState.capture(document)
            edit(document)
            #expect(RowState.capture(document) != before, "\(name)")
        }
        let edited = try row()
        #expect(
            [edited.deadlineDay, edited.deadlineLabel, edited.deadlineDismissedDay]
                == ["2026-12-04", "Kündigen", "2026-12-31"])
        #expect(edited.deadlineSetAt == setAt.addingTimeInterval(60))
        #expect(edited.deadlineDoneAt == nil)
    }

    /// The notes, the favorite flag and the archive serial number (pklnx/dokumentum-legacy#14, part 1) are captured with their values, so an
    /// edit of one of them in a background writer's window shows as a changed row and the writer's whole-row save backs
    /// off instead of writing the old value back. Each field is changed alone, and each change alone changes the row.
    @Test func theNoteFavoriteAndSerialNumberAreCapturedWithTheirValues() throws {
        let document = Document(title: "Mietvertrag")
        document.notes = "Kaution: **1.200 €**"
        document.isFavorite = true
        document.archiveSerialNumber = 42
        // `isInbox` differs from `isFavorite`, so a capture that swaps the two fails here.
        document.isInbox = false

        func row() throws -> RowState.DocumentRow {
            guard case .document(let row) = RowState.capture(document) else { throw CaptureKindMismatch() }
            return row
        }
        let captured = try row()
        #expect(captured.notes == "Kaution: **1.200 €**")
        #expect(captured.isFavorite)
        #expect(!captured.isInbox)
        #expect(captured.archiveSerialNumber == 42)

        let edits: [(String, (Document) -> Void)] = [
            ("notes", { $0.notes = "Kaution: 1.300 €" }),
            ("isFavorite", { $0.isFavorite = false }),
            ("archiveSerialNumber", { $0.archiveSerialNumber = 43 }),
            ("notes cleared", { $0.notes = "" }),
            ("archiveSerialNumber cleared", { $0.archiveSerialNumber = 0 }),
        ]
        for (name, edit) in edits {
            let before = RowState.capture(document)
            edit(document)
            #expect(RowState.capture(document) != before, "\(name)")
        }
        let edited = try row()
        #expect(edited.notes == "" && !edited.isFavorite && edited.archiveSerialNumber == 0)
        #expect(!edited.isInbox)
    }

    private struct CaptureKindMismatch: Error {}
}
