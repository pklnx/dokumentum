import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// The import pipeline (plan of pklnx/dokumentum-legacy#4, part 2): what one import writes, duplicates (PQ3), concurrent imports,
/// and the failures that insert nothing.
struct DocumentImporterTests {
    static let importTime = Date(timeIntervalSinceReferenceDate: 820_000_000)
    static let deviceID = "DEVICE-A"

    static func importer(_ container: ModelContainer) throws -> DocumentImporter {
        try DocumentImporter(
            container: container, deviceID: deviceID, now: { importTime }, buildRoot: TestSupport.makeBuildRoot())
    }

    static func documents(in container: ModelContainer) throws -> [Document] {
        try ModelContext(container).fetch(FetchDescriptor<Document>(sortBy: [SortDescriptor(\.createdAt)]))
    }

    @Test func aPDFLandsInTheInboxWithItsFileAndTextInOneSave() async throws {
        let container = try TestSupport.makeContainer()
        let saves = SaveCounter(container)
        let data = TestPDF.make(pages: ["Stadtwerke", "Seite zwei"])

        let outcome = try await Self.importer(container).importFile(
            data: data, fileName: "Stromrechnung März.pdf", contentType: nil, source: .file)

        let documents = try Self.documents(in: container)
        let document = try #require(documents.first)
        #expect(documents.count == 1)
        #expect(outcome == .imported(instanceID: document.instanceID))
        #expect(saves.count == 1, "document, file and text in one save")
        #expect(document.title == "Stromrechnung März")
        #expect(document.originalFileName == "Stromrechnung März.pdf")
        #expect(document.source == .file)
        #expect(document.contentHash == ContentHash.sha256(data))
        #expect(document.fileSize == data.count)
        #expect(document.pageCount == 2)
        #expect(document.isInbox)
        #expect(document.createdAt == Self.importTime)
        #expect(document.documentDate == Self.importTime, "the import date until step 10 (PQ2)")
        #expect(document.processingState == .pending)
        #expect(document.processingDeviceID == Self.deviceID)
        #expect(document.processingClaimedAt == Self.importTime)
        let file = try #require(document.file)
        #expect(file.pdfData == data)
        #expect(file.documentID == document.id)
        let text = try #require(document.text)
        #expect(text.extractedText == "")
        #expect(text.documentID == document.id)
        // Every field the importer does not set keeps its default.
        #expect(document.deletedAt == nil)
        #expect(document.textSourceRaw == "")
        #expect(document.correspondent == nil)
        #expect(document.documentType == nil)
        #expect(document.tags ?? [] == [])
        // Page 1's thumbnail, in the same save (pklnx/dokumentum-legacy#6, part 4; `ThumbnailTests`).
        #expect(document.thumbnail?.documentID == document.id)
        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<DocumentFile>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<DocumentText>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<DocumentThumbnail>()) == 1)
    }

    /// Image bytes, so the declared type decides (PDF bytes would be a PDF without it, pklnx/dokumentum-legacy#86).
    @Test func aDeclaredTypeCountsWithoutAnExtension() async throws {
        let container = try TestSupport.makeContainer()
        let outcome = try await Self.importer(container).importFile(
            data: TestImage.make(width: 400, height: 300), fileName: "Bon", contentType: .jpeg, source: .file)
        guard case .imported = outcome else {
            Issue.record("not imported: \(outcome)")
            return
        }
        let document = try #require(try Self.documents(in: container).first)
        #expect(document.title == "Bon")
        #expect(document.source == .image)
    }

    @Test func theSameBytesUnderAnotherNameAreADuplicateAndOneChangedByteIsNot() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let data = TestPDF.make(pages: ["Vertrag"])
        let first = await importer.importFile(data: data, fileName: "Vertrag.pdf", contentType: nil, source: .file)
        guard case .imported(let id) = first else {
            Issue.record("not imported: \(first)")
            return
        }
        let saves = SaveCounter(container)

        let again = await importer.importFile(data: data, fileName: "Kopie.pdf", contentType: nil, source: .file)
        #expect(again == .duplicate(of: id, title: "Vertrag", isTrashed: false))
        #expect(saves.count == 0, "a duplicate writes nothing")

        let changed = Self.changingOneByte(data)
        #expect(changed.count == data.count && changed != data)
        let other = await importer.importFile(data: changed, fileName: "Vertrag.pdf", contentType: nil, source: .file)
        guard case .imported = other else {
            Issue.record("one changed byte is a new document: \(other)")
            return
        }
        #expect(try Self.documents(in: container).count == 2)
    }

    /// The first check, before PDFKit opens the file, finds the duplicate: it never reaches the commit step. The
    /// import that goes through first is the control that the counter counts.
    @Test func aDuplicatePDFIsFoundBeforeItIsChecked() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let commits = CommitCounter()
        let data = TestPDF.make(pages: ["Vertrag"])
        let first = await commits.run {
            await importer.importFile(data: data, fileName: "Vertrag.pdf", contentType: nil, source: .file)
        }
        guard case .imported(let id) = first else {
            Issue.record("not imported: \(first)")
            return
        }
        #expect(commits.count == 1, "an import that goes through reaches the commit step")

        let again = await commits.run {
            await importer.importFile(data: data, fileName: "Kopie.pdf", contentType: nil, source: .file)
        }

        #expect(again == .duplicate(of: id, title: "Vertrag", isTrashed: false))
        #expect(commits.count == 1, "the duplicate was found before the commit step")
    }

    @Test func aDuplicateOfATrashedDocumentIsADuplicateAndStaysUntouched() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let data = TestPDF.make(pages: ["Alt"])
        _ = await importer.importFile(data: data, fileName: "Alt.pdf", contentType: nil, source: .file)
        let context = ModelContext(container)
        let trashed = try #require(try context.fetch(FetchDescriptor<Document>()).first)
        let deletedAt = Date(timeIntervalSinceReferenceDate: 830_000_000)
        trashed.deletedAt = deletedAt
        trashed.modifiedAt = deletedAt
        try context.save()

        let outcome = await importer.importFile(data: data, fileName: "Alt.pdf", contentType: nil, source: .file)

        #expect(outcome == .duplicate(of: trashed.instanceID, title: "Alt", isTrashed: true))
        let stored = try #require(try Self.documents(in: container).first)
        #expect(try Self.documents(in: container).count == 1)
        #expect(stored.deletedAt == deletedAt, "nothing is restored (PQ3)")
        #expect(stored.modifiedAt == deletedAt)
    }

    // MARK: Retention (pklnx/dokumentum-legacy#16, part 1a, Q8)

    static let deletedAt = Date(timeIntervalSinceReferenceDate: 810_000_000)

    /// The moment `days` after the local day of `deletedAt`, in UTC.
    static func moment(daysAfterTrashing days: Int) throws -> TrashRetention.Moment {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let trashedDay = try #require(DeadlineDay.today(in: utc, now: deletedAt))
        let today = try #require(trashedDay.adding(days: days))
        let now = deletedAt.addingTimeInterval(Double(days) * 86_400)
        return TrashRetention.Moment(now: now, today: today, timeZone: utc)
    }

    static func importer(_ container: ModelContainer, at moment: TrashRetention.Moment) throws -> DocumentImporter {
        try DocumentImporter(
            container: container, deviceID: deviceID, now: { importTime }, moment: { moment },
            buildRoot: TestSupport.makeBuildRoot())
    }

    /// Imports `data` once and moves the document to the trash at `deletedAt`.
    static func importAndTrash(_ data: Data, into container: ModelContainer) async throws -> Document {
        _ = try await importer(container).importFile(data: data, fileName: "Alt.pdf", contentType: nil, source: .file)
        let context = ModelContext(container)
        let trashed = try #require(try context.fetch(FetchDescriptor<Document>()).first)
        trashed.deletedAt = deletedAt
        trashed.modifiedAt = deletedAt
        try context.save()
        return trashed
    }

    /// From day 30 on, the trashed document has left the Trash: the same file imports as a new document, and the
    /// expired one stays untouched (Q8). One day before, it is still the trashed duplicate.
    @Test func theFileOfAnExpiredDocumentImportsAsANewDocument() async throws {
        let container = try TestSupport.makeContainer()
        let data = TestPDF.make(pages: ["Alt"])
        let trashed = try await Self.importAndTrash(data, into: container)

        let lastDay = try await Self.importer(container, at: try Self.moment(daysAfterTrashing: 29)).importFile(
            data: data, fileName: "Alt.pdf", contentType: nil, source: .file)
        #expect(lastDay == .duplicate(of: trashed.instanceID, title: "Alt", isTrashed: true))
        #expect(try Self.documents(in: container).count == 1)

        let expired = try await Self.importer(container, at: try Self.moment(daysAfterTrashing: 30)).importFile(
            data: data, fileName: "Neu.pdf", contentType: nil, source: .file)
        guard case .imported(let newID) = expired else {
            Issue.record("the file of an expired document is a new document: \(expired)")
            return
        }
        let documents = try Self.documents(in: container)
        #expect(documents.count == 2)
        #expect(newID != trashed.instanceID)
        let new = try #require(documents.first { $0.instanceID == newID })
        #expect(new.deletedAt == nil)
        #expect(new.title == "Neu")
        #expect(new.contentHash == ContentHash.sha256(data), "it shares the hash until the purge")
        let old = try #require(documents.first { $0.instanceID == trashed.instanceID })
        #expect(old.deletedAt == Self.deletedAt, "the expired document is not restored")
        #expect(old.modifiedAt == Self.deletedAt)

        // The new document is the duplicate from now on.
        let again = try await Self.importer(container, at: try Self.moment(daysAfterTrashing: 30)).importFile(
            data: data, fileName: "Alt.pdf", contentType: nil, source: .file)
        #expect(again == .duplicate(of: newID, title: "Neu", isTrashed: false))
    }

    /// Two documents with the hash: an expired older one and a live younger one (the new document of an earlier
    /// import). The live one is the duplicate; and while both are in the Trash, the oldest one that has not expired.
    @Test func theOldestDocumentThatHasNotExpiredIsTheDuplicate() async throws {
        let container = try TestSupport.makeContainer()
        let data = TestPDF.make(pages: ["Zwei"])
        let hash = ContentHash.sha256(data)
        let context = ModelContext(container)
        let older = Document(title: "Älter", createdAt: Self.deletedAt.addingTimeInterval(-86_400))
        older.contentHash = hash
        older.deletedAt = Self.deletedAt
        let younger = Document(title: "Jünger", createdAt: Self.deletedAt.addingTimeInterval(86_400))
        younger.contentHash = hash
        context.insert(older)
        context.insert(younger)
        try context.save()
        let moment = try Self.moment(daysAfterTrashing: 30)

        #expect(
            try DocumentImporter.existingDocument(withHash: hash, in: ModelContext(container), at: moment)
                == .duplicate(of: younger.instanceID, title: "Jünger", isTrashed: false))
        let outcome = try await Self.importer(container, at: moment).importFile(
            data: data, fileName: "Zwei.pdf", contentType: nil, source: .file)
        #expect(outcome == .duplicate(of: younger.instanceID, title: "Jünger", isTrashed: false))

        younger.deletedAt = Self.deletedAt.addingTimeInterval(2 * 86_400)
        try context.save()
        #expect(
            try DocumentImporter.existingDocument(withHash: hash, in: ModelContext(container), at: moment)
                == .duplicate(of: younger.instanceID, title: "Jünger", isTrashed: true))
        let later = try Self.moment(daysAfterTrashing: 32)
        #expect(try DocumentImporter.existingDocument(withHash: hash, in: ModelContext(container), at: later) == nil)
        #expect(try Self.documents(in: container).count == 2)
    }

    /// A move long ago by the real clock: in 2020. Only an importer that reads its own clock or moment, never the real
    /// one, still sees it in the Trash on day 9.
    static let longAgo = Date(timeIntervalSince1970: 1_577_880_000)

    /// Without a `moment`, both checks read the importer's `now`: 9 days after the move the trashed document is still
    /// the duplicate, though the real clock has passed its expiry long ago (review B, O1).
    @Test func withoutAMomentTheImportersClockDecides() async throws {
        let container = try TestSupport.makeContainer()
        let data = TestPDF.make(pages: ["Alt"])
        let context = ModelContext(container)
        let trashed = Document(title: "Alt", createdAt: Self.longAgo)
        trashed.contentHash = ContentHash.sha256(data)
        trashed.deletedAt = Self.longAgo
        context.insert(trashed)
        try context.save()

        let nineDaysLater = Self.longAgo.addingTimeInterval(9 * 86_400)
        let importer = try DocumentImporter(
            container: container, deviceID: Self.deviceID, now: { nineDaysLater },
            buildRoot: TestSupport.makeBuildRoot())
        let outcome = await importer.importFile(data: data, fileName: "Alt.pdf", contentType: nil, source: .file)
        #expect(outcome == .duplicate(of: trashed.instanceID, title: "Alt", isTrashed: true))
        #expect(try Self.documents(in: container).count == 1)
    }

    /// The second check, inside the save, reads the same moment as the first: a trashed document with the bytes that
    /// arrives between them (9 days after its move by the injected moment, years by the real clock) is the duplicate,
    /// and nothing is inserted (review B, O2).
    @Test func theCheckInsideTheSaveUsesTheSameMoment() async throws {
        let container = try TestSupport.makeContainer()
        let data = TestPDF.make(pages: ["Spät"])
        let utc = try #require(TimeZone(identifier: "UTC"))
        let moment = TrashRetention.Moment.system(now: Self.longAgo.addingTimeInterval(9 * 86_400), timeZone: utc)
        let importer = try DocumentImporter(
            container: container, deviceID: Self.deviceID, now: { Self.importTime }, moment: { moment },
            buildRoot: TestSupport.makeBuildRoot())
        let held = Checkpoint()
        defer { held.release() }
        let environment = ProcessingEnvironment(defaultsSuite: nil, importWillCommit: { await held.pass() })
        let run = Task {
            await ProcessingEnvironment.$current.withValue(environment) {
                await importer.importFile(data: data, fileName: "Spät.pdf", contentType: nil, source: .file)
            }
        }
        await held.reached()
        let context = ModelContext(container)
        let arrived = Document(title: "Angekommen", createdAt: Self.longAgo)
        arrived.contentHash = ContentHash.sha256(data)
        arrived.deletedAt = Self.longAgo
        context.insert(arrived)
        try context.save()
        held.release()
        let outcome = await run.value

        #expect(outcome == .duplicate(of: arrived.instanceID, title: "Angekommen", isTrashed: true))
        #expect(try Self.documents(in: container).count == 1)
    }

    /// Copies sharing an `instanceID` and the hash (pklnx/dokumentum-legacy#205): an expired older copy is skipped and the live younger copy is
    /// the duplicate; once both have expired, nothing is (review A, N2). The younger copy is the pick here (modified last,
    /// the larger token, pklnx/dokumentum-legacy#339), so the title and the trash state are its own.
    @Test func theDuplicateCheckSkipsAnExpiredCopyAndFindsTheLiveCopy() throws {
        let container = try TestSupport.makeContainer()
        let hash = ContentHash.sha256(Data("copies".utf8))
        let context = ModelContext(container)
        let older = Document(title: "Older", createdAt: Self.deletedAt.addingTimeInterval(-86_400))
        older.contentHash = hash
        older.deletedAt = Self.deletedAt
        let younger = Document(title: "Younger", createdAt: Self.deletedAt.addingTimeInterval(86_400))
        younger.instanceID = older.instanceID
        younger.contentHash = hash
        (older.tiebreaker, younger.tiebreaker) = (copyToken(1), copyToken(2))
        younger.modifiedAt = Self.deletedAt.addingTimeInterval(86_400)
        context.insert(older)
        context.insert(younger)
        try context.save()

        #expect(
            try DocumentImporter.existingDocument(
                withHash: hash, in: ModelContext(container), at: try Self.moment(daysAfterTrashing: 30))
                == .duplicate(of: older.instanceID, title: "Younger", isTrashed: false))
        younger.deletedAt = Self.deletedAt.addingTimeInterval(86_400)
        try context.save()
        #expect(
            try DocumentImporter.existingDocument(
                withHash: hash, in: ModelContext(container), at: try Self.moment(daysAfterTrashing: 31)) == nil)
    }

    /// **The edge** (pklnx/dokumentum-legacy#339, delta N8): the pick has expired in the Trash and the other copy is live. The check finds the live
    /// copy as the duplicate, and reports the title and the trash state of the pick, a document that no list shows. It is the
    /// mixed-trash case the maintainer accepted; `existingDocument`'s comment names it.
    @Test func theDuplicateCheckReportsAnExpiredPickWhenAnotherCopyIsLive() throws {
        let container = try TestSupport.makeContainer()
        let hash = ContentHash.sha256(Data("copies".utf8))
        let context = ModelContext(container)
        let pick = Document(title: "Pick", createdAt: Self.deletedAt.addingTimeInterval(86_400))
        pick.contentHash = hash
        pick.deletedAt = Self.deletedAt
        let live = Document(title: "Live", createdAt: Self.deletedAt.addingTimeInterval(-86_400))
        live.instanceID = pick.instanceID
        live.contentHash = hash
        (live.tiebreaker, pick.tiebreaker) = (copyToken(1), copyToken(2))
        pick.modifiedAt = Self.deletedAt.addingTimeInterval(86_400)
        context.insert(live)
        context.insert(pick)
        try context.save()

        #expect(
            try DocumentImporter.existingDocument(
                withHash: hash, in: ModelContext(container), at: try Self.moment(daysAfterTrashing: 31))
                == .duplicate(of: pick.instanceID, title: "Pick", isTrashed: true))
    }

    /// The first import waits after its first duplicate check (nothing in the store yet) while the second
    /// imports the same bytes completely; then the first commits. Its second check finds the new document.
    @Test func twoConcurrentImportsOfTheSameBytesGiveOneDocumentAndOneDuplicate() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let data = TestPDF.make(pages: ["Gleich"])
        let held = Checkpoint()
        defer { held.release() }

        let environment = ProcessingEnvironment(defaultsSuite: nil, importWillCommit: { await held.pass() })
        let first = Task {
            await ProcessingEnvironment.$current.withValue(environment) {
                await importer.importFile(data: data, fileName: "Eins.pdf", contentType: nil, source: .file)
            }
        }
        await held.reached()
        // No hook: it runs to its end while the first one is held.
        let second = await importer.importFile(data: data, fileName: "Zwei.pdf", contentType: nil, source: .file)
        held.release()
        let firstOutcome = await first.value

        let documents = try Self.documents(in: container)
        #expect(documents.count == 1)
        let document = try #require(documents.first)
        #expect(second == .imported(instanceID: document.instanceID))
        #expect(firstOutcome == .duplicate(of: document.instanceID, title: "Zwei", isTrashed: false))
    }

    @Test(arguments: [
        (TestCase.notAPDF, ImportFailure.unreadablePDF),
        (.wrongType, .unsupportedType),
        (.empty, .empty),
        (.noPages, .unreadablePDF),
        (.passwordProtected, .passwordProtected),
    ])
    func aFileThatFailsInsertsNothing(_ input: TestCase, failure: ImportFailure) async throws {
        let container = try TestSupport.makeContainer()
        let saves = SaveCounter(container)
        let outcome = try await Self.importer(container).importFile(
            data: input.data, fileName: input.fileName, contentType: nil, source: .file)

        #expect(outcome == .failed(failure))
        #expect(saves.count == 0)
        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<Document>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DocumentFile>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DocumentText>()) == 0)
    }

    enum TestCase: Sendable, CustomTestStringConvertible {
        case notAPDF, wrongType, empty, noPages, passwordProtected

        var fileName: String { self == .wrongType ? "Notiz.txt" : "Datei.pdf" }

        var data: Data {
            switch self {
            case .notAPDF: Data("Kein PDF, nur Text.".utf8)
            case .wrongType: Data("Text".utf8)
            case .empty: Data()
            case .noPages: TestPDF.makeWithoutPages()
            case .passwordProtected: TestPDF.make(pages: ["Geheim"], userPassword: "geheim")
            }
        }

        var testDescription: String { "\(self)" }
    }

    /// The same PDF with one byte of its binary comment line (the second line, "%" and four or more bytes
    /// of 128 or more) changed: still a valid PDF, but other bytes.
    static func changingOneByte(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        guard let newline = bytes.firstIndex(of: 0x0A), bytes[newline + 1] == 0x25 else { return data }
        bytes[newline + 2] ^= 0x01
        return Data(bytes)
    }
}

