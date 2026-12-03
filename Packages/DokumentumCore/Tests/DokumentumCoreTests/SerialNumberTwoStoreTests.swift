import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// No automatic renumbering (pklnx/dokumentum-legacy#14, part 3; plan §5, R3): two devices that assign the next number offline both give out
/// 42. Once both documents are in one store (the shape after sync), the collision is reported, and no code path
/// rewrites either number: a repair run, a processing queue run and a reload of the library leave both at 42.
@MainActor
struct SerialNumberTwoStoreTests {
    /// The document both devices had before they went offline: ASN 41.
    private static let shared = (id: UUID(), instanceID: UUID())

    /// One device's store on disk, with the shared document, and its own new import (pending, with a file and a text)
    /// that gets "Assign Next Number" offline. Returns the new document's `instanceID`.
    private func importAndAssign(_ title: String, in store: ProcessingStore) throws -> UUID {
        let context = store.container.mainContext
        let shared = Document(id: Self.shared.id, title: "Mietvertrag", createdAt: processingStart - 86_400)
        shared.instanceID = Self.shared.instanceID
        shared.archiveSerialNumber = 41
        shared.processingStateRaw = "done"
        context.insert(shared)
        try context.save()
        let id = try store.insert(title: title)
        #expect(try DocumentEditor(context: context).apply(.assignNextSerialNumber, to: id) == .saved)
        return id
    }

    /// Copies the document with `instanceID` from `source` into `target`, record and links, as the mirroring brings
    /// a record from the other device: the same `id` and `instanceID`, every field.
    private func copy(_ instanceID: UUID, from source: ProcessingStore, into target: ProcessingStore) throws {
        let from = try #require(try ProcessingStore.fetch(instanceID, in: ModelContext(source.container)))
        let context = ModelContext(target.container)
        let document = Document(id: from.id, title: from.title, createdAt: from.createdAt)
        document.instanceID = from.instanceID
        document.modifiedAt = from.modifiedAt
        document.archiveSerialNumber = from.archiveSerialNumber
        document.processingStateRaw = from.processingStateRaw
        context.insert(document)
        let file = DocumentFile(documentID: from.id, pdfData: from.file?.pdfData, createdAt: from.createdAt)
        context.insert(file)
        document.file = file
        let text = DocumentText(documentID: from.id, createdAt: from.createdAt)
        context.insert(text)
        document.text = text
        try context.save()
    }

    private func numbers(in store: ProcessingStore) throws -> [UUID: Int] {
        let documents = try ModelContext(store.container).fetch(FetchDescriptor<Document>())
        return Dictionary(uniqueKeysWithValues: documents.map { ($0.instanceID, $0.archiveSerialNumber) })
    }

    @Test func twoDevicesGiveOutTheSameNumberAndNothingRewritesIt() async throws {
        let iPhone = try ProcessingStore()
        let mac = try ProcessingStore()
        defer {
            iPhone.remove()
            mac.remove()
        }
        let fromIPhone = try importAndAssign("Stromrechnung", in: iPhone)
        let fromMac = try importAndAssign("Wasserrechnung", in: mac)
        #expect(try numbers(in: iPhone)[fromIPhone] == 42)
        #expect(try numbers(in: mac)[fromMac] == 42)

        // Sync: the iPhone's import arrives in the Mac's store.
        try copy(fromIPhone, from: iPhone, into: mac)
        let expected: [UUID: Int] = [Self.shared.instanceID: 41, fromIPhone: 42, fromMac: 42]
        #expect(try numbers(in: mac) == expected)

        // The collision is reported, each document naming the other.
        func collisions() throws -> SerialNumberCollisions {
            SerialNumberCollisions.of(try StoreLibrarySource.read(in: ModelContext(mac.container)).documents)
        }
        #expect(try collisions().others(of: fromIPhone).map(\.instanceID) == [fromMac])
        #expect(try collisions().others(of: fromMac).map(\.instanceID) == [fromIPhone])

        // A repair run, a queue run (both imports are pending) and a reload rewrite nothing.
        let report = try #require(
            await RepairRunner(modelContainer: mac.container, clock: { repairTime }, sightings: nil).run(
                hasCompletedImport: true, dedupe: .never))
        #expect(report.skipped.isEmpty)
        #expect(try numbers(in: mac) == expected)
        let run = await mac.queue(deviceA, clock: TestClock()).run()
        #expect(run.done == 2)
        #expect(try numbers(in: mac) == expected)
        let source = StoreLibrarySource(container: mac.container)
        let reloaded = source.snapshot().documents
        #expect(reloaded.filter { $0.serialNumber == SerialNumber(42) }.count == 2)
        #expect(try collisions().documents[try #require(SerialNumber(42))]?.count == 2)
        #expect(try numbers(in: mac) == expected)
    }
}
