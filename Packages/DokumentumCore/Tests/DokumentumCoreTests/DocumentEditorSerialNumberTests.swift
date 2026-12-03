import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// Favorites and archive serial numbers in the editor (pklnx/dokumentum-legacy#14, part 3; plan §5, Revision 1 R1.5, Q8): "Assign Next Number"
/// takes the store's highest number plus one (trashed and expired documents included, out-of-range values ignored), a
/// typed number another document has is refused (the holder named, or reserved when its time in the Trash has run out),
/// copies of the document itself are skipped, and the range is checked. The editor's usual rules hold: the same value
/// writes nothing, a trashed document is not edited, one save with `touch()`.
@MainActor
struct DocumentEditorSerialNumberTests {
    private static let created = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private static let edited = Date(timeIntervalSinceReferenceDate: 810_000_000)
    static let utc = TimeZone(identifier: "UTC")!
    /// 2026-11-15 12:00 UTC: the moment the Trash's rule is read at.
    static let now = Date(timeIntervalSinceReferenceDate: 816_436_800)
    static let moment = TrashRetention.Moment(
        now: now, today: DeadlineDay(year: 2026, month: 11, day: 15)!, timeZone: utc)

    @MainActor private struct Library {
        let container: ModelContainer
        let editor: DocumentEditor
        /// The document the tests edit, "Stromrechnung".
        let instanceID: UUID
        /// Counts the main context's saves: the editor's.
        let saves: TestSignal
        let observer: any NSObjectProtocol

        var context: ModelContext { container.mainContext }

        func stored(_ instanceID: UUID? = nil) throws -> Document {
            let instanceID = instanceID ?? self.instanceID
            return try #require(
                try ModelContext(container).fetch(FetchDescriptor<Document>()).first { $0.instanceID == instanceID })
        }

        func apply(_ change: DocumentEditor.Change) throws -> DocumentEditor.Outcome {
            try editor.apply(change, to: instanceID)
        }

