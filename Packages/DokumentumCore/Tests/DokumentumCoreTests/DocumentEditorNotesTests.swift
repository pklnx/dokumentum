import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// Editing a document's notes (pklnx/dokumentum-legacy#14, part 2; plan §3): stored as typed with only the trailing whitespace cut, refused
/// over either cap of `NoteLimits`, refused for a trashed document, with the editor's usual rules (the same value
/// writes nothing, `touch()`, one save). The processing queue backs off after a note edit in its window.
@MainActor
struct DocumentEditorNotesTests {
    private static let created = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private static let edited = Date(timeIntervalSinceReferenceDate: 810_000_000)

    @MainActor private struct Library {
        let container: ModelContainer
        let editor: DocumentEditor
        let instanceID: UUID
        /// Counts the container's saves.
        let saves: TestSignal
        let observer: any NSObjectProtocol

        /// The document as the store holds it, read in a new context.
        func stored() throws -> Document {
            let instanceID = instanceID
            return try #require(
                try ModelContext(container).fetch(FetchDescriptor<Document>()).first { $0.instanceID == instanceID })
        }

        func apply(_ notes: String) throws -> DocumentEditor.Outcome {
            try editor.apply(.notes(notes), to: instanceID)
        }
    }

    private func makeLibrary(notes: String = "", trashed: Bool = false) throws -> Library {
        let container = try TestSupport.makeContainer()
        let document = Document(title: "Kfz-Versicherung", createdAt: Self.created)
        document.processingStateRaw = "done"
        document.notes = notes
        if trashed { document.deletedAt = Self.created }
        container.mainContext.insert(document)
        try container.mainContext.save()
        let saves = TestSignal()
        let observer = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: nil, queue: nil
        ) { notification in
            guard let saved = notification.object as? ModelContext, saved.container === container else { return }
            saves.fire()
        }
        return Library(
            container: container, editor: DocumentEditor(context: container.mainContext, now: { Self.edited }),
            instanceID: document.instanceID, saves: saves, observer: observer)
    }

    /// Markdown, line breaks and the whitespace inside stay byte for byte; the save touches `modifiedAt` once.
    @Test func aNoteSavesAndReopensUnchanged() throws {
        let library = try makeLibrary()
        defer { NotificationCenter.default.removeObserver(library.observer) }
        let note = "**SF 12** seit Januar\n\n  - [Portal](https://example.com/vertrag)\n*kursiv*  und `Code`"
        #expect(try library.apply(note) == .saved)
        let stored = try library.stored()
        #expect(stored.notes == note)
        #expect(stored.modifiedAt == Self.edited)
        #expect(stored.title == "Kfz-Versicherung")
        #expect(library.saves.count == 1)
        #expect(!library.editor.context.hasChanges)
    }

    /// Only the trailing whitespace and newlines are cut; leading ones stay. A blank note is `""`.
    @Test func trailingWhitespaceIsCutAndBlankBecomesEmpty() throws {
        let library = try makeLibrary(notes: "alt")
        defer { NotificationCenter.default.removeObserver(library.observer) }
        #expect(try library.apply("  Zeile 1\nZeile 2 \n\n\t ") == .saved)
        #expect(try library.stored().notes == "  Zeile 1\nZeile 2")
        #expect(try library.apply(" \n\t\n") == .saved)
        #expect(try library.stored().notes == "")
    }

    /// The same note, also with trailing whitespace added, writes nothing and does not save.
    @Test func anEqualNoteIsUnchanged() throws {
        let library = try makeLibrary(notes: "Garantie bis März")
        defer { NotificationCenter.default.removeObserver(library.observer) }
        #expect(try library.apply("Garantie bis März") == .unchanged)
        #expect(try library.apply("Garantie bis März \n") == .unchanged)
        #expect(library.saves.count == 0)
        #expect(try library.stored().modifiedAt == Self.created)
    }

    /// Over either cap, the edit is refused and the store keeps the old note. The caps apply after the trailing
    /// whitespace is cut, so a note at the cap with trailing newlines saves.
    @Test func overACapIsRefused() throws {
        let library = try makeLibrary(notes: "alt")
        defer { NotificationCenter.default.removeObserver(library.observer) }
        let atCap = String(repeating: "a", count: NoteLimits.characters)
        #expect(try library.apply(atCap + "b") == .tooLong)
        // Within the character cap, over the byte cap: one "e" with 40 combining accents is one character.
        let stacked = String(repeating: "e" + String(repeating: "\u{0301}", count: 40), count: 1_000)
        #expect(stacked.count <= NoteLimits.characters && stacked.utf8.count > NoteLimits.utf8Bytes)
        #expect(try library.apply(stacked) == .tooLong)
        #expect(library.saves.count == 0)
        #expect(try library.stored().notes == "alt")
        #expect(try library.apply(atCap + "\n\n") == .saved)
        #expect(try library.stored().notes == atCap)
    }

    @Test func aTrashedDocumentRefuses() throws {
        let library = try makeLibrary(notes: "alt", trashed: true)
        defer { NotificationCenter.default.removeObserver(library.observer) }
        #expect(try library.apply("neu") == .trashed)
        #expect(try library.stored().notes == "alt")
        #expect(library.saves.count == 0)
    }

    /// A failed save is rolled back: nothing of the note stays pending.
    @Test func aFailedSaveIsRolledBack() throws {
        let library = try makeLibrary(notes: "alt")
        defer { NotificationCenter.default.removeObserver(library.observer) }
        struct Failed: Error {}
        let failing = DocumentEditor(context: library.container.mainContext, save: { _ in throw Failed() })
        #expect(throws: Failed.self) { try failing.apply(.notes("neu"), to: library.instanceID) }
        #expect(!library.container.mainContext.hasChanges)
        #expect(try library.stored().notes == "alt")
    }
}

