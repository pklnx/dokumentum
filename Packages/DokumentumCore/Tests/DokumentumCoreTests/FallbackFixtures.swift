import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

struct FallbackFixtures: Sendable {
    let folder: URL
    let fallbackURL: URL
    let primary: ModelContainer
    let fallback: ModelContainer
    let record: FallbackTakeoverRecordStore

    init(recordHooks: FallbackTakeoverRecordStore.Hooks = .init()) throws {
        folder = try TestSupport.makeTemporaryDirectory()
        fallbackURL = folder.appending(path: "Dokumentum-local.store")
        primary = try TestSupport.makeContainerOnDisk(at: folder.appending(path: "Primary.store"))
        fallback = try TestSupport.makeContainerOnDisk(at: fallbackURL)
        record = FallbackTakeoverRecordStore(fallbackURL: fallbackURL, hooks: recordHooks)
    }

    var stores: FallbackTakeoverRecordStore.Stores {
        get throws {
            try .init(
                fallback: #require(ArchiveStore.storeIdentifier(of: fallback)),
                archive: #require(ArchiveStore.storeIdentifier(of: primary)))
        }
    }

    func inspect() async throws -> FallbackArchive.Holding {
        let result = await FallbackArchive.inspect(
            fallbackURL: fallbackURL, primary: primary, record: record,
            opener: { configuration in
                #expect(configuration.cloudKitContainerIdentifier == nil)
                return TestSupport.keepAlive(try ArchiveStore.open(configuration))
            })
        return try #require(result.holding)
    }

    func takeOver(_ holding: FallbackArchive.Holding, hooks: FallbackArchive.Hooks = .init()) async
        -> FallbackTakeoverReport
    {
        await FallbackArchive.takeOver(holding, into: primary, deviceID: "TEST", gate: { .open }, hooks: hooks)
    }

    @discardableResult
    static func seed(_ instance: Int, in container: ModelContainer, trash: Bool = false, title: String = "Fallback")
        throws -> UUID
    {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let document = Document(id: uuid(instance + 1000), title: title, createdAt: at(instance))
        document.instanceID = uuid(instance)
        document.processingStateRaw = "done"
        document.notes = "Unique note \(instance)"
        document.originalFileName = "Synthetic-\(instance).pdf"
        let pdf = TestPDF.make(pages: ["Synthetic fallback \(instance)"])
        document.contentHash = ContentHash.sha256(pdf)
        document.fileSize = pdf.count
        document.pageCount = 1
        document.textSourceRaw = "pdf"
        if trash { document.deletedAt = at(100) }
        context.insert(document)
        let file = DocumentFile(documentID: document.id, pdfData: pdf, createdAt: document.createdAt)
        file.id = uuid(instance + 2000)
        file.instanceID = uuid(instance + 3000)
        context.insert(file)
        document.file = file
        let text = DocumentText(
            documentID: document.id, extractedText: "Unique text \(instance)", createdAt: document.createdAt)
        text.id = uuid(instance + 4000)
        text.instanceID = uuid(instance + 5000)
        context.insert(text)
        document.text = text
        try context.save()
        return document.instanceID
    }

    static func documents(_ container: ModelContainer) throws -> [Document] {
        try ModelContext(container).fetch(FetchDescriptor<Document>())
    }

    static func edit(_ instance: UUID, in container: ModelContainer, _ body: (Document) -> Void) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let document = try #require(
            DocumentCopies.pick(
                try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instance }))))
        body(document)
        try context.save()
    }

    static let entry = FallbackTakeoverRecord.Entry(
        fingerprint: String(repeating: "a", count: 64), kind: .inserted, target: uuid(1))
}
