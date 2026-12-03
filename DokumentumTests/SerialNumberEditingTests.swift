import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// Archive serial numbers in the library (pklnx/dokumentum-legacy#14, part 3; plan §5, Revision 1 R1.5, Q8), on an in-memory store with the
/// sample documents (the account statement has ASN 1, the car insurance ASN 2, the Golf inspection and the water bill
/// both ASN 3): the info panel's number field reads digits with leading zeros and an "ASN" prefix, says why a number is
/// refused (in use, reserved, out of range), shows a collision until one of the two gets the next number, and the row
/// reads "ASN 3". A commit that changes nothing shows the stored label again (review N1 of pklnx/dokumentum-legacy#259).
@MainActor
struct SerialNumberEditingTests {
    private static let electricityBill = FixtureCatalog.documentID(1)
    private static let waterBill = FixtureCatalog.documentID(3)
    private static let carInsurance = FixtureCatalog.documentID(7)
    private static let golfInspection = FixtureCatalog.documentID(8)

    private func makeModel() throws -> (LibraryModel, ModelContainer) {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        let model = LibraryModel(source: StoreLibrarySource(container: container))
        model.selection = .all
        return (model, container)
    }

    private func number(of instanceID: UUID, in model: LibraryModel) -> Int? {
        model.snapshot.documents.first { $0.instanceID == instanceID }?.serialNumber?.value
    }

    /// The number field's draft for `instanceID`, as the info panel starts it, with `text` typed.
    private func typed(_ text: String, for instanceID: UUID, in model: LibraryModel) -> TitleDraft {
        var draft = TitleDraft()
        let stored = model.snapshot.documents.first { $0.instanceID == instanceID }?.serialNumber
        draft.show(instanceID, title: LibraryModel.serialNumberText(stored))
        draft.text = text
        return draft
    }

    @Test func assignNextNumberGivesTheHighestPlusOne() throws {
        let (model, _) = try makeModel()
        #expect(model.assignNextSerialNumber(to: Self.electricityBill) == .saved)
        #expect(number(of: Self.electricityBill, in: model) == 4)
        #expect(LibraryModel.serialNumberText(SerialNumber(4)) == String(localized: "ASN \(String(4))"))
        #expect(model.serialNumberMessage(for: Self.electricityBill) == nil)
        #expect(model.removeSerialNumber(of: Self.electricityBill) == .saved)
        #expect(number(of: Self.electricityBill, in: model) == nil)
    }

    /// Digits, leading zeros and the "ASN" prefix are read; an empty field removes the number.
    @Test func theFieldReadsTheNumbersForms() throws {
        let (model, _) = try makeModel()
        var draft = typed("ASN 0042", for: Self.electricityBill, in: model)
        model.commitSerialNumber(&draft)
        #expect(number(of: Self.electricityBill, in: model) == 42)
        #expect(draft.text == "ASN 0042", "a saved draft is kept as typed until the library reads the number")
        draft.titleChanged(to: LibraryModel.serialNumberText(SerialNumber(42)))
        draft.text = " 0043 "
        model.commitSerialNumber(&draft)
        #expect(number(of: Self.electricityBill, in: model) == 43)
        draft = typed("", for: Self.electricityBill, in: model)
        model.commitSerialNumber(&draft)
        #expect(number(of: Self.electricityBill, in: model) == nil)
        #expect(model.serialNumberMessage(for: Self.electricityBill) == nil)
    }

