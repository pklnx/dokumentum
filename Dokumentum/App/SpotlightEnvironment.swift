import DokumentumCore
import DokumentumKit
import Foundation

/// The Spotlight state a launch uses (pklnx/dokumentum-legacy#13, part 2; plan §5, T7): the index, the settings suite and the state, chosen
/// together by `SpotlightIndexChoice`, so a run touches either all of this device's Spotlight state or none of it.
/// - **In memory** (every test run, every `-UITest*` launch, every in-memory store): `InMemorySpotlightIndex`, the suite
///   `SpotlightSettings.inMemorySuiteName`, emptied at every such launch, and the state in memory
///   (`InMemorySpotlightStateStore`).
/// - **System**: `SystemSpotlightIndex` (the app's only CoreSpotlight code), this device's suite
///   (`DokumentumApp.settingsSuite(isOnDisk: true)`), and `SpotlightStateFile`, excluded from backup.
struct SpotlightEnvironment {
    let choice: SpotlightIndexChoice
    let index: any SpotlightIndexing
    let settings: SpotlightSettings
    let state: any SpotlightStateStoring
    /// The system index of a `.system` launch, which takes the re-index delegate; `nil` in memory.
    let system: SystemSpotlightIndex?

    /// The environment of this launch's choice. The in-memory suite is emptied here, before anything reads it.
    /// - Parameter inMemorySuite: tests pass a suite of their own.
    static func make(
        _ choice: SpotlightIndexChoice, inMemorySuite: String = SpotlightSettings.inMemorySuiteName,
        inMemoryIndex: @autoclosure () -> InMemorySpotlightIndex = SpotlightEnvironment.launchInMemoryIndex()
    ) -> SpotlightEnvironment {
        switch choice {
        case .inMemory:
            UserDefaults().removePersistentDomain(forName: inMemorySuite)
            return SpotlightEnvironment(
                choice: choice, index: inMemoryIndex(), settings: SpotlightSettings(suiteName: inMemorySuite),
                state: InMemorySpotlightStateStore(), system: nil)
        case .system:
            let system = SystemSpotlightIndex()
            return SpotlightEnvironment(
                choice: choice, index: system,
                settings: SpotlightSettings(suiteName: DokumentumApp.settingsSuite(isOnDisk: true)),
                state: SpotlightStateFile(), system: system)
        }
    }

    /// The in-memory index of a launch: one that can index, or with `-UITestSpotlightUnavailable YES` (Debug) one that
    /// reports a device that cannot.
    static func launchInMemoryIndex(arguments: [String] = ProcessInfo.processInfo.arguments) -> InMemorySpotlightIndex {
        #if DEBUG
            InMemorySpotlightIndex(isAvailable: !UITestSpotlightUnavailable.isOn(arguments: arguments))
        #else
            InMemorySpotlightIndex()
        #endif
    }

    /// The environment the app launched with; `nil` before. For `AppHostTests`.
    @MainActor static var launched: SpotlightEnvironment?
}