/// The processing queue against a note edit in its window (pklnx/dokumentum-legacy#14, part 2; `RowState.DocumentRow.notes`, part 1): the edit
/// saves only the note, without `touch()`, so only the note's own comparison can make the queue back off. The note
/// stays, and the next run completes the document.
struct ProcessingQueueNotesTests {
    @Test(arguments: [ProcessingQueue.Write.claim, .result])
    func aNoteEditInTheWindowStaysAndTheNextRunCompletes(write: ProcessingQueue.Write) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id =
            write == .claim
            ? try store.insert(title: "Original")
            : try store.insert(title: "Original", device: deviceA, claimedAt: processingStart)
        let before = try store.row(id)
        let modifiedAt = try modified(id, in: store)
        let done = Mutex(false)
        let hooks = ProcessingQueue.Hooks(beforeCheck: { kind in
            guard kind == write,
                done.withLock({ done in
                    defer { done = true }
                    return !done
                })
            else { return }
            try store.edit(id) { document, _ in document.notes = "Notiz im Fenster" }
        })
        let queue = store.queue(deviceA, clock: clock, hooks: hooks)

        let first = await queue.run()
        #expect(first.backedOff == 1)
        #expect(first.saves == 0, "the queue saved nothing in that run")
        #expect(try notes(id, in: store) == "Notiz im Fenster")
        #expect(try modified(id, in: store) == modifiedAt, "the edit did not touch modifiedAt")
        #expect(try store.row(id).stateRaw == before.stateRaw)

        let next = await queue.run()
        #expect(next.done == 1)
        #expect(try store.row(id).stateRaw == "done")
        #expect(try notes(id, in: store) == "Notiz im Fenster")
    }

    private func notes(_ id: UUID, in store: ProcessingStore) throws -> String {
        try #require(try ProcessingStore.fetch(id, in: ModelContext(store.container))).notes
    }

    private func modified(_ id: UUID, in store: ProcessingStore) throws -> Date {
        try #require(try ProcessingStore.fetch(id, in: ModelContext(store.container))).modifiedAt
    }
}