    /// Another document's number is refused and that document named; the field shows the stored number again.
    @Test func aNumberInUseIsRefusedWithTheOtherTitle() throws {
        let (model, _) = try makeModel()
        model.selectedDocumentID = Self.electricityBill
        var draft = typed("2", for: Self.electricityBill, in: model)
        model.commitSerialNumber(&draft)
        #expect(number(of: Self.electricityBill, in: model) == nil)
        #expect(
            model.serialNumberMessage(for: Self.electricityBill)
                == .inUse(try #require(SerialNumber(2)), title: "Car insurance"))
        #expect(draft.text == "")
        #expect(draft.commit() == nil, "a refused draft is not saved again")
        // Another document ends the line.
        model.selectedDocumentID = Self.carInsurance
        #expect(model.serialNumberMessage(for: Self.electricityBill) == nil)
    }

    /// A commit that changes nothing — the stored number typed with leading zeros or without the "ASN" prefix
    /// (`.unchanged`) — shows the stored label again (review N1 of pklnx/dokumentum-legacy#259: the field kept "0002" until another
    /// document was selected), and no line says why: nothing was refused.
    @Test func anUnchangedCommitShowsTheStoredLabelAgain() throws {
        let (model, _) = try makeModel()
        let stored = LibraryModel.serialNumberText(SerialNumber(2))
        for text in ["0002", "2"] {
            var draft = typed(text, for: Self.carInsurance, in: model)
            model.commitSerialNumber(&draft)
            #expect(number(of: Self.carInsurance, in: model) == 2, "\(text)")
            #expect(draft.text == stored, "\(text): the field kept \(draft.text)")
            #expect(draft.commit() == nil, "\(text): the draft counts as saved from the stored number")
            #expect(model.serialNumberMessage(for: Self.carInsurance) == nil, "\(text)")
        }
    }

    /// Out of the range, or not a number: "Enter a number from 1 to 999999." (the screen shows the bound without
    /// grouping); nothing is saved.
    @Test func outOfRangeOrNotANumberIsRefused() throws {
        let (model, _) = try makeModel()
        for text in ["1000000", "0", "42a", "4 2", "-3"] {
            var draft = typed(text, for: Self.carInsurance, in: model)
            model.commitSerialNumber(&draft)
            #expect(model.serialNumberMessage(for: Self.carInsurance) == .invalid, "\(text)")
            #expect(draft.text == LibraryModel.serialNumberText(SerialNumber(2)), "\(text)")
        }
        #expect(number(of: Self.carInsurance, in: model) == 2)
    }

    /// A document whose time in the Trash has run out keeps its number reserved and is never named (Q8, T11).
    @Test func anExpiredHoldersNumberIsReserved() throws {
        let (model, container) = try makeModel()
        let other = ModelContext(container)
        let expired = Document(title: "Abgelaufen", createdAt: .now)
        expired.archiveSerialNumber = 9
        expired.deletedAt = Date.now.addingTimeInterval(-40 * 86_400)
        other.insert(expired)
        try other.save()
        model.reload()
        #expect(!model.snapshot.documents.contains { $0.instanceID == expired.instanceID })
        var draft = typed("9", for: Self.electricityBill, in: model)
        model.commitSerialNumber(&draft)
        #expect(model.serialNumberMessage(for: Self.electricityBill) == .reserved(try #require(SerialNumber(9))))
        #expect(number(of: Self.electricityBill, in: model) == nil)
        #expect(model.assignNextSerialNumber(to: Self.electricityBill) == .saved)
        #expect(number(of: Self.electricityBill, in: model) == 10)
    }

    /// The water bill and the Golf inspection share ASN 3: each names the other. "Assign Next Number" on one is the fix,
    /// and nothing else renumbers them.
    @Test func aCollisionShowsUntilOneGetsTheNextNumber() throws {
        let (model, _) = try makeModel()
        #expect(model.serialNumberCollision(of: Self.waterBill)?.instanceID == Self.golfInspection)
        #expect(model.serialNumberCollision(of: Self.golfInspection)?.instanceID == Self.waterBill)
        #expect(model.serialNumberCollision(of: Self.carInsurance) == nil)
        model.reload()
        #expect(number(of: Self.waterBill, in: model) == 3)
        #expect(number(of: Self.golfInspection, in: model) == 3)

        #expect(model.assignNextSerialNumber(to: Self.waterBill) == .saved)
        #expect(number(of: Self.waterBill, in: model) == 4)
        #expect(model.serialNumberCollision(of: Self.waterBill) == nil)
        #expect(model.serialNumberCollision(of: Self.golfInspection) == nil)
    }

    /// The row reads the number after the date: "…, ASN 3, …".
    @Test func theRowSentenceReadsTheNumber() throws {
        let (model, _) = try makeModel()
        let water = try #require(model.snapshot.documents.first { $0.instanceID == Self.waterBill })
        let label = water.accessibilityLabel(
            displayTitle: water.title, tagPaths: [], strings: DocumentRow.accessibilityStrings)
        let asn = String(localized: "ASN \(String(3))")
        #expect(label.contains(", \(asn), "), "\(label)")
        let bill = try #require(model.snapshot.documents.first { $0.instanceID == Self.electricityBill })
        let billLabel = bill.accessibilityLabel(
            displayTitle: bill.title, tagPaths: [], strings: DocumentRow.accessibilityStrings)
        #expect(billLabel.hasSuffix(", " + String(localized: "favorite")), "\(billLabel)")
        #expect(!billLabel.contains("ASN"))
    }
}