/// Counts how often an import reaches the commit step (`importWillCommit`, which runs after the work and before
/// the second duplicate check). The commit's own check gives a duplicate its outcome as well, so only this tells
/// whether the first check, before the work, caught it (pklnx/dokumentum-legacy#73, item 1).
final class CommitCounter: Sendable {
    private let reached = Mutex(0)

    var count: Int { reached.withLock { $0 } }

    var environment: ProcessingEnvironment {
        ProcessingEnvironment(defaultsSuite: nil, importWillCommit: { self.reached.withLock { $0 += 1 } })
    }

    func run<T: Sendable>(_ body: @Sendable () async -> T) async -> T {
        await ProcessingEnvironment.$current.withValue(environment) { await body() }
    }
}

/// Counts the saves of every context of one container (`ModelContext.didSave`), synchronously, as they
/// happen.
final class SaveCounter: Sendable {
    private let saves = Count()
    private let observer: NotificationToken

    init(_ container: ModelContainer) {
        let id = ObjectIdentifier(container)
        let saves = self.saves
        observer = NotificationToken(
            NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) {
                notification in
                guard let context = notification.object as? ModelContext, ObjectIdentifier(context.container) == id
                else { return }
                saves.value.withLock { $0 += 1 }
            })
    }

    var count: Int { saves.value.withLock { $0 } }

    final class Count: Sendable {
        let value = Mutex(0)
    }

    final class NotificationToken: @unchecked Sendable {
        let token: any NSObjectProtocol
        init(_ token: any NSObjectProtocol) { self.token = token }
        deinit { NotificationCenter.default.removeObserver(token) }
    }
}
