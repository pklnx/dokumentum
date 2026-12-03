import DokumentumKit
import Foundation
import Testing

@testable import DokumentumCore

/// Whole milliseconds at the source (pklnx/dokumentum-legacy#339, part 1b-W of #32; test 14): `Document.init` gives `createdAt`,
/// `modifiedAt` and `documentDate` one whole-millisecond value, `touch` writes whole milliseconds, and a new document
/// stays "never edited" under any transfer of the mirroring. Plain objects, no store: the properties are read back
/// through the readings a transfer can apply.
struct WholeMillisecondTests {
    /// How a device can read a date back from the mirroring. The truncated readings cut the reference-date value (what
    /// `Date` stores, where a plain whole-millisecond date fails for about a quarter of all dates) or the 1970 value
    /// (where it cannot fail).
    enum Reading: CaseIterable {
        case nearest, truncatedReferenceValue, truncatedUnixValue

        func apply(_ date: Date) -> Date {
            switch self {
            case .nearest:
                Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate * 1_000).rounded() / 1_000)
            case .truncatedReferenceValue:
                Date(
                    timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate * 1_000).rounded(.down)
                        / 1_000)
            case .truncatedUnixValue:
                Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded(.down) / 1_000)
            }
        }
    }

    /// Seeded sub-millisecond dates, half a millisecond or more among them.
    static let dates: [Date] = {
        var generator = SeededGenerator(seed: 339)
        return (0..<3_000).map { _ in
            Date(timeIntervalSince1970: 1_700_000_000 + Double.random(in: 0..<100_000_000, using: &generator))
        }
    }()

    /// A document read back: its three dates through `reading`.
    static func read(_ document: Document, _ reading: Reading) -> Document {
        let read = Document(title: document.title)
        read.createdAt = reading.apply(document.createdAt)
        read.modifiedAt = reading.apply(document.modifiedAt)
        read.documentDate = reading.apply(document.documentDate)
        return read
    }

    @Test func initGivesTheThreeDatesOneWholeMillisecondValue() {
        for date in Self.dates.prefix(500) {
            let document = Document(title: "A", createdAt: date)
            #expect(document.modifiedAt == document.createdAt && document.documentDate == document.createdAt)
            #expect(document.createdAt == CopyDates.wholeMilliseconds(date))
            let milliseconds = document.createdAt.timeIntervalSince1970 * 1_000
            #expect(abs(milliseconds - milliseconds.rounded()) < 0.001)
            // Stable: a document made from its own date changes nothing.
            #expect(Document(createdAt: document.createdAt).createdAt == document.createdAt)
        }
    }

    @Test func touchWritesWholeMillisecondsAndIsStable() {
        let document = Document(title: "A", createdAt: Self.dates[0])
        for date in Self.dates.prefix(500) {
            document.touch(date)
            let milliseconds = document.modifiedAt.timeIntervalSince1970 * 1_000
            #expect(abs(milliseconds - milliseconds.rounded()) < 0.001)
            let written = document.modifiedAt
            document.touch(written)
            #expect(document.modifiedAt == written, "writing it again changes nothing")
        }
    }

    /// A new document reads as never edited on every device, whatever the transfer does to its dates; one touched later
    /// does not (B1 of the delta plan review). *Counter-proof:* an `init` that rounds `modifiedAt` alone (A1's plain
    /// whole-millisecond compare) fails the nearest reading for a date whose fraction is half a millisecond or more.
    @Test func aNewDocumentStaysNeverEditedUnderAnyReading() {
        for date in Self.dates {
            let document = Document(title: "A", createdAt: date)
            for reading in Reading.allCases {
                let read = Self.read(document, reading)
                let fields = ClassificationFields(
                    title: "A", createdAt: read.createdAt, modifiedAt: read.modifiedAt,
                    documentDate: read.documentDate, hasCorrespondent: false, hasDocumentType: false, hasTags: false)
                #expect(fields.isNeverEdited && fields.dateIsEmpty, "\(reading) \(date.timeIntervalSince1970)")
                #expect(MetadataFill.dateIsEmpty(read), "\(reading) \(date.timeIntervalSince1970)")
            }
            document.touch(date.addingTimeInterval(60))
            let touched = Self.read(document, .nearest)
            #expect(touched.modifiedAt != touched.createdAt)
            #expect(!MetadataFill.dateIsEmpty(touched))
        }
    }

    /// An original and its importer copy carry the same bits and are picked the same way in every reading: the
    /// archive's date is built by the same function. The importer copy has `modifiedAt` from the archive. On the
    /// creating device both read alike, so the token decides; on the other device the original comes through the
    /// mirroring. *Counter-proof:* an `init` or `touch` without the rounding fails the nearest reading, for about half
    /// of the dates.
    @Test func anOriginalAndItsImporterCopyArePickedTheSameWay() throws {
        let tokens = [
            UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
            UUID(uuidString: "00000000-0000-4000-8000-000000000002")!,
        ]
        for (index, date) in Self.dates.enumerated() {
            let original = Document(title: "A", createdAt: date)
            original.touch(date.addingTimeInterval(5))
            // The importer copy: the archive's string, read back.
            let archived = try #require(ArchiveDate.date(from: ArchiveDate.string(from: original.modifiedAt)))
            #expect(archived == original.modifiedAt, "the same bits")
            // The same document on a device that holds the original from the mirroring.
            let (first, second) = index.isMultiple(of: 2) ? (0, 1) : (1, 0)
            func copy(_ modifiedAt: Date, _ token: Int) -> CopyOrder.Copy {
                CopyOrder.Copy(instanceID: original.instanceID, modifiedAt: modifiedAt, tiebreaker: tokens[token])
            }
            let reference = CopyOrder.pick([copy(original.modifiedAt, first), copy(archived, second)])
            #expect(reference == first, "equal dates: the smaller token decides")
            for reading in Reading.allCases {
                let other = CopyOrder.pick([copy(reading.apply(original.modifiedAt), first), copy(archived, second)])
                #expect(other == reference, "\(reading) \(date.timeIntervalSince1970)")
            }
        }
    }
}
