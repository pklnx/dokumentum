import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

/// What a refused launch runs on and what it switches off (pklnx/dokumentum-legacy#54, item 1, PR B): the effective choice, the deciders that
/// key on it, the launch store's flags, and the background rule. Every test that makes a container turns the SQL log on
/// first (pklnx/dokumentum-legacy#275).
@MainActor
struct RefusedLaunchTests {
    private static let reasons: [StoreRefused.Reason] = [.tooNew, .incompatible, .unreadable]
    private static let files: [StoreFile] = [.primary, .fallback]
    private static let url = URL(filePath: "/tmp/RefusedLaunchTests/Archive.store")
    private static let fallbackURL = URL(filePath: "/tmp/RefusedLaunchTests/Archive-local.store")

    /// T1. A refusal runs on the named throwaway choice, for every requested choice, reason and file; a store that
    /// opened keeps the requested choice.
    @Test func aRefusedLaunchRunsOnTheNamedThrowawayChoice() throws {
        SQLLog.enable()
        #expect(ArchiveStore.refusedLaunchChoice == .inMemory(seed: false))
        for requested in [StoreChoice.cloudKit, .local] {
            for reason in Self.reasons {
                for file in Self.files {
                    let label = "\(requested) \(reason) \(file)"
                    let result = ArchiveStore.launchResult(
                        from: .refused(StoreRefused(reason), at: file), requested: requested, url: Self.url,
                        fallbackURL: Self.fallbackURL)
                    let container = TestSupport.keepAlive(result.container)
                    #expect(result.choice == ArchiveStore.refusedLaunchChoice, "\(label)")
                    #expect(result.choice == .inMemory(seed: false), "\(label)")
                    #expect(!result.choice.isOnDisk, "\(label)")
                    #expect(result.opened == .inMemory, "\(label)")
                    let configuration = try #require(container.configurations.first)
                    #expect(configuration.isStoredInMemoryOnly, "\(label)")
                    #expect(configuration.cloudKitContainerIdentifier == nil, "\(label)")
                    #expect(try container.mainContext.fetchCount(FetchDescriptor<Document>()) == 0, "\(label)")
                    let refusal = try #require(result.refusal)
                    #expect(refusal.reason == reason, "\(label)")
                    #expect(refusal.file == (file == .primary ? Self.url : Self.fallbackURL), "\(label)")
                }
            }
        }
        let opened = ArchiveStore.Opened(
            container: TestSupport.keepAlive(try TestSupport.makeContainer()), store: .local)
        for requested in [StoreChoice.cloudKit, .local] {
            let result = ArchiveStore.launchResult(
                from: .opened(opened), requested: requested, url: Self.url, fallbackURL: Self.fallbackURL)
            #expect(result.choice == requested)
            #expect(result.opened == .local)
            #expect(result.container === opened.container)
            #expect(result.refusal == nil)
        }
    }

    /// T3a. The deciders of Core that key on the choice, fed with the effective choice and no test or UI-test
    /// argument: everything is off. The same table for the requested choice is on, so the test tells the two apart.
    @Test func aRefusedChoiceSwitchesTheCoreDecidersOff() throws {
        let effective = ArchiveStore.refusedLaunchChoice
        let requested = StoreChoice.cloudKit
        #expect(
            NotificationCenterChoice.decide(isRunningTests: false, arguments: [], storeIsOnDisk: effective.isOnDisk)
                == .inMemory)
        #expect(
            SpotlightIndexChoice.decide(isRunningTests: false, arguments: [], storeIsOnDisk: effective.isOnDisk)
                == .inMemory)
        #expect(
            NotificationCenterChoice.decide(isRunningTests: false, arguments: [], storeIsOnDisk: requested.isOnDisk)
                == .system)
        #expect(
            SpotlightIndexChoice.decide(isRunningTests: false, arguments: [], storeIsOnDisk: requested.isOnDisk)
                == .system)

        let refused = LaunchStore(choice: effective, opened: .inMemory, refusal: StoreRefused(.unreadable))
        var providers = 0
        let monitor = CloudSyncMonitor.forStore(
            refused.opened,
            makeProvider: {
                providers += 1
                return NeverAccount()
            })
        #expect(monitor == nil)
        #expect(providers == 0, "a refused launch creates no CloudKit object")
        #expect(refused.syncOffReason != .noICloudAccess)
    }

    private struct NeverAccount: AccountStatusProviding {
        func accountStatus() async -> AccountState { .available }
        func userRecordID() async -> String? { nil }
    }

    /// T4. The launch store of a refusal allows no external work and shows no footer reason; without a refusal it is as
    /// before.
    @Test func aRefusedLaunchStoreAllowsNoExternalWork() {
        let refused = LaunchStore(
            choice: ArchiveStore.refusedLaunchChoice, opened: .inMemory, refusal: StoreRefused(.tooNew))
        #expect(!refused.allowsExternalWork)
        #expect(refused.syncOffReason == nil)
        #expect(!refused.asksBeforeAddingSampleDocuments)

        let plain = LaunchStore(choice: ArchiveStore.refusedLaunchChoice, opened: .inMemory)
        #expect(plain.allowsExternalWork)
        #expect(plain.syncOffReason == .sampleData)
        #expect(!plain.asksBeforeAddingSampleDocuments)
        #expect(LaunchStore(choice: .cloudKit, opened: .cloudKit).allowsExternalWork)
        #expect(LaunchStore(choice: .local, opened: .local).asksBeforeAddingSampleDocuments)
    }

    /// T5. Only an unreadable store with protected data unavailable ends the process at once.
    @Test func onlyAnUnreadableLockedLaunchEndsAtOnce() {
        for reason in Self.reasons {
            for protectedDataAvailable in [false, true] {
                #expect(
                    LaunchRefusalPolicy.endsAtOnce(reason: reason, protectedDataAvailable: protectedDataAvailable)
                        == (reason == .unreadable && !protectedDataAvailable),
                    "\(reason), protected data \(protectedDataAvailable)")
            }
        }
    }
}
