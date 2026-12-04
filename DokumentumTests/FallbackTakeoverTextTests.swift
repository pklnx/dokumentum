import DokumentumCore
import Foundation
import Testing

@testable import Dokumentum

/// The take-over bar's words, in English and German (pklnx/dokumentum-legacy#54 item 11, part 2; plan §3, "Strings", A7): every text of the
/// plan's table, each plural form, and the result's sentences in their order. The texts are the maintainer's to
/// approve with the `takeover-*` screenshots.
@MainActor
struct FallbackTakeoverTextTests {
    private func rendered(_ resource: LocalizedStringResource, _ identifier: String) -> String {
        var resource = resource
        resource.locale = Locale(identifier: identifier)
        return String(localized: resource)
    }

    /// A7. Every text in English and German, with both plural forms where a count stands in the sentence.
    /// Counter-proof: remove one German entry (or change one word) in the catalog → its row fails.
    @Test func everyTextHasItsEnglishAndGermanWords() {
        typealias T = FallbackTakeoverText
        let expected: [(String, LocalizedStringResource, String, String)] = [
            (
                "notice one", T.notice(1),
                "This device has a separate archive with 1 document that is not in your main archive.",
                "Auf diesem Gerät gibt es ein separates Archiv mit 1 Dokument, das nicht in deinem Hauptarchiv ist."
            ),
            (
                "notice other", T.notice(7),
                "This device has a separate archive with 7 documents that are not in your main archive.",
                "Auf diesem Gerät gibt es ein separates Archiv mit 7 Dokumenten, die nicht in deinem Hauptarchiv sind."
            ),
            (
                "about syncing", T.about(syncs: true),
                "Documents you take over are added to your main archive, sync to iCloud and use storage there.",
                "Übernommene Dokumente kommen in dein Hauptarchiv, werden mit iCloud synchronisiert und belegen dort Speicher."
            ),
            (
                "about local", T.about(syncs: false), "Documents you take over are added to your main archive.",
                "Übernommene Dokumente kommen in dein Hauptarchiv."
            ),
            (
                "waiting", T.waitingForImport, "Wait until iCloud has finished syncing. Then you can take them over.",
                "Warte, bis iCloud fertig abgeglichen hat. Dann kannst du sie übernehmen."
            ),
            (
                "no account", T.noAccount, "Sign in to iCloud to take them over.",
                "Melde dich bei iCloud an, um sie zu übernehmen."
            ),
            (
                "unavailable", T.unavailable, "iCloud is not available. You can take them over once it is available.",
                "iCloud ist nicht verfügbar. Sobald es verfügbar ist, kannst du sie übernehmen."
            ),
            (
                "import busy", T.importBusy, "Close the archive import first. Then you can take them over.",
                "Schließe zuerst den Archiv-Import. Dann kannst du sie übernehmen."
            ),
            ("button", T.takeOver, "Take Over", "Übernehmen"),
            ("preparing", T.preparing, "Preparing to take over…", "Übernahme wird vorbereitet …"),
            ("preparing, no progress", T.progress(nil), "Preparing to take over…", "Übernahme wird vorbereitet …"),
            (
                "preparing, no total", T.progress(ArchiveImportProgress(done: 0, total: 0)),
                "Preparing to take over…", "Übernahme wird vorbereitet …"
            ),
            (
                "progress", T.progress(ArchiveImportProgress(done: 3, total: 7)), "Taking over 3 of 7",
                "3 von 7 wird übernommen"
            ),
            ("cancel", T.cancel, "Cancel", "Abbrechen"),
            ("ok", T.ok, "OK", "OK"),
            ("finished one", T.finished(1), "1 document taken over.", "1 Dokument übernommen."),
            ("finished other", T.finished(4), "4 documents taken over.", "4 Dokumente übernommen."),
            ("trash one", T.inTrash(1), "1 of them is in the Trash.", "Davon ist 1 im Papierkorb."),
            ("trash other", T.inTrash(2), "2 of them are in the Trash.", "Davon sind 2 im Papierkorb."),
            (
                "forked one", T.forked(1),
                "1 document was changed in both archives. Both versions are now in your main archive.",
                "1 Dokument wurde in beiden Archiven geändert. Beide Versionen sind jetzt in deinem Hauptarchiv."
            ),
            (
                "forked other", T.forked(2),
                "2 documents were changed in both archives. Both versions are now in your main archive.",
                "2 Dokumente wurden in beiden Archiven geändert. Beide Versionen sind jetzt in deinem Hauptarchiv."
            ),
            (
                "not taken over one", T.notTakenOver(1),
                "1 document could not be taken over and stays in the separate archive.",
                "1 Dokument konnte nicht übernommen werden und bleibt im separaten Archiv."
            ),
            (
                "not taken over other", T.notTakenOver(3),
                "3 documents could not be taken over and stay in the separate archive.",
                "3 Dokumente konnten nicht übernommen werden und bleiben im separaten Archiv."
            ),
            (
                "cancelled none", T.cancelledNone, "The takeover was cancelled. No documents were taken over.",
                "Die Übernahme wurde abgebrochen. Es wurden keine Dokumente übernommen."
            ),
            (
                "cancelled one", T.cancelled(1),
                "The takeover was cancelled. 1 document was taken over; the rest stay in the separate archive.",
                "Die Übernahme wurde abgebrochen. 1 Dokument wurde übernommen; die übrigen bleiben im separaten Archiv."
            ),
            (
                "cancelled other", T.cancelled(2),
                "The takeover was cancelled. 2 documents were taken over; the rest stay in the separate archive.",
                "Die Übernahme wurde abgebrochen. 2 Dokumente wurden übernommen; die übrigen bleiben im separaten Archiv."
            ),
            (
                "failed none", T.failedNone,
                "The documents could not be taken over. They stay in the separate archive.",
                "Die Dokumente konnten nicht übernommen werden. Sie bleiben im separaten Archiv."
            ),
            (
                "failed one", T.failed(1),
                "The takeover stopped because of an error. 1 document was taken over; the rest stay in the separate archive.",
                "Die Übernahme wurde wegen eines Fehlers abgebrochen. 1 Dokument wurde übernommen; die übrigen bleiben im separaten Archiv."
            ),
            (
                "failed other", T.failed(5),
                "The takeover stopped because of an error. 5 documents were taken over; the rest stay in the separate archive.",
                "Die Übernahme wurde wegen eines Fehlers abgebrochen. 5 Dokumente wurden übernommen; die übrigen bleiben im separaten Archiv."
            ),
            (
                "no room none", T.noRoomNone,
                "The documents could not be taken over: there is not enough free storage on this device. They stay in the separate archive. Free up storage, then take them over again.",
                "Die Dokumente konnten nicht übernommen werden: Auf diesem Gerät ist nicht genug Speicherplatz frei. Sie bleiben im separaten Archiv. Gib Speicherplatz frei und übernimm sie dann noch einmal."
            ),
            (
                "no room one", T.noRoom(1),
                "The takeover stopped: there is not enough free storage on this device. 1 document was taken over; the rest stay in the separate archive. Free up storage, then take them over again.",
                "Die Übernahme wurde angehalten: Auf diesem Gerät ist nicht genug Speicherplatz frei. 1 Dokument wurde übernommen; der Rest bleibt im separaten Archiv. Gib Speicherplatz frei und übernimm sie dann noch einmal."
            ),
            (
                "no room other", T.noRoom(4),
                "The takeover stopped: there is not enough free storage on this device. 4 documents were taken over; the rest stay in the separate archive. Free up storage, then take them over again.",
                "Die Übernahme wurde angehalten: Auf diesem Gerät ist nicht genug Speicherplatz frei. 4 Dokumente wurden übernommen; der Rest bleibt im separaten Archiv. Gib Speicherplatz frei und übernimm sie dann noch einmal."
            ),
        ]
        for (name, resource, english, german) in expected {
            #expect(rendered(resource, "en") == english, "\(name), English")
            #expect(rendered(resource, "de") == german, "\(name), German")
        }
    }

