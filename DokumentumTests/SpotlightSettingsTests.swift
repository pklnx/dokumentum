import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// The "Spotlight" settings' model (pklnx/dokumentum-legacy#13, part 2; plan §2; Q2): on by default, the switch writes the launch's suite and
/// reaches the indexer (off removes every item of the in-memory index), "on" while on changes nothing (pklnx/dokumentum-legacy#226 review, N3),
/// and a device without indexing gets a disabled switch with a note. Only in-memory indexes.
@MainActor
struct SpotlightSettingsTests {
    private static func suite() -> TestDefaultsSuite { TestDefaultsSuite(topic: "Spotlight") }

    private static func spotlight(suite: String, index: InMemorySpotlightIndex) throws -> Spotlight {
        let environment = SpotlightEnvironment.make(.inMemory, inMemorySuite: suite, inMemoryIndex: index)
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        return Spotlight(environment: environment, container: container, storeIdentity: "test|")
    }

    /// The `instanceID`s of the sample documents not in the trash (the seed's identifiers are fixed): what a full pass
    /// gives Spotlight.
    private static func liveIdentifiers() throws -> Set<String> {
        let container = try makeInMemoryContainer()
        FixtureSeeder.seedForUITests(container.mainContext)
        let documents = try container.mainContext.fetch(FetchDescriptor<Document>())
        return Set(documents.filter { $0.deletedAt == nil }.map(\.instanceID.uuidString))
    }

    @Test func theSwitchWritesTheSuiteAndTurningItOffRemovesEveryItem() async throws {
        let suite = Self.suite()
        defer { suite.remove() }
        let index = InMemorySpotlightIndex()
        let spotlight = try Self.spotlight(suite: suite.name, index: index)
        #expect(spotlight.isEnabled, "on by default (Q2)")
        spotlight.start(storeChanges: nil)
        defer { spotlight.indexer.stop() }
        // A pass after the launch pass: the sample documents are in.
        await spotlight.indexer.refreshAndWait(identifiers: [])
        let live = try Self.liveIdentifiers()
        #expect(!live.isEmpty)
        #expect(Set(await index.items.keys) == live)
        await index.clearCalls()

        spotlight.setEnabled(false)
        #expect(!spotlight.isEnabled)
        await spotlight.settingChange?.value
        #expect(!SpotlightSettings(suiteName: suite.name).isEnabled, "written to the launch's suite")
        await spotlight.indexer.refreshAndWait(identifiers: [])
        #expect(await index.items.isEmpty)
        #expect(await index.count(of: .deleteAll) == 1)

        spotlight.setEnabled(true)
        await spotlight.settingChange?.value
        await spotlight.indexer.refreshAndWait(identifiers: [])
        #expect(SpotlightSettings(suiteName: suite.name).isEnabled)
        #expect(Set(await index.items.keys) == live, "on again: a full pass")
    }

    /// "On" while on (the binding's setter with the same value) does not reach the indexer, so no full pass with
    /// `deleteAll` runs (pklnx/dokumentum-legacy#226 review, N3).
    @Test func onWhileOnDoesNotReachTheIndexer() throws {
        let suite = Self.suite()
        defer { suite.remove() }
        let spotlight = try Self.spotlight(suite: suite.name, index: InMemorySpotlightIndex())
        spotlight.setEnabled(true)
        #expect(spotlight.settingChange == nil)
    }

    /// A device that cannot index: the model says so after reading the index (the section's disabled switch and its note
    /// are `LibrarySmokeTests`' `-UITestSpotlightUnavailable` launch). `-UITestSpotlightUnavailable YES` gives a launch
    /// such an index.
    @Test func anUnavailableIndexIsReadIntoTheModel() async throws {
        let suite = Self.suite()
        defer { suite.remove() }
        let spotlight = try Self.spotlight(suite: suite.name, index: InMemorySpotlightIndex(isAvailable: false))
        #expect(spotlight.isAvailable, "assumed until read")
        await spotlight.refreshAvailability()
        #expect(!spotlight.isAvailable)
        let unavailable = SpotlightEnvironment.launchInMemoryIndex(arguments: ["-UITestSpotlightUnavailable", "YES"])
        #expect(await !unavailable.isAvailable())
        #expect(await SpotlightEnvironment.launchInMemoryIndex(arguments: ["-UITestSeed", "YES"]).isAvailable())
    }

    /// The texts in English and German ("du").
    @Test func theTextsInEnglishAndGerman() {
        let german = Locale(identifier: "de")
        func text(_ resource: LocalizedStringResource, _ locale: Locale) -> String {
            var resource = resource
            resource.locale = locale
            return String(localized: resource)
        }
        let english = Locale(identifier: "en")
        #expect(text(SpotlightSettingsText.section, english) == "Spotlight")
        #expect(text(SpotlightSettingsText.toggle, english) == "Show Documents in Spotlight")
        #expect(text(SpotlightSettingsText.toggle, german) == "Dokumente in Spotlight zeigen")
        #expect(text(SpotlightSettingsText.unavailable, german) == "Spotlight ist auf diesem Gerät nicht verfügbar.")
        #expect(text(SpotlightSettingsText.footnote, german).hasPrefix("Spotlight findet deine Dokumente"))
        #expect(text(SpotlightSettingsText.footnote, german).contains("Wenn du das ausschaltest"))
        // The notes and the archive serial number are named (pklnx/dokumentum-legacy#14, part 3; from the review of pklnx/dokumentum-legacy#254, N3).
        #expect(text(SpotlightSettingsText.footnote, english).contains("notes, archive serial number"))
        #expect(text(SpotlightSettingsText.footnote, german).contains("Notizen, Archiv-Seriennummer"))
    }
}
