import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The documents the background tasks wait for (plan of pklnx/dokumentum-legacy#6, part 5): `pending`, `processing` and `classify` (#1,
/// review N2), not trashed, each `instanceID` once.
@MainActor
struct OpenDocumentsTests {
    /// A copy (`instanceID`) gets the explicit `token` and `modifiedAt` the test names, so the pick is known (pklnx/dokumentum-legacy#339): the
    /// copy modified last is the pick.
    @discardableResult
    private func insert(
        _ state: ProcessingState, trashed: Bool = false, instanceID: UUID? = nil, token: Int? = nil,
        modifiedAt: TimeInterval? = nil, in context: ModelContext
    ) -> Document {
        let document = Document(title: "")
        if let instanceID { document.instanceID = instanceID }
        if let token { document.tiebreaker = copyToken(token) }
        if let modifiedAt { document.modifiedAt = Date(timeIntervalSinceReferenceDate: modifiedAt) }
        document.processingState = state
        if trashed { document.deletedAt = Date() }
        context.insert(document)
        return document
    }

    @Test func itCountsPendingAndProcessingDocumentsThatAreNotTrashed() throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let pending = insert(.pending, in: context)
        let processing = insert(.processing, in: context)
        let done = insert(.done, in: context)
        let failed = insert(.failed, in: context)
        let trashed = insert(.pending, trashed: true, in: context)
        // A copy that shares the pending document's `instanceID` counts once.
        insert(.pending, instanceID: pending.instanceID, token: 2, modifiedAt: 800_000_100, in: context)
        try context.save()

        #expect(try OpenDocuments.count(in: container) == 2)
        let all: Set = [
            pending.instanceID, processing.instanceID, done.instanceID, failed.instanceID, trashed.instanceID,
        ]
        #expect(try OpenDocuments.count(in: container, among: all) == 2)
        #expect(try OpenDocuments.count(in: container, among: [done.instanceID, UUID()]) == 0, "a gone one is open")
        #expect(try OpenDocuments.count(in: container, among: [processing.instanceID]) == 1)
        #expect(try OpenDocuments.count(in: container, among: []) == 0)
    }

    /// A document counts only if its **pick** is open (pklnx/dokumentum-legacy#339, test 3): the copy modified last. A hidden open copy adds no
    /// work, a done hidden copy hides nothing, and a trashed pick is a trashed document whatever its other copy says.
    /// The hidden copy has the smaller token and is inserted first, the pick the larger and second.
    @Test func itCountsByThePickOfEachDocument() throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let (hiddenOpen, openPick, trashedPick) = (UUID(), UUID(), UUID())
        insert(.pending, instanceID: hiddenOpen, token: 1, modifiedAt: 800_000_100, in: context)
        insert(.done, instanceID: hiddenOpen, token: 2, modifiedAt: 800_000_200, in: context)
        insert(.done, instanceID: openPick, token: 1, modifiedAt: 800_000_100, in: context)
        insert(.processing, instanceID: openPick, token: 2, modifiedAt: 800_000_200, in: context)
        insert(.pending, instanceID: trashedPick, token: 1, modifiedAt: 800_000_100, in: context)
        insert(.pending, trashed: true, instanceID: trashedPick, token: 2, modifiedAt: 800_000_200, in: context)
        try context.save()

        #expect(try OpenDocuments.count(in: container) == 1)
        #expect(try OpenDocuments.count(in: container, among: [hiddenOpen]) == 0)
        #expect(try OpenDocuments.count(in: container, among: [openPick]) == 1)
        #expect(try OpenDocuments.count(in: container, among: [trashedPick]) == 0)
        #expect(try OpenDocuments.count(in: container, among: [hiddenOpen, openPick, trashedPick]) == 1)
    }

    /// A document waiting for the classification step is open work for a background task (#1, review N2); one in a
    /// state of a newer build (`unknown`) is not, since this build never touches it.
    @Test func itCountsDocumentsWaitingForClassification() throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let classify = insert(.classify, in: context)
        let trashed = insert(.classify, trashed: true, in: context)
        let newer = insert(.done, in: context)
        newer.processingStateRaw = "a-state-of-a-newer-build"
        try context.save()

        #expect(try OpenDocuments.count(in: container) == 1)
        #expect(try OpenDocuments.count(in: container, among: [classify.instanceID]) == 1)
        #expect(try OpenDocuments.count(in: container, among: [trashed.instanceID, newer.instanceID]) == 0)
    }

    /// It reads what another context saved, as the queue's result writes.
    @Test func itSeesAnotherContextsSave() throws {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let document = insert(.pending, in: context)
        try context.save()
        #expect(try OpenDocuments.count(in: container, among: [document.instanceID]) == 1)

        document.processingState = .done
        try context.save()
        #expect(try OpenDocuments.count(in: container, among: [document.instanceID]) == 0)
    }
}