    /// The result's sentences and their order: what was taken over (forks included) or why nothing was, the Trash,
    /// the forks, what stays. A finished run that took over nothing but left documents says only what stays.
    @Test func theResultSaysWhatTheRunDid() {
        typealias T = FallbackTakeoverText
        typealias R = FallbackTakeoverModel.Result
        func english(_ result: R) -> [String] { T.result(result).map { rendered($0, "en") } }

        #expect(
            english(R(end: .finished, imported: 2, inTrash: 1, forked: 1, notTakenOver: 1)) == [
                "3 documents taken over.", "1 of them is in the Trash.",
                "1 document was changed in both archives. Both versions are now in your main archive.",
                "1 document could not be taken over and stays in the separate archive.",
            ])
        #expect(english(R(end: .finished)) == ["0 documents taken over."])
        #expect(
            english(R(end: .finished, notTakenOver: 3)) == [
                "3 documents could not be taken over and stay in the separate archive."
            ])
        #expect(english(R(end: .cancelled)) == ["The takeover was cancelled. No documents were taken over."])
        #expect(
            english(R(end: .cancelled, imported: 2)) == [
                "The takeover was cancelled. 2 documents were taken over; the rest stay in the separate archive."
            ])
        #expect(
            english(R(end: .failed)) == ["The documents could not be taken over. They stay in the separate archive."])
        #expect(
            english(R(end: .failed, imported: 1)) == [
                "The takeover stopped because of an error. 1 document was taken over; the rest stay in the separate archive."
            ])
        // #61, N4: a run stopped for room, with and without documents taken over.
        #expect(
            english(R(end: .noRoom)) == [
                "The documents could not be taken over: there is not enough free storage on this device. They stay in the separate archive. Free up storage, then take them over again."
            ])
        #expect(
            english(R(end: .noRoom, imported: 3)) == [
                "The takeover stopped: there is not enough free storage on this device. 3 documents were taken over; the rest stay in the separate archive. Free up storage, then take them over again."
            ])
    }
}
