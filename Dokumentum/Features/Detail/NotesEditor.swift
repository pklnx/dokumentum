import DokumentumCore
import DokumentumKit
import SwiftUI

/// The notes as the editor holds them while the user types (pklnx/dokumentum-legacy#14, part 2): the document, the note it started from, and
/// the text. Every rule the editor shows is here, so `NotesEditingTests` checks them without a window.
struct NotesDraft: Equatable {
    let document: UUID
    /// The note as stored when the editor opened.
    let original: String
    var text: String

    init(document: UUID, notes: String) {
        self.document = document
        original = notes
        text = notes
    }

    /// The text as it would be stored (`NoteLimits.stored`).
    var stored: String { NoteLimits.stored(text) }

    /// Whether saving would change the stored note. Cancel asks first only then.
    var isChanged: Bool { stored != NoteLimits.stored(original) }

    /// Which cap the text exceeds, if any.
    var check: NoteLimits.Check { NoteLimits.check(stored) }

    /// The characters the counter shows.
    var characterCount: Int { stored.count }

    /// From `NoteLimits.counterThreshold` characters on, the counter shows.
    var showsCounter: Bool { characterCount >= NoteLimits.counterThreshold }

    /// Save is enabled for a change within both caps.
    var canSave: Bool { isChanged && check == .fits }
}

/// What a save through the library did to the editor.
enum NotesSaveResult: Equatable {
    /// Saved, or nothing to save, or the document is gone or trashed meanwhile (the panel shows what the store holds):
    /// the editor closes.
    case close
    /// The save failed and was rolled back: the editor stays open with the draft and says so.
    case failed
    /// Over a cap (another device's edit cannot cause this; the button is disabled): the editor stays open.
    case tooLong
}

extension NotesDraft {
    /// Saves the draft through `model` (`DocumentEditor.Change.notes`).
    @MainActor
    func save(with model: LibraryModel) -> NotesSaveResult {
        switch model.edit(.notes(text), of: document) {
        case .saved, .unchanged, .noDocument, .trashed, .noMetadata, .noDeadline, .serialNumberInUse,
            .serialNumberReserved, .invalidSerialNumber, .noSerialNumberLeft:
            .close
        case .tooLong: .tooLong
        case nil: model.canEdit ? .failed : .close
        }
    }
}

/// The notes editor (pklnx/dokumentum-legacy#14, part 2): plain text with Cancel and Save. On the iPhone a page pushed in the Info sheet's own
/// stack, on the Mac a sheet over the window. Cancel after a change asks "Discard Changes?". A line names the supported
/// Markdown; from 90 % of the character cap on a counter shows, and Save is disabled above either cap.
struct NotesEditor: View {
    let model: LibraryModel
    @State var draft: NotesDraft
    @State private var failure: NotesSaveResult?
    @State private var isAskingToDiscard = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content
            .navigationTitle("Notes")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden(true)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                        .accessibilityIdentifier(AccessibilityID.notesCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!draft.canSave)
                        .accessibilityIdentifier(AccessibilityID.notesSave)
                        #if os(macOS)
                            // The Mac sheet's confirmation button is the system accent otherwise (white on blue: 4.02:1); the
                            // iPhone's is system glass and stays (pklnx/dokumentum-legacy#458).
                            .tint(Color(.accentFill))
                        #endif
                }
            }
            .interactiveDismissDisabled(draft.isChanged)
            .confirmationDialog("Discard Changes?", isPresented: $isAskingToDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                    .accessibilityIdentifier(AccessibilityID.notesDiscard)
                Button("Keep Editing", role: .cancel) {}
                    .accessibilityIdentifier(AccessibilityID.notesKeepEditing)
            }
            .onChange(of: draft.text) { _, _ in
                if failure == .failed { failure = nil }
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $draft.text)
                .font(.body)
                .accessibilityLabel(Text("Notes"))
                .accessibilityIdentifier(AccessibilityID.notesText)
                #if os(macOS)
                    .frame(minWidth: 420, minHeight: 240)
                #endif
            // Verbatim: the asterisks and brackets show as typed, not formatted.
            Text(verbatim: Self.markdownHint)
                .font(.footnote)
                .accessibilityIdentifier(AccessibilityID.notesHint)
            if draft.showsCounter {
                Text("\(draft.characterCount) of \(NoteLimits.characters) characters")
                    .font(.footnote)
                    .monospacedDigit()
                    .accessibilityIdentifier(AccessibilityID.notesCounter)
            }
            switch draft.check {
            case .fits: EmptyView()
            case .tooManyCharacters:
                problem(
                    Text("Notes can have at most \(NoteLimits.characters) characters."),
                    identifier: AccessibilityID.notesTooManyCharacters)
            case .tooManyBytes:
                problem(Text("The notes are too long to save."), identifier: AccessibilityID.notesTooLong)
            }
            if failure == .failed {
                problem(Text("The notes could not be saved."), identifier: AccessibilityID.notesNotSaved)
            }
        }
        .padding()
    }

    /// One line under the editor, as the title's "could not be saved" line: the text in the primary colour, only the
    /// icon red.
    private func problem(_ text: Text, identifier: String) -> some View {
        Label {
            text
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    static let markdownHint = String(
        localized: "Supports Markdown: **bold**, *italic* and [links](https://…). Links open in your browser.",
        comment: "Notes editor: the line under the text. The Markdown shows as typed, not formatted.")

    private func cancel() {
        if draft.isChanged {
            isAskingToDiscard = true
        } else {
            dismiss()
        }
    }

    private func save() {
        let result = draft.save(with: model)
        if result == .close {
            dismiss()
        } else {
            failure = result
        }
    }
}
