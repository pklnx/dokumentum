import DokumentumKit
import Foundation
import Testing

/// `SerialNumberCollisions` (pklnx/dokumentum-legacy#14, part 3; plan §5): the documents that share an archive serial number after two devices
/// gave it out offline. Copies sharing an `instanceID` are one document; trashed documents count (their number stays
/// reserved, Q8), expired ones do not (pklnx/dokumentum-legacy#16's `TrashRetention`: nobody can find them).
struct SerialNumberCollisionsTests {
    private static func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000244-0000-4000-8000-%012d", number))!
    }

    static let utc = TimeZone(identifier: "UTC")!
    /// 2026-11-15 12:00 UTC.
    static let now = Date(timeIntervalSinceReferenceDate: 816_436_800)
    static let moment = TrashRetention.Moment(
        now: now, today: DeadlineDay(year: 2026, month: 11, day: 15)!, timeZone: utc)
    static let expiry = (retention: TrashRetention.standard, moment: moment)

    private static func document(
        _ number: Int, asn: Int?, created: TimeInterval = 0, trashedDaysAgo: Int? = nil, instance: Int? = nil
    ) -> LibraryDocument {
        LibraryDocument(
            instanceID: id(instance ?? number), title: "Document \(number)", documentDate: now,
            createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000 + created), isInbox: false,
            deletedAt: trashedDaysAgo.map { now.addingTimeInterval(-Double($0) * 86_400) },
            serialNumber: asn.flatMap { SerialNumber($0) })
    }

    private static func numbers(_ documents: [LibraryDocument]) -> [Int] {
        documents.map { Int($0.instanceID.uuidString.suffix(12))! }
    }

    @Test func twoDocumentsWithTheSameNumberNameEachOther() throws {
        let documents = [
            Self.document(1, asn: 42, created: 20),
            Self.document(2, asn: 42, created: 10),
            Self.document(3, asn: 7),
            Self.document(4, asn: nil),
        ]
        let collisions = SerialNumberCollisions.of(documents, expiry: Self.expiry)
        let number = try #require(SerialNumber(42))
        #expect(Array(collisions.documents.keys) == [number])
        // Oldest first.
        #expect(Self.numbers(collisions.documents[number] ?? []) == [2, 1])
        #expect(Self.numbers(collisions.others(of: Self.id(1))) == [2])
        #expect(Self.numbers(collisions.others(of: Self.id(2))) == [1])
        #expect(collisions.others(of: Self.id(3)).isEmpty)
        #expect(collisions.others(of: Self.id(4)).isEmpty)
    }

    /// Copies sharing an `instanceID` are one document: they hold the same number and are no collision.
    @Test func copiesSharingAnInstanceIDAreNoCollision() {
        let documents = [Self.document(1, asn: 42, created: 10), Self.document(2, asn: 42, created: 20, instance: 1)]
        #expect(SerialNumberCollisions.of(documents, expiry: Self.expiry).isEmpty)
    }

    /// The row **given first** stands for its `instanceID` (pklnx/dokumentum-legacy#344, part 1b-R of #32; test 1): the caller gives the
    /// collapsed list, so that row is the pick, and Kit does not read `createdAt` to choose. Fixture (i): the first row
    /// has the **later** `createdAt`, so a rule that keeps the oldest copy names the other row. Fixture (ii): the rows
    /// are equal in everything, so only the place in the list tells them apart. *Counter-proof:* keeping the oldest
    /// `createdAt` fails (i); keeping the last row fails (ii).
    @Test(arguments: [true, false])
    func theFirstRowGivenStandsForItsInstanceID(differentDates: Bool) {
        let first = Self.document(1, asn: 42, created: differentDates ? 20 : 10)
        let hidden = Self.document(2, asn: 42, created: 10, instance: 1)
        let other = Self.document(3, asn: 42, created: 30)
        for order in [[first, hidden, other], [other, first, hidden]] {
            let others = SerialNumberCollisions.of(order, expiry: Self.expiry).others(of: Self.id(3))
            #expect(others.count == 1)
            #expect(others.first?.title == "Document 1", "the first row given, not the oldest copy")
        }
        // Equal rows: the title tells which one stood for the pair.
        let same = Self.document(2, asn: 42, created: 10, instance: 1)
        let reversed = SerialNumberCollisions.of([same, first, other], expiry: Self.expiry)
        #expect(reversed.others(of: Self.id(3)).first?.title == "Document 2")
    }

    /// The row is chosen **before** the number filter: a pick without a number is not replaced by a hidden copy that
    /// has one, so the document holds no number and collides with nobody. *Counter-proof:* filtering on the number
    /// before the choice makes the hidden copy stand for the document, and it collides with the third one.
    @Test func aPickWithoutANumberIsNotReplacedByAHiddenCopyWithOne() {
        let documents = [
            Self.document(1, asn: nil, created: 20), Self.document(2, asn: 42, created: 10, instance: 1),
            Self.document(3, asn: 42, created: 30),
        ]
        #expect(SerialNumberCollisions.of(documents, expiry: Self.expiry).isEmpty)
    }

    /// A trashed document keeps its number reserved (Q8), so it collides; one whose time in the Trash has run out does
    /// not: nobody can find it, and the purge resolves it.
    @Test func trashedDocumentsCountExpiredOnesDoNot() throws {
        let trashed = [Self.document(1, asn: 42), Self.document(2, asn: 42, trashedDaysAgo: 3)]
        #expect(Self.numbers(SerialNumberCollisions.of(trashed, expiry: Self.expiry).others(of: Self.id(1))) == [2])
        let expired = [Self.document(1, asn: 42), Self.document(2, asn: 42, trashedDaysAgo: 31)]
        #expect(SerialNumberCollisions.of(expired, expiry: Self.expiry).isEmpty)
        // Without a rule nothing counts as expired.
        #expect(!SerialNumberCollisions.of(expired).isEmpty)
    }
}
