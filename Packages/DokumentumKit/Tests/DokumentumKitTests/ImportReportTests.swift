import DokumentumKit
import Foundation
import Testing

/// The notice and the document to open after a batch (PQ1, PQ3, PQ4), and the notice queue.
struct ImportReportTests {
    /// Recognisable stand-ins for the app's catalog strings.
    static let strings = ImportNoticeStrings(
        alreadyInArchive: { "ALREADY" },
        importedDuplicatesSkipped: { "IMPORTED \($0), SKIPPED" },
        partlyFailed: { "PARTLY FAILED" },
        failed: { "FAILED" },
        duplicatesHeading: { $0 == 1 ? "ONE DUPLICATE:" : "\($0) DUPLICATES:" },
        duplicateLine: { "• \($0) → “\($1)”" + ($2 ? " (TRASH)" : "") },
        failureLine: { "\($0): \($1)" },
        leftOutLine: { "\($0) LEFT OUT" },
        keptLine: { "\($0): KEPT" },
        notImportedYet: { "NOT YET" })

    let a = UUID()
    let b = UUID()
    let existing = UUID()

    @Test func everythingImportedGivesNoNotice() {
        let report = ImportReport(entries: [
            .init(fileName: "a.pdf", outcome: .imported(instanceID: a)),
            .init(fileName: "b.pdf", outcome: .imported(instanceID: b)),
        ])
        #expect(report.notice(Self.strings) == nil)
        #expect(ImportReport().notice(Self.strings) == nil)
    }

