import DokumentumCore
import Foundation
import Testing

@testable import Dokumentum

/// The refused-store screen's words, in English and German (pklnx/dokumentum-legacy#54, PR B; plan §4): every key, one body for `unreadable` on
/// both platforms, the "ready" text and the close button per platform, and the intents' error. The texts are the
/// maintainer's to approve.
@MainActor
struct StoreRefusedTextTests {
    private func rendered(_ resource: LocalizedStringResource, _ identifier: String) -> String {
        var resource = resource
        resource.locale = Locale(identifier: identifier)
        return String(localized: resource)
    }

    private func both(_ resource: LocalizedStringResource) -> (en: String, de: String) {
        (rendered(resource, "en"), rendered(resource, "de"))
    }

    /// T13. Every text has its English and its German words. Counter-proofs: change one German word → that row fails; add
    /// an unlock sentence to the `unreadable` body → its row fails.
    @Test func everyTextHasItsEnglishAndGermanWords() {
        #if os(macOS)
            let ready = (
                "Quit Dokumentum and open it again.", "Beende Dokumentum und öffne es erneut.", "Quit Dokumentum",
                "Dokumentum beenden"
            )
        #else
            let ready = (
                "Close Dokumentum and open it again.", "Schließe Dokumentum und öffne es erneut.", "Close Dokumentum",
                "Dokumentum schließen"
            )
        #endif
        let expected: [(String, LocalizedStringResource, String, String)] = [
            (
                "tooNew.title", StoreRefusedText.title(.tooNew), "Dokumentum needs an update",
                "Dokumentum muss aktualisiert werden"
            ),
            (
                "tooNew.body", StoreRefusedText.body(.tooNew),
                "Your archive was saved by a newer version of Dokumentum. This version cannot open it without losing data, so it leaves the archive untouched. Update Dokumentum to continue.",
                "Dein Archiv wurde von einer neueren Version von Dokumentum gespeichert. Diese Version kann es nicht ohne Datenverlust öffnen und lässt es deshalb unverändert. Aktualisiere Dokumentum, um fortzufahren."
            ),
            (
                "incompatible.title", StoreRefusedText.title(.incompatible), "Your archive can't be opened",
                "Dein Archiv kann nicht geöffnet werden"
            ),
            (
                "incompatible.body", StoreRefusedText.body(.incompatible),
                "Dokumentum could not safely read your archive, so it did not open it and changed nothing. If this keeps happening, update Dokumentum.",
                "Dokumentum konnte dein Archiv nicht sicher lesen, hat es deshalb nicht geöffnet und nichts verändert. Wenn das Problem weiterhin besteht, aktualisiere Dokumentum."
            ),
            (
                "unreadable.title", StoreRefusedText.title(.unreadable), "Your archive can't be read",
                "Dein Archiv kann nicht gelesen werden"
            ),
            (
                "unreadable.body", StoreRefusedText.body(.unreadable),
                "Dokumentum could not read your archive, so it did not open it and changed nothing.",
                "Dokumentum konnte dein Archiv nicht lesen, hat es deshalb nicht geöffnet und nichts verändert."
            ),
            ("tryAgain", StoreRefusedText.tryAgain, "Try Again", "Erneut versuchen"),
            (
                "stillUnreadable", StoreRefusedText.stillUnreadable, "Your archive still can't be read.",
                "Dein Archiv kann weiterhin nicht gelesen werden."
            ),
            (
                "ready.title", StoreRefusedText.readyTitle, "Your archive can be opened now",
                "Dein Archiv kann jetzt geöffnet werden"
            ),
            ("ready.body", StoreRefusedText.readyBody, ready.0, ready.1),
            ("close", StoreRefusedText.close, ready.2, ready.3),
            (
                "intent error", IntentServicesError.storeRefused.localizedStringResource,
                "Dokumentum can't open your archive. Open Dokumentum to see why.",
                "Dokumentum kann dein Archiv nicht öffnen. Öffne Dokumentum, um den Grund zu sehen."
            ),
        ]
        for (key, resource, english, german) in expected {
            let words = both(resource)
            #expect(words.en == english, "\(key) (en)")
            #expect(words.de == german, "\(key) (de)")
        }
    }

    /// Decision 1: the `unreadable` body is one text for both platforms, with no unlock sentence; the other texts
    /// differ only where the platform's words do. No `#if os` selects the body.
    @Test func theUnreadableBodyHasNoUnlockSentence() {
        for locale in ["en", "de"] {
            let body = rendered(StoreRefusedText.body(.unreadable), locale).lowercased()
            #expect(!body.contains("unlock"), "\(locale)")
            #expect(!body.contains("entsperr"), "\(locale)")
        }
    }
}