        /// Another document with `asn`, created `created` seconds after the edited one, trashed `trashedDaysAgo` days
        /// before `now`.
        ///
        /// For a copy (`instanceID`), `modified` is `modifiedAt` in seconds after the edited document's `created` and
        /// `token` the number of its copy-order token (`copyToken`): the copy modified last is the pick (pklnx/dokumentum-legacy#339).
        @discardableResult
        func insert(
            _ title: String, asn: Int, created: TimeInterval = 10, trashedDaysAgo: Int? = nil, instanceID: UUID? = nil,
            modified: TimeInterval? = nil, token: Int? = nil
        ) throws -> Document {
            // Another context, as a sync or another window would write it.
            let other = ModelContext(container)
            let document = Document(title: title, createdAt: DocumentEditorSerialNumberTests.created + created)
            document.archiveSerialNumber = asn
            if let instanceID { document.instanceID = instanceID }
            if let modified { document.modifiedAt = DocumentEditorSerialNumberTests.created + modified }
            if let token { document.tiebreaker = copyToken(token) }
            document.deletedAt = trashedDaysAgo.map { DocumentEditorSerialNumberTests.now - Double($0) * 86_400 }
            other.insert(document)
            try other.save()
            return document
        }
    }

    private func makeLibrary(asn: Int = 0, favorite: Bool = false, trashed: Bool = false, onDisk: Bool = false) throws
        -> Library
    {
        let container = try onDisk ? TestSupport.makeContainerOnDisk() : TestSupport.makeContainer()
        let document = Document(title: "Stromrechnung", createdAt: Self.created)
        document.archiveSerialNumber = asn
        document.isFavorite = favorite
        if trashed { document.deletedAt = Self.now }
        container.mainContext.insert(document)
        try container.mainContext.save()
        let saves = TestSignal()
        let main = ObjectIdentifier(container.mainContext)
        let observer = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: nil, queue: nil
        ) { notification in
            guard let saved = notification.object as? ModelContext, ObjectIdentifier(saved) == main else { return }
            saves.fire()
        }
        let editor = DocumentEditor(context: container.mainContext, now: { Self.edited })
            .expiring(by: .standard, at: { Self.moment })
        return Library(
            container: container, editor: editor, instanceID: document.instanceID, saves: saves, observer: observer)
    }

    // MARK: Favorites

    @Test func aFavoriteTogglesOnlyItsFlag() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        #expect(try library.apply(.favorite(true)) == .saved)
        #expect(try library.stored().isFavorite)
        #expect(try library.stored().modifiedAt == Self.edited)
        #expect(try library.apply(.favorite(true)) == .unchanged)
        #expect(library.saves.count == 1)
        #expect(try library.apply(.favorite(false)) == .saved)
        #expect(try !library.stored().isFavorite)
        #expect(try library.stored().title == "Stromrechnung")
    }

    @Test func aTrashedFavoriteKeepsItsFlagAndIsNotEdited() throws {
        let library = try makeLibrary(asn: 7, favorite: true, trashed: true)
        defer { NotificationCenter.default.removeObserver(library.observer) }
        #expect(try library.apply(.favorite(false)) == .trashed)
        #expect(try library.apply(.assignNextSerialNumber) == .trashed)
        #expect(try library.apply(.serialNumber(nil)) == .trashed)
        #expect(try library.stored().isFavorite)
        #expect(try library.stored().archiveSerialNumber == 7)
        #expect(library.saves.count == 0)
    }

    // MARK: Assign Next Number (guard 1)

    @Test func theFirstNumberIsOne() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        #expect(try library.apply(.assignNextSerialNumber) == .saved)
        #expect(try library.stored().archiveSerialNumber == 1)
        #expect(try library.stored().modifiedAt == Self.edited)
        #expect(library.saves.count == 1)
    }

    /// The highest number plus one, not the count plus one: trashed and expired documents keep theirs reserved (Q8).
    @Test func theNextNumberIsTheHighestPlusOneTrashedIncluded() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        try library.insert("A", asn: 3)
        try library.insert("B", asn: 17, trashedDaysAgo: 2)
        try library.insert("C", asn: 41, trashedDaysAgo: 40)
        #expect(try library.apply(.assignNextSerialNumber) == .saved)
        #expect(try library.stored().archiveSerialNumber == 42)
        // A document with a number gets the next one too; its own counts as the highest.
        #expect(try library.apply(.assignNextSerialNumber) == .saved)
        #expect(try library.stored().archiveSerialNumber == 43)
    }

    /// A stored value outside the range (from another build) reads as no number and is never the highest.
    @Test func anOutOfRangeValueDoesNotBlockTheNextNumber() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        try library.insert("Fremd", asn: 5_000_000)
        try library.insert("Negativ", asn: -3)
        try library.insert("A", asn: 41)
        #expect(try library.apply(.assignNextSerialNumber) == .saved)
        #expect(try library.stored().archiveSerialNumber == 42)
        // Nothing was written back to the out-of-range values.
        let all = try ModelContext(library.container).fetch(FetchDescriptor<Document>()).map(\.archiveSerialNumber)
        #expect(Set(all) == [5_000_000, -3, 41, 42])
    }

    @Test func nothingIsLeftAboveTheHighestNumber() throws {
        let library = try makeLibrary(asn: 12)
        defer { NotificationCenter.default.removeObserver(library.observer) }
        try library.insert("Letzte", asn: 999_999)
        #expect(try library.apply(.assignNextSerialNumber) == .noSerialNumberLeft)
        #expect(try library.stored().archiveSerialNumber == 12)
        #expect(library.saves.count == 0)
    }

    /// The next-number read is one `SELECT … ORDER BY … LIMIT 1` on the documents; no other statement reads the
    /// documents table (SwiftData adds a read of the fetched row's tag links). Runs under `swift test` on macOS only.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func theNextNumberIsOneLimitedQuery() async throws {
        let library = try makeLibrary(onDisk: true)
        defer { NotificationCenter.default.removeObserver(library.observer) }
        try library.insert("A", asn: 41)
        try library.insert("B", asn: 7)
        let recording = try SQLLog.Recording()
        #expect(try library.editor.highestSerialNumber() == SerialNumber(41))
        let selects = try await recording.statements().filter { $0.hasPrefix("SELECT ") && $0.contains(" ZDOCUMENT ") }
        #expect(selects.count == 1, "\(selects)")
        let select = try #require(selects.first)
        #expect(SQLLog.statement(select, names: "ZDOCUMENT"), "\(select)")
        #expect(select.contains("ZARCHIVESERIALNUMBER"), "\(select)")
        #expect(select.contains(" ORDER BY "), "\(select)")
        #expect(select.contains(" LIMIT 1"), "\(select)")
    }

    // MARK: A typed number (guards 2 and 3)

    @Test func aTypedNumberSavesAndClears() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        #expect(try library.apply(.serialNumber(42)) == .saved)
        #expect(try library.stored().archiveSerialNumber == 42)
        #expect(try library.apply(.serialNumber(42)) == .unchanged)
        #expect(try library.apply(.serialNumber(nil)) == .saved)
        #expect(try library.stored().archiveSerialNumber == 0)
        #expect(try library.apply(.serialNumber(nil)) == .unchanged)
        #expect(library.saves.count == 2)
    }

    @Test func outOfRangeIsRefused() throws {
        let library = try makeLibrary(asn: 5)
        defer { NotificationCenter.default.removeObserver(library.observer) }
        for value in [0, -1, 1_000_000] {
            #expect(try library.apply(.serialNumber(value)) == .invalidSerialNumber, "\(value)")
        }
        #expect(try library.stored().archiveSerialNumber == 5)
        #expect(library.saves.count == 0)
    }

    /// A stored out-of-range value reads as none: clearing writes nothing back.
    @Test func clearingAnOutOfRangeValueWritesNothing() throws {
        let library = try makeLibrary(asn: 5_000_000)
        defer { NotificationCenter.default.removeObserver(library.observer) }
        #expect(try library.apply(.serialNumber(nil)) == .unchanged)
        #expect(try library.stored().archiveSerialNumber == 5_000_000)
    }

    /// Another document's number is refused and that document is named, the oldest of several; one in the Trash too.
    @Test func aNumberInUseIsRefusedAndNamesTheOtherDocument() throws {
        let library = try makeLibrary(asn: 5)
        defer { NotificationCenter.default.removeObserver(library.observer) }
        let newer = try library.insert("Neuer", asn: 42, created: 20)
        let older = try library.insert("Älter", asn: 42, created: 10)
        #expect(try library.apply(.serialNumber(42)) == .serialNumberInUse(instanceID: older.instanceID))
        #expect(newer.instanceID != older.instanceID)
        let trashed = try library.insert("Papierkorb", asn: 43, trashedDaysAgo: 3)
        #expect(try library.apply(.serialNumber(43)) == .serialNumberInUse(instanceID: trashed.instanceID))
        #expect(try library.stored().archiveSerialNumber == 5)
        #expect(library.saves.count == 0)
    }

    /// Guard 2: a copy of the document itself (same `instanceID`) holds the same number and is no other document. The
    /// edited document is the pick here (the copy was modified earlier): the editor writes the pick (pklnx/dokumentum-legacy#339).
    @Test func aCopyOfTheDocumentItselfIsSkipped() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        try library.insert("Stromrechnung (Kopie)", asn: 42, instanceID: library.instanceID, modified: -10)
        #expect(try library.apply(.serialNumber(42)) == .saved)
    }

    // MARK: Only the shown copy holds a number (decision 1 of pklnx/dokumentum-legacy#339; test 15)

    /// Another document with two copies: the pick (modified last, the larger token, inserted second) and a hidden copy
    /// (modified earlier, the smaller token, inserted first), each with the number it is given.
    @discardableResult
    private func insertCopies(
        in library: Library, hidden: Int, pick: Int, pickTrashedDaysAgo: Int? = nil
    ) throws -> UUID {
        let id = UUID()
        try library.insert("Versteckt", asn: hidden, created: 10, instanceID: id, modified: 100, token: 1)
        try library.insert(
            "Gezeigt", asn: pick, created: 20, trashedDaysAgo: pickTrashedDaysAgo, instanceID: id, modified: 200,
            token: 2)
        return id
    }

    /// A number held only by a hidden copy is not refused, and one the pick holds is, naming that document. The number was
    /// changed on the pick (43), the hidden copy keeps the old one (42): the old number saves.
    /// *Counter-proof:* counting every row refuses the old number.
    @Test func aNumberHeldOnlyByAHiddenCopyIsNotRefused() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        let other = try insertCopies(in: library, hidden: 42, pick: 43)

        #expect(try library.apply(.serialNumber(43)) == .serialNumberInUse(instanceID: other))
        #expect(try library.apply(.serialNumber(42)) == .saved)
        #expect(try library.stored().archiveSerialNumber == 42)
    }

    /// A holder whose pick is trashed past its expiry only reserves the number, though a hidden live copy has it too.
    @Test func aHolderWhosePickHasExpiredIsReservedNotNamed() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        try insertCopies(in: library, hidden: 42, pick: 42, pickTrashedDaysAgo: 31)

        #expect(try library.apply(.serialNumber(42)) == .serialNumberReserved)
        #expect(try library.stored().archiveSerialNumber == 0)
    }

    /// "Assign Next Number" still counts a hidden copy's number (B5): it can only raise the next number.
    @Test func assignNextNumberCountsAHiddenCopysNumber() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        try insertCopies(in: library, hidden: 50, pick: 0)
        try library.insert("A", asn: 41)

        #expect(try library.apply(.assignNextSerialNumber) == .saved)
        #expect(try library.stored().archiveSerialNumber == 51)
    }

    /// Guard 3 (Q8, T11): a holder whose time in the Trash has run out keeps its number reserved, but is never named;
    /// once it is deleted for good, the number saves.
    @Test func anExpiredHolderReservesItsNumberUntilItIsDeleted() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        let expired = try library.insert("Abgelaufen", asn: 42, trashedDaysAgo: 31)
        #expect(try library.apply(.serialNumber(42)) == .serialNumberReserved)
        #expect(try library.stored().archiveSerialNumber == 0)
        #expect(try library.apply(.assignNextSerialNumber) == .saved)
        #expect(try library.stored().archiveSerialNumber == 43)
        let other = ModelContext(library.container)
        let expiredID = expired.instanceID
        for copy in try other.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == expiredID })) {
            other.delete(copy)
        }
        try other.save()
        #expect(try library.apply(.serialNumber(42)) == .saved)
        #expect(try library.stored().archiveSerialNumber == 42)
    }

    /// A visible holder is named even when an expired one has the number too.
    @Test func aVisibleHolderIsNamedBeforeAnExpiredOne() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        try library.insert("Abgelaufen", asn: 42, created: 1, trashedDaysAgo: 31)
        let visible = try library.insert("Sichtbar", asn: 42, created: 50)
        #expect(try library.apply(.serialNumber(42)) == .serialNumberInUse(instanceID: visible.instanceID))
    }

    /// A failed save is rolled back: nothing of the number stays pending.
    @Test func aFailedSaveIsRolledBack() throws {
        let library = try makeLibrary(asn: 5)
        defer { NotificationCenter.default.removeObserver(library.observer) }
        struct Failed: Error {}
        let failing = DocumentEditor(context: library.context, save: { _ in throw Failed() })
        #expect(throws: Failed.self) { try failing.apply(.assignNextSerialNumber, to: library.instanceID) }
        #expect(throws: Failed.self) { try failing.apply(.favorite(true), to: library.instanceID) }
        #expect(!library.context.hasChanges)
        #expect(try library.stored().archiveSerialNumber == 5)
        #expect(try !library.stored().isFavorite)
    }
}

