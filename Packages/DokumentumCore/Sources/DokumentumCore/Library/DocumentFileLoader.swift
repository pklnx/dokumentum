import DokumentumKit
import Foundation
import SwiftData

/// Loads the PDF of one document, off the main actor (plan of pklnx/dokumentum-legacy#3, part 2): only the open document's file
/// is ever read, so a large PDF never loads on the main actor or with a list.
///
/// Each load uses a context of its own that ends with the load, so no context keeps the PDFs it loaded
/// registered. (A kept context did find a file another context saved later, measured on pklnx/dokumentum-legacy#44; memory is the
/// reason, not staleness.)
///
/// **Copies sharing an `instanceID`** (pklnx/dokumentum-legacy#344, part 1b-R of #32): the pick's file (`DocumentCopies`), the copy modified
/// last. On each device the pick is the other device's copy for about half the documents, and that copy's blobs arrive
/// later, so when the pick has no file, or a file without data, the first other copy, in pick order, with a file
/// with non-empty data gives it, as the exporter does. A second copy's file is read only then. When no copy has data,
/// the result is what the pick gave (`.noFile` or `.noData`).
public struct DocumentFileLoader: Sendable {
    public let container: ModelContainer

    public init(container: ModelContainer) {
        self.container = container
    }

    /// What the store has for the document with `instanceID`: no such document, no file yet, a file whose
    /// data has not arrived yet, or the data.
    @concurrent
    public func load(instanceID: UUID) async -> PDFLoadState {
        Self.read(instanceID: instanceID, in: container)
    }

    /// The same, synchronously, in a new context of `container` (the SQL tests record one thread).
    static func read(instanceID: UUID, in container: ModelContainer) -> PDFLoadState {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instanceID })
        let copies: [Document]
        do {
            copies = DocumentCopies.ordered(try context.fetch(descriptor))
        } catch {
            Log.store.error("Could not fetch a document's file: \(Log.code(of: error), privacy: .public)")
            return .noDocument
        }
        guard let pick = copies.first else { return .noDocument }
        let result = Self.state(of: pick)
        if case .data = result { return result }
        for other in copies.dropFirst() {
            if case .data(let data) = Self.state(of: other) { return .data(data) }
        }
        return result
    }

    /// What one row has: its data, or why it has none.
    private static func state(of document: Document) -> PDFLoadState {
        guard let file = document.file else { return .noFile }
        guard let data = file.pdfData, !data.isEmpty else { return .noData }
        return .data(data)
    }
}