    @Test func duplicatesOnly() {
        let report = ImportReport(entries: [
            .init(fileName: "a.pdf", outcome: .duplicate(of: existing, title: "Strom", isTrashed: false))
        ])
        #expect(
            report.notice(Self.strings) == ImportNotice(title: "ALREADY", message: "ONE DUPLICATE:\n• a.pdf → “Strom”"))
    }

    @Test func importedAndDuplicatesCountThePluralAndNameTheTrash() {
        let report = ImportReport(entries: [
            .init(fileName: "a.pdf", outcome: .imported(instanceID: a)),
            .init(fileName: "x.pdf", outcome: .duplicate(of: existing, title: "Strom", isTrashed: false)),
            .init(fileName: "b.pdf", outcome: .imported(instanceID: b)),
            .init(fileName: "y.pdf", outcome: .duplicate(of: UUID(), title: "Alt", isTrashed: true)),
        ])
        #expect(
            report.notice(Self.strings)
                == ImportNotice(
                    title: "IMPORTED 2, SKIPPED",
                    message: "2 DUPLICATES:\n• x.pdf → “Strom”\n• y.pdf → “Alt” (TRASH)"))
    }

    @Test func failuresOnly() {
        let report = ImportReport(entries: [
            .init(fileName: "a.pdf", outcome: .failed(.passwordProtected)),
            .init(fileName: "b.txt", outcome: .failed(.unsupportedType)),
        ])
        #expect(
            report.notice(Self.strings)
                == ImportNotice(title: "FAILED", message: "a.pdf: passwordProtected\nb.txt: unsupportedType"))
    }

    @Test func failuresAndDuplicatesAreAPartialFailure() {
        let report = ImportReport(entries: [
            .init(fileName: "a.pdf", outcome: .failed(.unreadablePDF)),
            .init(fileName: "x.pdf", outcome: .duplicate(of: existing, title: "", isTrashed: false)),
        ])
        #expect(
            report.notice(Self.strings)
                == ImportNotice(title: "PARTLY FAILED", message: "ONE DUPLICATE:\n• x.pdf → “”\na.pdf: unreadablePDF"))
        let imported = ImportReport(entries: [
            .init(fileName: "a.pdf", outcome: .imported(instanceID: a)),
            .init(fileName: "b.pdf", outcome: .failed(.couldNotRead)),
        ])
        #expect(imported.notice(Self.strings)?.title == "PARTLY FAILED")
    }

    /// T9, Kit (#61): a `.failed(.noRoom)` entry gets the `.noRoom` failure line; a kept entry gets `keptLine`, not a
    /// failure line; a run of kept entries only has the title `notImportedYet`, and a run of one imported and one kept
    /// entry "partly failed" (Q4); with one kept entry and one `.failed(.noRoom)` entry that is not kept, `failures`
    /// holds only the second and `kept` only the first (N2). *Counter-proofs:* a kept entry rendered with
    /// `failureLine`; `notImportedYet` not used for a kept-only run; `failures` including kept entries.
    @Test func noRoomHasItsLines() {
        let failed = ImportReport(entries: [.init(fileName: "a.pdf", outcome: .failed(.noRoom))])
        #expect(failed.notice(Self.strings) == ImportNotice(title: "FAILED", message: "a.pdf: noRoom"))

        var keptOnly = ImportReport()
        keptOnly.addKept(fileName: "k.pdf")
        keptOnly.addKept(fileName: "l.pdf")
        #expect(keptOnly.notice(Self.strings) == ImportNotice(title: "NOT YET", message: "k.pdf: KEPT\nl.pdf: KEPT"))
        #expect(keptOnly.failures.isEmpty)
        #expect(keptOnly.kept == ["k.pdf", "l.pdf"])

        var mixed = ImportReport(entries: [.init(fileName: "a.pdf", outcome: .imported(instanceID: a))])
        mixed.addKept(fileName: "k.pdf")
        #expect(mixed.notice(Self.strings) == ImportNotice(title: "PARTLY FAILED", message: "k.pdf: KEPT"))

        var both = ImportReport()
        both.addKept(fileName: "k.pdf")
        both.add(fileName: "f.pdf", outcome: .failed(.noRoom))
        #expect(both.failures.map(\.fileName) == ["f.pdf"])
        #expect(both.failures.map(\.failure) == [.noRoom])
        #expect(both.kept == ["k.pdf"])
        #expect(both.notice(Self.strings) == ImportNotice(title: "FAILED", message: "f.pdf: noRoom\nk.pdf: KEPT"))
    }

    /// Photos left out of an imported document (part 3): a partial failure, their count last; a document
    /// imported whole still gives no notice.
    @Test func photosLeftOutAreAPartialFailure() {
        let leftOut = ImportReport(entries: [
            .init(fileName: "Photo 1", outcome: .imported(instanceID: a), leftOut: 2)
        ])
        #expect(leftOut.leftOut == 2)
        #expect(leftOut.notice(Self.strings) == ImportNotice(title: "PARTLY FAILED", message: "2 LEFT OUT"))
        #expect(leftOut.documentToOpen == .new(a), "the document still opens (PQ1)")
        let withDuplicate = ImportReport(entries: [
            .init(fileName: "Photo 1", outcome: .imported(instanceID: a), leftOut: 1),
            .init(fileName: "x.jpg", outcome: .duplicate(of: existing, title: "Bon", isTrashed: false)),
            .init(fileName: "b.jpg", outcome: .failed(.unreadableImage)),
        ])
        #expect(
            withDuplicate.notice(Self.strings)
                == ImportNotice(
                    title: "PARTLY FAILED",
                    message: "ONE DUPLICATE:\n• x.jpg → “Bon”\nb.jpg: unreadableImage\n1 LEFT OUT"))
        let whole = ImportReport(entries: [.init(fileName: "Photo 1", outcome: .imported(instanceID: a))])
        #expect(whole.notice(Self.strings) == nil)
    }

    @Test func theDocumentToOpen() {
        let one = ImportReport(entries: [
            .init(fileName: "a.pdf", outcome: .imported(instanceID: a)),
            .init(fileName: "x.pdf", outcome: .duplicate(of: existing, title: "", isTrashed: false)),
            .init(fileName: "f.pdf", outcome: .failed(.empty)),
        ])
        #expect(one.documentToOpen == .new(a))
        let several = ImportReport(entries: [
            .init(fileName: "a.pdf", outcome: .imported(instanceID: a)),
            .init(fileName: "b.pdf", outcome: .imported(instanceID: b)),
        ])
        #expect(several.documentToOpen == nil)
        let duplicate = ImportReport(entries: [
            .init(fileName: "x.pdf", outcome: .duplicate(of: existing, title: "", isTrashed: true)),
            .init(fileName: "f.pdf", outcome: .failed(.empty)),
        ])
        #expect(duplicate.documentToOpen == .existing(existing))
        let twoDuplicates = ImportReport(entries: [
            .init(fileName: "x.pdf", outcome: .duplicate(of: existing, title: "", isTrashed: false)),
            .init(fileName: "y.pdf", outcome: .duplicate(of: a, title: "", isTrashed: false)),
        ])
        #expect(twoDuplicates.documentToOpen == nil)
        #expect(ImportReport(entries: [.init(fileName: "f.pdf", outcome: .failed(.empty))]).documentToOpen == nil)
    }

    @Test func aNoticeWaitsWhileAnotherIsShown() {
        let first = ImportNotice(title: "1", message: "")
        let second = ImportNotice(title: "2", message: "")
        var queue = ImportNoticeQueue()
        queue.add(nil)
        #expect(queue.shown == nil)
        queue.add(first)
        queue.add(second)
        queue.add(second)
        #expect(queue.shown == first)
        #expect(queue.waiting == [second])
        let replaced = queue.showNext()
        #expect(!replaced, "nothing replaces the shown notice")
        queue.dismissShown()
        #expect(queue.shown == nil)
        let next = queue.showNext()
        #expect(next)
        #expect(queue.shown == second)
        #expect(queue.waiting.isEmpty)
        queue.dismissShown()
        let none = queue.showNext()
        #expect(!none)
    }
}
