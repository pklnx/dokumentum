import Foundation
import Testing

@testable import Dokumentum

/// The dialogs of the App Intents (pklnx/dokumentum-legacy#13, part 3; plan §6, review N6), in English and German ("du"): an `IntentDialog`'s
/// text is not readable, so the words come from this pure function and are checked here.
struct IntentDialogTextTests {
    private static let english = Locale(identifier: "en")
    private static let german = Locale(identifier: "de")

    @Test func addFileInEnglish() {
        #expect(
            IntentDialogText.addFile(.added(title: "Rechnung"), locale: Self.english)
                == "Added “Rechnung” to the Inbox.")
        #expect(
            IntentDialogText.addFile(.duplicate(title: "Rechnung"), locale: Self.english)
                == "“Rechnung” is already in the archive.")
        #expect(
            IntentDialogText.addFile(.duplicateInTrash(title: "Rechnung"), locale: Self.english)
                == "“Rechnung” is already in the archive, in the Trash.")
    }

    @Test func addFileInGerman() {
        #expect(
            IntentDialogText.addFile(.added(title: "Rechnung"), locale: Self.german)
                == "„Rechnung“ wurde zum Posteingang hinzugefügt.")
        #expect(
            IntentDialogText.addFile(.duplicate(title: "Rechnung"), locale: Self.german)
                == "„Rechnung“ ist bereits im Archiv.")
        #expect(
            IntentDialogText.addFile(.duplicateInTrash(title: "Rechnung"), locale: Self.german)
                == "„Rechnung“ ist bereits im Archiv, im Papierkorb.")
    }

    /// An empty stored title reads "Untitled document", as in the rows (N6); whitespace counts as empty.
    @Test func anEmptyTitleIsUntitled() {
        #expect(
            IntentDialogText.addFile(.duplicate(title: ""), locale: Self.english)
                == "“Untitled document” is already in the archive.")
        #expect(
            IntentDialogText.addFile(.duplicateInTrash(title: "  "), locale: Self.german)
                == "„Dokument ohne Titel“ ist bereits im Archiv, im Papierkorb.")
        #expect(
            IntentDialogText.addFile(.added(title: ""), locale: Self.german)
                == "„Dokument ohne Titel“ wurde zum Posteingang hinzugefügt.")
    }

    /// The count is of every match; over 50 the dialog says that only the first 50 are returned (N6).
    @Test func findInEnglish() {
        #expect(IntentDialogText.found(0, locale: Self.english) == "No documents found.")
        #expect(IntentDialogText.found(1, locale: Self.english) == "Found 1 document.")
        #expect(IntentDialogText.found(50, locale: Self.english) == "Found 50 documents.")
        #expect(IntentDialogText.found(60, locale: Self.english) == "Found 60 documents. Showing the first 50.")
    }

    @Test func findInGerman() {
        #expect(IntentDialogText.found(0, locale: Self.german) == "Keine Dokumente gefunden.")
        #expect(IntentDialogText.found(1, locale: Self.german) == "1 Dokument gefunden.")
        #expect(IntentDialogText.found(50, locale: Self.german) == "50 Dokumente gefunden.")
        #expect(
            IntentDialogText.found(60, locale: Self.german) == "60 Dokumente gefunden. Die ersten 50 werden angezeigt.")
    }

    /// "Showing the first 50." names the limit Find Documents applies.
    @Test func theLimitIsTheOneTheTextNames() {
        #expect(IntentDialogText.findLimit == 50)
        #expect(IntentDialogText.found(IntentDialogText.findLimit, locale: Self.english) == "Found 50 documents.")
        #expect(
            IntentDialogText.found(IntentDialogText.findLimit + 1, locale: Self.english).hasSuffix(
                "Showing the first 50."))
    }

    /// "Dokumentum is not ready.": the error of an intent that finds no app services.
    @Test func notReadyInEnglishAndGerman() {
        func text(_ locale: Locale) -> String {
            var resource = IntentServicesError.notReady.localizedStringResource
            resource.locale = locale
            return String(localized: resource)
        }
        #expect(text(Self.english) == "Dokumentum is not ready.")
        #expect(text(Self.german) == "Dokumentum ist nicht bereit.")
    }

    /// A text shown as it is is never looked up in the catalog: a title that is a key ("Inbox") stays as it is, and a
    /// `%` is not a format.
    @Test func aVerbatimTextIsNeverTranslated() {
        for title in ["Inbox", "50 % Rabatt %@ %lld", "Untitled document"] {
            var resource = LocalizedStringResource.verbatim(title)
            resource.locale = Self.german
            #expect(String(localized: resource) == title)
        }
    }
}
