import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import Testing

@testable import Dokumentum

/// The Spotlight state of a launch (pklnx/dokumentum-legacy#13, part 2; plan §5, T7, D5): the index, the suite and the state chosen together,
/// in memory for the test host and every `-UITest*` launch, and the in-memory suite emptied at every such launch. Only
/// the choice is computed for the system case: no test creates `SystemSpotlightIndex`.
@MainActor
struct SpotlightEnvironmentTests {
    private static func suite() -> TestDefaultsSuite { TestDefaultsSuite(topic: "Spotlight") }

    /// Every UI-test argument, `-UITestLocalStore` (on disk) and `-UITestOpenDocument` included, chooses the in-memory
    /// index; the suite a previous such launch wrote is empty again, so the switch is on (Q2).
    @Test(arguments: [
        "-UITestLocalStore", "-UITestSeed", "-UITestEmptyStore", "-UITestImportLetter", "-UITestToday",
        "-UITestNotifications", "-UITestOpenDocument",
    ])
    func everyUITestLaunchUsesTheInMemoryIndexAndStartsEmpty(argument: String) throws {
        let suite = Self.suite()
        defer { suite.remove() }
        let choice = SpotlightIndexChoice.decide(
            isRunningTests: false, arguments: [argument, "x"], storeIsOnDisk: true)
        #expect(choice == .inMemory)

        let first = SpotlightEnvironment.make(choice, inMemorySuite: suite.name)
        first.settings.setEnabled(false)
        try first.state.save(
            SpotlightState(
                storeIdentity: "x", formatVersion: 1, localeIdentifier: "en", clientState: nil, batchCount: 0,
                history: nil, pendingFullPass: nil, fingerprints: [:]))
        #expect(!SpotlightSettings(suiteName: suite.name).isEnabled)

        let next = SpotlightEnvironment.make(choice, inMemorySuite: suite.name)
        #expect(next.settings.suiteName == suite.name)
        #expect(next.settings.isEnabled, "the in-memory suite is emptied at launch")
        #expect(UserDefaults(suiteName: suite.name)?.object(forKey: SpotlightSettings.key) == nil)
        #expect(try next.state.load() == nil)
        #expect(next.index is InMemorySpotlightIndex)
        #expect(next.system == nil)
    }

    /// A launch on a store on disk with no UI-test argument, outside a test run, would use the system's index (only the
    /// choice is computed here); a test run and an in-memory store never do.
    @Test func onlyAPlainLaunchOnDiskChoosesTheSystemIndex() {
        #expect(
            SpotlightIndexChoice.decide(isRunningTests: false, arguments: ["-AppleLanguages"], storeIsOnDisk: true)
                == .system)
        #expect(SpotlightIndexChoice.decide(isRunningTests: true, arguments: [], storeIsOnDisk: true) == .inMemory)
        #expect(SpotlightIndexChoice.decide(isRunningTests: false, arguments: [], storeIsOnDisk: false) == .inMemory)
        #expect(SpotlightIndexChoice.current(storeIsOnDisk: true) == .inMemory, "this test run")
    }
}
