import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// The hosted test bundle starts inside the real app, sees its internals and links the test helpers.
struct AppHostTests {
    @Test func theAppHostsTheTests() {
        #expect(Bundle.main.bundleIdentifier == "space.pklnx.Dokumentum")
        #expect(Bundle.main.bundleURL.lastPathComponent == "Dokumentum.app")
    }

    @Test func theTestsSeeTheAppsInternals() {
        #expect(DokumentumApp.rootIdentifier == "dokumentum.root")
    }

    @Test func theAppCarriesTheGermanCatalog() {
        #expect(Bundle.main.localizations.contains("de"))
    }

    /// The app starts with its hosted tests, so it has to know that it is in a test run.
    @Test func liveIsIsolatedInTheAppHost() {
        #expect(TestEnvironment.isRunningTests)
        #expect(TestEnvironment.isIsolated)
        #expect(ProcessingEnvironment.live.defaultsSuite == nil)
        #expect(ProcessingEnvironment.current.defaultsSuite == nil)
    }

    /// The app opens its store when it starts, so the hosted tests start inside an app that opened one: in a
    /// test run always in memory, never the archive on disk or CloudKit.
    @Test @MainActor func theHostOpenedAnInMemoryStoreAtLaunch() throws {
        #expect(ArchiveStore.opened == .inMemory)
        let container = try #require(ArchiveStore.current)
        #expect(container.configurations.first?.isStoredInMemoryOnly == true)
        #expect(container.configurations.first?.cloudKitContainerIdentifier == nil)
    }

    /// The app launched on the in-memory Spotlight index, suite and state (pklnx/dokumentum-legacy#13, part 2; plan §5, D5), and never created
    /// the system's index: no test run reaches `CSSearchableIndex`.
    @Test @MainActor func theHostLaunchedOnTheInMemorySpotlightIndex() throws {
        let launched = try #require(SpotlightEnvironment.launched)
        #expect(launched.choice == .inMemory)
        #expect(launched.index is InMemorySpotlightIndex)
        #expect(launched.state is InMemorySpotlightStateStore)
        #expect(launched.system == nil)
        #expect(launched.settings.suiteName == SpotlightSettings.inMemorySuiteName)
        #expect(SystemSpotlightIndex.instancesCreated == 0)
    }

    /// The App Intents' services outside any test's override (pklnx/dokumentum-legacy#13, part 3, B3): the ones `DokumentumApp.init` set, on
    /// the launch's container, whose Spotlight index is the in-memory one. The system runs an intent like this, on a
    /// task of its own.
    @Test @MainActor func theIntentsSeeTheLaunchsServicesOutsideAnyOverride() throws {
        #expect(IntentServices.override == nil)
        let services = try #require(IntentServices.current)
        #expect(services.container === ArchiveStore.current)
        #expect(services.container.configurations.first?.isStoredInMemoryOnly == true)
        #expect(services.searcher is SearchIndexer)
        #expect(services.importer is DocumentImporter)
        let launched = try #require(IntentServices.launched)
        #expect(services.router === launched.router)
        #expect(try #require(SpotlightEnvironment.launched).index is InMemorySpotlightIndex)
    }

    /// Making a container in a test leaves the launch record alone (only `openAtLaunch` writes it).
    @Test @MainActor func makingAContainerLeavesTheLaunchStoreAlone() {
        let launched = ArchiveStore.current
        let made = ArchiveStore.makeContainer(for: .inMemory(seed: true)).requireOpened()
        withExtendedLifetime(made) {
            #expect(made.store == .sampleData)
            #expect(ArchiveStore.opened == .inMemory)
            #expect(ArchiveStore.current === launched)
            #expect(ArchiveStore.current !== made.container)
        }
    }
}