/// The processing queue against a favorite or number edit in its window (pklnx/dokumentum-legacy#14, part 3; `RowState.DocumentRow`, part 1):
/// the edit saves only that field, without `touch()`, so only the field's own comparison can make the queue back off.
/// The value stays, and the next run completes the document.
struct ProcessingQueueSerialNumberTests {
    enum Field: CaseIterable, Sendable { case favorite, serialNumber }

    @Test(arguments: Field.allCases)
    func anEditInTheWindowStaysAndTheNextRunCompletes(field: Field) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try store.insert(title: "Original")
        let done = Mutex(false)
        let hooks = ProcessingQueue.Hooks(beforeCheck: { kind in
            guard kind == .claim,
                done.withLock({ done in
                    defer { done = true }
                    return !done
                })
            else { return }
            try store.edit(id) { document, _ in
                switch field {
                case .favorite: document.isFavorite = true
                case .serialNumber: document.archiveSerialNumber = 42
                }
            }
        })
        let queue = store.queue(deviceA, clock: TestClock(), hooks: hooks)

        let first = await queue.run()
        #expect(first.backedOff == 1)
        #expect(first.saves == 0, "the queue saved nothing in that run")
        let next = await queue.run()
        #expect(next.done == 1)
        let document = try #require(try ProcessingStore.fetch(id, in: ModelContext(store.container)))
        #expect(document.processingStateRaw == "done")
        switch field {
        case .favorite: #expect(document.isFavorite)
        case .serialNumber: #expect(document.archiveSerialNumber == 42)
        }
    }
}
