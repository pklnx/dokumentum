import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// Notes in the info panel (pklnx/dokumentum-legacy#14, part 2; plan §3): the rendering and its link rule (`NoteText`), the editor's rules
/// (`NotesDraft`: the counter, the caps, Cancel's question) and its save through the library. In-memory stores only.
@MainActor
struct NotesEditingTests {
    private static let carInsurance = FixtureCatalog.documentID(7)
    private static let electricityBill = FixtureCatalog.documentID(1)

    // MARK: Rendering

    /// A Markdown link and a bare URL are links; `javascript:` and `file:` are plain text, in a Markdown link and bare.
    @Test func onlyWebAndMailLinksAreLinks() throws {
        let text = NoteText.attributed(
            """
            Siehe [x](https://a.example/pfad) und https://b.example oder mail@c.example.
            [Böse](javascript:alert(1)) [Datei](file:///etc/hosts) javascript:alert(2) file:///etc/passwd
            """)
        let links = NoteText.links(in: text)
        #expect(links.map { $0.text } == ["x", "https://b.example", "mail@c.example"])
        #expect(
            links.map { $0.url.absoluteString } == [
                "https://a.example/pfad", "https://b.example", "mailto:mail@c.example",
            ])
        #expect(!links.contains { ["javascript", "file"].contains($0.url.scheme?.lowercased() ?? "") })
        // A refused link keeps its text.
        let plain = String(text.characters)
        #expect(plain.contains("Böse") && plain.contains("Datei") && plain.contains("javascript:alert(2)"))
    }

    /// Inline Markdown formats; line breaks stay; a heading shows as typed.
    @Test func inlineMarkdownFormatsAndLineBreaksStay() {
        let text = NoteText.attributed("**fett** und *kursiv*\n# Keine Überschrift\n`Code`")
        #expect(String(text.characters) == "fett und kursiv\n# Keine Überschrift\nCode")
        let bold = text.runs.first { String(text[$0.range].characters) == "fett" }
        #expect(bold?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        let code = text.runs.first { String(text[$0.range].characters) == "Code" }
        #expect(code?.inlinePresentationIntent?.contains(.code) == true)
    }

    /// The `openURL` filter: the same rule as the rendering, for any URL a link could carry.
    @Test func theOpenURLFilterRefusesOtherSchemes() throws {
        for allowed in ["https://a.example", "http://a.example", "mailto:mail@c.example", "HTTPS://A.EXAMPLE"] {
            #expect(NoteText.opens(try #require(URL(string: allowed))), "\(allowed)")
        }
        for refused in ["javascript:alert(1)", "file:///etc/hosts", "dokumentum://document/1", "data:text/html,x"] {
            #expect(!NoteText.opens(try #require(URL(string: refused))), "\(refused)")
        }
    }

    /// When the parser fails, the note shows as plain text, its bare links still links; never an empty section.
    @Test func unparsableMarkdownShowsAsPlainText() {
        struct Unparsable: Error {}
        let note = "**nicht fett** https://b.example"
        let text = NoteText.attributed(note, parse: { _ in throw Unparsable() })
        #expect(String(text.characters) == note)
        #expect(NoteText.links(in: text).map { $0.text } == ["https://b.example"])
    }

    // MARK: The editor's rules

    /// Cancel asks only after a change of what would be stored; trailing whitespace alone is no change.
    @Test func cancelAsksOnlyAfterAChange() {
        var draft = NotesDraft(document: Self.carInsurance, notes: "Garantie")
        #expect(!draft.isChanged)
        #expect(!draft.canSave)
        draft.text = "Garantie \n"
        #expect(!draft.isChanged)
        draft.text = "Garantie bis März"
        #expect(draft.isChanged)
        #expect(draft.canSave)
    }

    /// Discarding saves nothing: the store keeps the note, and the panel shows it.
    @Test func discardLeavesTheStoreUnchanged() throws {
        let (model, container) = try makeModel()
        // Not in the Inbox, where the library starts.
        model.selection = .all
        model.selectedDocumentID = Self.carInsurance
        var draft = NotesDraft(document: Self.carInsurance, notes: FixtureCatalog.carInsuranceNote)
        draft.text = "Etwas anderes"
        #expect(draft.isChanged)
        // Discard Changes closes the editor without a save.
        #expect(!container.mainContext.hasChanges)
        #expect(try storedNotes(Self.carInsurance, in: container) == FixtureCatalog.carInsuranceNote)
        #expect(model.selectedDocument?.notes == FixtureCatalog.carInsuranceNote)
    }

    /// The counter shows from 90 % of the character cap on; Save is disabled above either cap.
    @Test func theCounterAndTheCaps() {
        var draft = NotesDraft(document: Self.carInsurance, notes: "")
        draft.text = String(repeating: "a", count: NoteLimits.counterThreshold - 1)
        #expect(!draft.showsCounter)
        draft.text = String(repeating: "a", count: NoteLimits.counterThreshold)
        #expect(draft.showsCounter)
        #expect(draft.characterCount == NoteLimits.counterThreshold)
        draft.text = String(repeating: "a", count: NoteLimits.characters)
        #expect(draft.check == .fits)
        #expect(draft.canSave)
        draft.text += "b"
        #expect(draft.check == .tooManyCharacters)
        #expect(!draft.canSave)
        // Within the character cap, over the byte cap.
        draft.text = String(repeating: "e" + String(repeating: "\u{0301}", count: 40), count: 1_000)
        #expect(draft.check == .tooManyBytes)
        #expect(!draft.canSave)
    }

    // MARK: Saving

    /// A save shows the note in the panel at once, and the store holds it.
    @Test func aSaveShowsTheNoteAtOnce() throws {
        let (model, container) = try makeModel()
        model.selectedDocumentID = Self.electricityBill
        var draft = NotesDraft(document: Self.electricityBill, notes: "")
        draft.text = "Zählerstand **4711**, [Portal](https://example.com/strom)\n"
        #expect(draft.save(with: model) == .close)
        #expect(model.selectedDocument?.notes == "Zählerstand **4711**, [Portal](https://example.com/strom)")
        #expect(
            try storedNotes(Self.electricityBill, in: container)
                == "Zählerstand **4711**, [Portal](https://example.com/strom)")
    }

    /// A failed save keeps the draft and says so; the store keeps the old note and nothing stays pending.
    @Test func aFailedSaveKeepsTheDraft() throws {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        let model = LibraryModel(source: FailingNotesSource(store: StoreLibrarySource(container: container)))
        // Not in the Inbox, where the library starts.
        model.selection = .all
        model.selectedDocumentID = Self.carInsurance
        var draft = NotesDraft(document: Self.carInsurance, notes: FixtureCatalog.carInsuranceNote)
        draft.text = "Neue Notiz"
        #expect(draft.save(with: model) == .failed)
        #expect(draft.text == "Neue Notiz")
        #expect(!container.mainContext.hasChanges)
        #expect(try storedNotes(Self.carInsurance, in: container) == FixtureCatalog.carInsuranceNote)
        #expect(model.selectedDocument?.notes == FixtureCatalog.carInsuranceNote)
    }

    /// The seeded sample's note reaches the library row.
    @Test func theSampleNoteIsSeeded() throws {
        let (model, _) = try makeModel()
        model.selection = .all
        #expect(model.documents.first { $0.instanceID == Self.carInsurance }?.notes == FixtureCatalog.carInsuranceNote)
        #expect(model.documents.filter { !$0.notes.isEmpty }.count == 1)
    }

    // MARK: Helpers

    private func makeModel() throws -> (LibraryModel, ModelContainer) {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        return (LibraryModel(source: StoreLibrarySource(container: container)), container)
    }

    private func storedNotes(_ instanceID: UUID, in container: ModelContainer) throws -> String {
        try #require(
            try ModelContext(container).fetch(FetchDescriptor<Document>()).first { $0.instanceID == instanceID }
        ).notes
    }
}

private struct NotesSaveFailed: Error {}

/// The store's library with an editor whose saves fail (a full disk, a store error).
private struct FailingNotesSource: LibrarySource {
    let store: StoreLibrarySource

    var changes: AsyncStream<Void> { store.changes }

    @MainActor func snapshot() -> LibrarySnapshot { store.snapshot() }

    func loadPDF(instanceID: UUID) async -> PDFLoadState { await store.loadPDF(instanceID: instanceID) }

    @MainActor var editor: DocumentEditor? {
        DocumentEditor(context: store.container.mainContext, save: { _ in throw NotesSaveFailed() })
    }
}
