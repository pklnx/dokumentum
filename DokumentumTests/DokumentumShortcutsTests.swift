import AppIntents
import Foundation
import Testing

@testable import Dokumentum

/// The App Shortcuts (pklnx/dokumentum-legacy#13, part 3; maintainer decision Q4; review N6), read where the system reads them: the app's
/// `Metadata.appintents`, which the build's metadata processor writes, and the German phrases of `AppShortcuts.strings`.
/// Two shortcuts, Add File and Find Documents; every phrase names the app and **no phrase takes a parameter**, so the
/// app never needs to register shortcut parameters (D5; `check-project.py` keeps that call out of the sources).
struct DokumentumShortcutsTests {
    /// The metadata of the app's actions and shortcuts.
    private static func metadata() throws -> [String: Any] {
        let url = try #require(
            Bundle.main.url(forResource: "extract", withExtension: "actionsdata", subdirectory: "Metadata.appintents"),
            "the app carries its App Intents metadata")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func shortcuts() throws -> [[String: Any]] {
        try #require(try metadata()["autoShortcuts"] as? [[String: Any]])
    }

    private static func phrases(of shortcut: [String: Any]) -> [String] {
        (shortcut["phraseTemplates"] as? [[String: Any]] ?? []).compactMap { $0["key"] as? String }
    }

    /// The placeholders of a phrase: every `${…}`.
    private static func placeholders(in phrase: String) -> [String] {
        phrase.matches(of: /\$\{[^}]*\}/).map { String($0.output) }
    }

    @Test func twoShortcutsForAddFileAndFindDocuments() throws {
        #expect(DokumentumShortcuts.appShortcuts.count == 2)
        let shortcuts = try Self.shortcuts()
        #expect(shortcuts.compactMap { $0["actionIdentifier"] as? String } == ["AddFileIntent", "FindDocumentsIntent"])
        #expect(
            shortcuts.compactMap { ($0["shortTitle"] as? [String: Any])?["key"] as? String } == [
                "Add File", "Find Documents",
            ])
        #expect(
            shortcuts.map(Self.phrases) == [
                ["Add a file to ${applicationName}", "Add to ${applicationName}"],
                ["Find documents in ${applicationName}", "Search ${applicationName}"],
            ])
    }

    /// Every phrase names the app and has no other placeholder: no entity parameter, no parameter at all (N6).
    @Test func everyPhraseNamesTheAppAndTakesNoParameter() throws {
        let phrases = try Self.shortcuts().flatMap(Self.phrases)
        #expect(!phrases.isEmpty)
        for phrase in phrases {
            #expect(Self.placeholders(in: phrase) == ["${applicationName}"], "\(phrase)")
        }
    }

    /// Every phrase has a German one in `AppShortcuts.strings`, which names the app and has no other placeholder. The
    /// catalog has one `stringSet` entry per shortcut, keyed by its first phrase, and compiles to the keys
    /// `#!SET#!_<first phrase>[<index>]` (pklnx/dokumentum#51); the four approved German phrases are checked exactly.
    @Test func everyPhraseHasAGermanOne() throws {
        let path = try #require(Bundle.main.path(forResource: "de", ofType: "lproj"))
        let german = try #require(Bundle(path: path))
        let approved = [
            ["Datei zu ${applicationName} hinzufügen", "Zu ${applicationName} hinzufügen"],
            ["Dokumente in ${applicationName} finden", "In ${applicationName} suchen"],
        ]
        let shortcuts = try Self.shortcuts().map(Self.phrases)
        #expect(shortcuts.count == approved.count)
        for (phrases, germanPhrases) in zip(shortcuts, approved) {
            #expect(phrases.count == germanPhrases.count)
            for (index, phrase) in phrases.enumerated() {
                let key = "#!SET#!_\(phrases[0])[\(index)]"
                let translated = german.localizedString(forKey: key, value: "MISSING", table: "AppShortcuts")
                #expect(translated != "MISSING" && translated != phrase, "\(key)")
                #expect(Self.placeholders(in: translated) == ["${applicationName}"], "\(translated)")
                #expect(translated == germanPhrases[index], "\(key)")
            }
        }
    }

    /// The three actions: Add File and Find Documents run without opening the app, Open Document opens it; none is an
    /// action of an extension.
    @Test func theThreeActions() throws {
        let actions = try #require(try Self.metadata()["actions"] as? [String: [String: Any]])
        #expect(Set(actions.keys) == ["AddFileIntent", "FindDocumentsIntent", "OpenDocumentIntent"])
        #expect(actions["AddFileIntent"]?["openAppWhenRun"] as? Bool == false)
        #expect(actions["FindDocumentsIntent"]?["openAppWhenRun"] as? Bool == false)
        #expect(actions["OpenDocumentIntent"]?["openAppWhenRun"] as? Bool == true)
        func parameters(_ action: String) -> [String] {
            (actions[action]?["parameters"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        }
        #expect(parameters("AddFileIntent") == ["file", "title"])
        #expect(parameters("FindDocumentsIntent") == ["text"])
        #expect(parameters("OpenDocumentIntent") == ["target"])
        func description(_ action: String) -> String? {
            ((actions[action]?["descriptionMetadata"] as? [String: Any])?["descriptionText"] as? [String: Any])?["key"]
                as? String
        }
        // The maintainer's wording (string check on pklnx/dokumentum-legacy#235): "document type", not "type". Notes and the archive serial
        // number since pklnx/dokumentum-legacy#14's part 3 (plan §7).
        let findDescription =
            "Finds documents by words in their title, correspondent, document type, tags, notes or text, or by their archive serial number."
        #expect(description("FindDocumentsIntent") == findDescription)
        #expect(description("AddFileIntent") == "Adds a PDF or an image to the Inbox.")
        let germanPath = try #require(Bundle.main.path(forResource: "de", ofType: "lproj"))
        let german = try #require(Bundle(path: germanPath))
        let germanDescription =
            "Findet Dokumente nach Wörtern in Titel, Korrespondent, Dokumenttyp, Tags, Notizen oder Text oder nach ihrer Archiv-Seriennummer."
        #expect(german.localizedString(forKey: findDescription, value: nil, table: nil) == germanDescription)
    }
}
