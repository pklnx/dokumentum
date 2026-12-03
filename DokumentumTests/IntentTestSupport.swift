import AppIntents
import CoreGraphics
import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import UniformTypeIdentifiers

@testable import Dokumentum

/// The App Intents' tests (pklnx/dokumentum-legacy#13, part 3) run `perform()` through the task-local `IntentServices.override` against an
/// in-memory container: never through Shortcuts, Siri or the system, so nothing is donated or registered.
@MainActor
enum IntentTestSupport {
    /// The fixed moment the intents' importer reads the Trash's retention at (pklnx/dokumentum-legacy#16, part 1a): 2026-11-15 12:00 UTC. `trash`
    /// moves documents 10 days before it, so they are in the Trash whatever day the tests run.
    nonisolated static let now = Date(timeIntervalSince1970: 1_794_744_000)
    nonisolated static let trashedAt = now.addingTimeInterval(-10 * 86_400)
    nonisolated static let moment = TrashRetention.Moment.system(now: now, timeZone: TimeZone(identifier: "UTC")!)

    /// Services on `container`: the app's importer, reading the retention at `moment` (the fixed one by default), a
    /// search index that is not started (tests that search pass their own) and a router of their own.
    static func services(
        _ container: ModelContainer, importer: (any DocumentImporting)? = nil, searcher: (any DocumentSearching)? = nil,
        router: DocumentRouter = DocumentRouter(), moment: TrashRetention.Moment = IntentTestSupport.moment
    ) -> IntentServices {
        IntentServices(
            container: container,
            importer: importer
                ?? DocumentImporter(
                    container: container, deviceID: "DEVICE-A", moment: { moment }, buildRoot: TestStagingRoot.build.url
                ),
            searcher: searcher ?? SearchIndexer(container: container), router: router)
    }

    /// Runs `body` with `services` as the intents' services.
    static func run<R>(_ services: IntentServices, _ body: () async throws -> R) async rethrows -> R {
        try await IntentServices.$override.withValue(services) { try await body() }
    }

    /// Every document of the store, copies included.
    static func documents(in container: ModelContainer) throws -> [Document] {
        try ModelContext(container).fetch(FetchDescriptor<Document>())
    }

    /// A document with only metadata (no file, no text), saved: for searches by title and the copies.
    @discardableResult
    static func insertDocument(
        in container: ModelContainer, title: String, instanceID: UUID = UUID(), createdAt: Date,
        documentDate: Date? = nil, isInbox: Bool = true, trashed: Bool = false, modifiedAt: Date? = nil,
        tiebreaker: UUID? = nil
    ) throws -> UUID {
        let context = container.mainContext
        let document = Document(id: UUID(), title: title, createdAt: createdAt)
        document.instanceID = instanceID
        if let modifiedAt { document.modifiedAt = modifiedAt }
        if let tiebreaker { document.tiebreaker = tiebreaker }
        document.documentDate = documentDate ?? createdAt
        document.isInbox = isInbox
        if trashed { document.deletedAt = createdAt }
        context.insert(document)
        try context.save()
        return instanceID
    }

    /// Moves the documents with `instanceID` to the trash at `trashedAt`, 10 days before the fixed `moment`.
    static func trash(_ instanceID: UUID, in container: ModelContainer) throws {
        let context = container.mainContext
        for document in try context.fetch(FetchDescriptor<Document>()) where document.instanceID == instanceID {
            document.deletedAt = trashedAt
        }
        try context.save()
    }

    /// A one-page PDF that needs a password to open (the importer refuses it, PQ9).
    nonisolated static func passwordProtectedPDF() -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: SyntheticPDF.pageSize)
        let info: [CFString: Any] = [
            kCGPDFContextUserPassword: "secret", kCGPDFContextOwnerPassword: "secret-owner",
        ]
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary)
        else { return Data() }
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
