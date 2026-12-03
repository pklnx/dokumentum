import AppIntents
import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing
import UniformTypeIdentifiers

@testable import Dokumentum

/// "Add File" (pklnx/dokumentum-legacy#13, part 3; plan §6; maintainer decision Q3): `perform()` against an in-memory container, through the
/// app's importer; checked by its value and the store (the dialog's words: `IntentDialogTextTests`).
@MainActor
struct AddFileIntentTests {
    private static func perform(_ intent: AddFileIntent, _ services: IntentServices) async throws -> DocumentEntity? {
        try await IntentTestSupport.run(services) { try await intent.perform() }.value ?? nil
    }

    private static func pdf(_ line: String) -> Data { SyntheticPDF.make(pages: [[line]]) }

    /// A PDF becomes one Inbox document titled with the file's name; the result is that document, by `instanceID`.
    @Test func aPDFBecomesAnInboxDocument() async throws {
        let container = try makeInMemoryContainer()
        let services = IntentTestSupport.services(container)
        let entity = try #require(
            try await Self.perform(
                AddFileIntent(file: IntentFile(data: Self.pdf("Rechnung"), filename: "Rechnung März.pdf", type: .pdf)),
                services))

        let documents = try IntentTestSupport.documents(in: container)
        #expect(documents.count == 1)
        let document = try #require(documents.first)
        #expect(entity.id == document.instanceID)
        #expect(document.title == "Rechnung März")
        #expect(document.isInbox)
        #expect(document.source == .file)
        #expect(entity.title == "Rechnung März")
        #expect(entity.isInbox)
    }

    /// A given title is the new document's title, set after the import's commit.
    @Test func aGivenTitleIsTheNewDocumentsTitle() async throws {
        let container = try makeInMemoryContainer()
        let entity = try #require(
            try await Self.perform(
                AddFileIntent(
                    file: IntentFile(data: Self.pdf("Bescheid"), filename: "scan-0042.pdf"),
                    title: "  Steuerbescheid 2025 "),
                IntentTestSupport.services(container)))
        let document = try #require(try IntentTestSupport.documents(in: container).first)
        #expect(document.title == "Steuerbescheid 2025")
        #expect(entity.title == "Steuerbescheid 2025")
        #expect(entity.id == document.instanceID)
    }

    /// An image becomes a one-page PDF.
    @Test func anImageBecomesAOnePagePDF() async throws {
        let container = try makeInMemoryContainer()
        let entity = try #require(
            try await Self.perform(
                AddFileIntent(
                    file: IntentFile(
                        data: SyntheticImage.makePortraitPhoto(lines: ["Kassenbon"]), filename: "Kassenbon.jpg",
                        type: .jpeg)),
                IntentTestSupport.services(container)))
        let document = try #require(try IntentTestSupport.documents(in: container).first)
        #expect(entity.id == document.instanceID)
        #expect(document.pageCount == 1)
        #expect(document.source == .image)
        let data = try #require(document.file?.pdfData)
        #expect(data.starts(with: Data("%PDF".utf8)))
    }

    /// The same bytes again: no second document, the result is the existing one, and a given title is never applied
    /// to it (N6).
    @Test func aDuplicateReturnsTheExistingDocumentAndKeepsItsTitle() async throws {
        let container = try makeInMemoryContainer()
        let services = IntentTestSupport.services(container)
        let data = Self.pdf("Gleich")
        let first = try #require(
            try await Self.perform(AddFileIntent(file: IntentFile(data: data, filename: "Erste.pdf")), services))

        let again = try await Self.perform(
            AddFileIntent(file: IntentFile(data: data, filename: "Zweite.pdf"), title: "Ein anderer Titel"), services)

        let documents = try IntentTestSupport.documents(in: container)
        #expect(documents.count == 1)
        #expect(again?.id == first.id)
        #expect(documents.first?.title == "Erste")
        #expect(again?.title == "Erste")
    }

    /// The same bytes as a trashed document: no second document and no result, and the document stays in the trash
    /// with its title (N6).
    @Test func aDuplicateOfATrashedDocumentReturnsNothing() async throws {
        let container = try makeInMemoryContainer()
        let services = IntentTestSupport.services(container)
        let data = Self.pdf("Weg")
        let first = try #require(
            try await Self.perform(AddFileIntent(file: IntentFile(data: data, filename: "Alt.pdf")), services))
        try IntentTestSupport.trash(first.id, in: container)

        let again = try await Self.perform(
            AddFileIntent(file: IntentFile(data: data, filename: "Neu.pdf"), title: "Neu"), services)

        #expect(again == nil)
        let documents = try IntentTestSupport.documents(in: container)
        #expect(documents.count == 1)
        #expect(documents.first?.deletedAt != nil, "it stays in the trash")
        #expect(documents.first?.title == "Alt")
    }

    /// The same bytes as a document that has left the Trash (pklnx/dokumentum-legacy#16, part 1a, Q8): the file imports as a new document, the
    /// result is that document (only an import returns a new one, with the "Added" dialog; a trashed duplicate returns
    /// none) and the expired document stays as it was. The moment is 30 days after the move, fixed.
    @Test func theFileOfAnExpiredDocumentIsAddedAsANewDocument() async throws {
        let container = try makeInMemoryContainer()
        let data = Self.pdf("Abgelaufen")
        let first = try #require(
            try await Self.perform(
                AddFileIntent(file: IntentFile(data: data, filename: "Alt.pdf")), IntentTestSupport.services(container))
        )
        try IntentTestSupport.trash(first.id, in: container)
        let utc = try #require(TimeZone(identifier: "UTC"))
        let expired = TrashRetention.Moment.system(
            now: IntentTestSupport.trashedAt.addingTimeInterval(30 * 86_400), timeZone: utc)
        #expect(TrashRetention.standard.isExpired(deletedAt: IntentTestSupport.trashedAt, at: expired))

        let again = try #require(
            try await Self.perform(
                AddFileIntent(file: IntentFile(data: data, filename: "Neu.pdf"), title: "Neu"),
                IntentTestSupport.services(container, moment: expired)))

        #expect(again.id != first.id)
        #expect(again.title == "Neu", "a new document takes the given title")
        #expect(again.isInbox)
        let documents = try IntentTestSupport.documents(in: container)
        #expect(documents.count == 2)
        let old = try #require(documents.first { $0.instanceID == first.id })
        #expect(old.deletedAt == IntentTestSupport.trashedAt, "the expired document is not restored")
        #expect(old.title == "Alt")
        #expect(documents.first { $0.instanceID == again.id }?.deletedAt == nil)
    }

    /// An empty file, a file that is neither a PDF nor an image, and a password-protected PDF each throw the import's
    /// own message, and nothing is written.
    @Test(arguments: [
        ("leer.pdf", Data(), ImportFailure.empty),
        ("notizen.txt", Data("Nur Text".utf8), .unsupportedType),
        ("geheim.pdf", IntentTestSupport.passwordProtectedPDF(), .passwordProtected),
    ])
    func aFailureThrowsTheImportsMessage(fileName: String, data: Data, failure: ImportFailure) async throws {
        let container = try makeInMemoryContainer()
        let services = IntentTestSupport.services(container)
        let expected = AddFileError(message: ImportNoticeStrings.app.failureLine(fileName, failure))
        await #expect(throws: expected) {
            _ = try await Self.perform(AddFileIntent(file: IntentFile(data: data, filename: fileName)), services)
        }
        #expect(try IntentTestSupport.documents(in: container).isEmpty)
        #expect(String(localized: expected.localizedStringResource) == expected.message)
    }

    /// Add File and a picker import of the same bytes at the same time, on the app's one importer: one document. The
    /// intent's import is held just before its commit while the picker imports; it then finds the picker's document
    /// and returns it (the importer's commit rule).
    @Test func concurrentlyWithAPickerImportGivesOneDocument() async throws {
        let container = try makeInMemoryContainer()
        let importer = DocumentImporter(
            container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url)
        let services = IntentTestSupport.services(container, importer: importer)
        let data = Self.pdf("Gleichzeitig")
        let controller = ImportController(
            importer: importer, reader: StubReader(data: data),
            library: LibraryModel(source: StoreLibrarySource(container: container)))
        let held = Checkpoint()
        defer { held.release() }
        let environment = ProcessingEnvironment(defaultsSuite: nil, importWillCommit: { await held.pass() })

        let intent = Task {
            try await ProcessingEnvironment.$current.withValue(environment) {
                try await Self.perform(
                    AddFileIntent(file: IntentFile(data: data, filename: "Kurzbefehl.pdf")), services)
            }
        }
        await held.reached()
        let report = await controller.importFiles([URL(filePath: "/tmp/Auswahl.pdf")])
        held.release()
        let entity = try await intent.value

        let documents = try IntentTestSupport.documents(in: container)
        #expect(documents.count == 1)
        let id = try #require(documents.first?.instanceID)
        #expect(report.entries.map(\.outcome) == [.imported(instanceID: id)])
        #expect(entity?.id == id)
        #expect(documents.first?.title == "Auswahl")
    }

    /// Without services (the app has not launched) an intent throws "Dokumentum is not ready." instead of trapping.
    @Test func withoutServicesItIsNotReady() {
        #expect(throws: IntentServicesError.notReady) { try IntentServices.require(nil) }
    }
}
