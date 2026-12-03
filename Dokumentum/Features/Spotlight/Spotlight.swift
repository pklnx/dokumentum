import DokumentumCore
import DokumentumKit
import Foundation
import Observation
import SwiftData

/// The app's Spotlight index (pklnx/dokumentum-legacy#13, part 2): this device's setting, whether the device can index, and the indexer that
/// keeps the index in step with the store. One instance for the app; the settings and every window read it.
///
/// **Events** (plan §3): the launch and every save of the container and every store change (`SpotlightIndexer.start`),
/// the setting, the iPhone's scene activation (a batch that failed while it was locked, Q6), the system's re-index
/// requests (the delegate of `SystemSpotlightIndex`, which acknowledges after the pass), and a result whose document is
/// gone (`documentGone`, Q5).
@MainActor
@Observable
final class Spotlight {
    /// "Show Documents in Spotlight" on this device (Q2: on by default).
    private(set) var isEnabled: Bool
    /// `false` on a device that does not support indexing: the switch is disabled with a note.
    private(set) var isAvailable = true
    @ObservationIgnored let environment: SpotlightEnvironment
    @ObservationIgnored let indexer: SpotlightIndexer
    /// The newest change of the setting on its way to the indexer; each waits for the one before, so the indexer gets
    /// them in order. Tests await it.
    @ObservationIgnored private(set) var settingChange: Task<Void, Never>?

    /// - Parameter storeIdentity: `SpotlightIndexer.Configuration.storeIdentity` of the store the app opened.
    init(environment: SpotlightEnvironment, container: ModelContainer, storeIdentity: String) {
        self.environment = environment
        let indexer = SpotlightIndexer(
            container: container, index: environment.index, state: environment.state, settings: environment.settings,
            configuration: SpotlightIndexer.Configuration(
                storeIdentity: storeIdentity, locale: .current,
                untitledTitle: String(localized: "Untitled document")))
        self.indexer = indexer
        isEnabled = environment.settings.isEnabled
        // Only the system index has a delegate; it keeps it alive (N8).
        environment.system?.setDelegate(
            SpotlightReindexDelegate(
                reindexAll: { await indexer.reindexAllAndWait() },
                reindex: { await indexer.refreshAndWait(identifiers: $0) }))
    }

    /// Follows the store and indexes once; reads whether the device can index.
    /// - Parameter storeChanges: the debounced changes of the app's `StoreChangeObserver`; `nil` for an in-memory store.
    func start(storeChanges: AsyncStream<Void>?) {
        indexer.start(storeChanges: storeChanges)
        Task { await refreshAvailability() }
    }

    func refreshAvailability() async {
        isAvailable = await environment.index.isAvailable()
    }

    /// The switch. Only a real change reaches the indexer (pklnx/dokumentum-legacy#226 review, N3): "on" while on would run a full pass.
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        let previous = settingChange
        let indexer = indexer
        settingChange = Task {
            await previous?.value
            await indexer.setEnabled(enabled)
        }
    }

    /// The scene became active (iOS): one more pass, so a batch that failed while the iPhone was locked is pushed.
    func sceneBecameActive() {
        indexer.requestPass()
    }

    /// A result was opened whose document is gone (deleted meanwhile, or never on this device): its item is removed
    /// (Q5).
    @discardableResult
    func documentGone(_ instanceID: UUID) -> Task<Void, Never> {
        let indexer = indexer
        return Task { await indexer.refreshAndWait(identifiers: [instanceID]) }
    }
}
