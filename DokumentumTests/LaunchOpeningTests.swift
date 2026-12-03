import DokumentumCore
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// How the app's launch hands over its store (pklnx/dokumentum-legacy#54, item 1, PR B): the requested choice stays in
/// `DokumentumApp.openStore`, and `init` gets the effective one. The `open` closure is a spy that opens in-memory containers only, never the real
/// `ArchiveStore.openAtLaunch`: that would replace the process-wide launch record the other tests of this host read,
/// and a mutation that reached the live store paths ends in a failed test instead of a trap.
@MainActor
struct LaunchOpeningTests {
    /// What `openStore` asked its `open` to open.
    private final class Calls {
        var all: [(choice: StoreChoice, url: URL, fallbackURL: URL)] = []
    }

    /// `openStore` with the real argument handling and the real gate, on a spy opener.
    private func launch(_ arguments: [String], calls: Calls) -> LaunchResult {
        DokumentumApp.openStore(
            arguments: arguments,
            open: { choice, url, fallbackURL in
                calls.all.append((choice, url, fallbackURL))
                let made = ArchiveStore.makeContainer(
                    for: choice, at: url, fallbackURL: fallbackURL,
                    opener: { configuration in
                        #expect(configuration.isStoredInMemoryOnly || !ArchiveStore.isLiveStorePath(configuration.url))
                        return try makeInMemoryContainer()
                    })
                return ArchiveStore.launchResult(from: made, requested: choice, url: url, fallbackURL: fallbackURL)
            })
    }

    private static func name() -> String { "LaunchOpening-\(UUID().uuidString.prefix(8))" }

    #if DEBUG
        /// T14. The fixture makes the verdict it claims, through the real `StoreCompatibility.check`.
        @Test func theRefusedStoreFixtureMakesTheClaimedVerdict() throws {
            for reason in [StoreRefused.Reason.tooNew, .incompatible, .unreadable] {
                let folder = FileManager.default.temporaryDirectory.appending(
                    path: "LaunchOpening-fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
                defer { try? FileManager.default.removeItem(at: folder) }
                try UITestRefusedStore.write(reason: reason, in: folder)
                let verdict = try StoreCompatibility.check(at: folder.appending(path: "Dokumentum.store"))
                #expect(verdict.refusal == StoreRefused(reason), "\(reason): \(verdict.logText)")
                switch (reason, verdict) {
                case (.tooNew, .tooNew), (.incompatible, .incompatible), (.unreadable, .unreadable): break
                default: Issue.record("\(reason) wrote a store that checks as \(verdict.logText)")
                }
            }
        }

        /// T8b (pklnx/dokumentum-legacy#54, item 8). The fixture writer refuses a live path before it writes anything, whatever the run: a link to
        /// a group-named folder, in the test's own temp folder, gets no `Dokumentum.store` and no junk file for any reason.
        @Test func theRefusedStoreFixtureNeverWritesALivePath() throws {
            for reason in [StoreRefused.Reason.tooNew, .incompatible, .unreadable] {
                let temp = FileManager.default.temporaryDirectory.appending(
                    path: "LaunchOpening-live-\(UUID().uuidString)", directoryHint: .isDirectory)
                defer { try? FileManager.default.removeItem(at: temp) }
                let group = temp.appending(
                    path: "Real/Group Containers/group.space.pklnx.dokumentum", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
                let link = temp.appending(path: "Link")
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: group)

                #expect(throws: ArchiveStore.LiveStorePathRefused(url: link.appending(path: "Dokumentum.store"))) {
                    try UITestRefusedStore.write(reason: reason, in: link)
                }
                #expect(try FileManager.default.contentsOfDirectory(atPath: group.path).isEmpty, "\(reason)")
            }
        }

        /// T15. The helper hands over the effective choice, the fixture's refusal and the fixture's file, for each reason.
        /// Without a refusing fixture it opens what it was asked to, on the folder's files, and returns the result as it
        /// is.
        @Test func theLaunchHelperHandsOverTheEffectiveChoice() throws {
            for reason in [StoreRefused.Reason.tooNew, .incompatible, .unreadable] {
                let name = Self.name()
                let arguments = ["-UITestLocalStore", name, "-UITestRefusedStore", reason.rawValue]
                defer { UITestLocalStore.removeFolder(arguments: arguments) }
                let folder = try #require(UITestLocalStore.folder(arguments: arguments))
                let calls = Calls()

                let result = launch(arguments, calls: calls)

                #expect(result.choice == ArchiveStore.refusedLaunchChoice, "\(reason)")
                #expect(!result.choice.isOnDisk, "\(reason)")
                #expect(result.opened == .inMemory, "\(reason)")
                let refusal = try #require(result.refusal, "\(reason): nothing refused")
                #expect(refusal.reason == reason)
                #expect(refusal.file == folder.appending(path: "Dokumentum.store"))
                let container = result.container
                #expect(container.configurations.first?.isStoredInMemoryOnly == true)
                #expect(try container.mainContext.fetchCount(FetchDescriptor<Document>()) == 0)
                #expect(calls.all.count == 1)
                #expect(calls.all.first?.choice == .local, "the requested choice reached `open`")
            }

            let name = Self.name()
            let arguments = ["-UITestLocalStore", name]
            defer { UITestLocalStore.removeFolder(arguments: arguments) }
            let folder = try #require(UITestLocalStore.folder(arguments: arguments))
            let calls = Calls()

            let result = launch(arguments, calls: calls)

            #expect(calls.all.count == 1)
            #expect(calls.all.first?.choice == .local)
            #expect(calls.all.first?.url == folder.appending(path: "Dokumentum.store"))
            #expect(calls.all.first?.fallbackURL == folder.appending(path: "Dokumentum-local.store"))
            #expect(result.choice == .local)
            #expect(result.opened == .local)
            #expect(result.refusal == nil)
            withExtendedLifetime(result.container) {}
        }
    #endif

    /// T3c. A refused launch uses the in-memory settings suite; the requested choice would use the queue's.
    @Test func aRefusedLaunchUsesTheInMemorySettingsSuite() {
        #expect(
            DokumentumApp.settingsSuite(isOnDisk: ArchiveStore.refusedLaunchChoice.isOnDisk)
                == DokumentumApp.inMemorySettingsSuite)
        #expect(
            DokumentumApp.settingsSuite(isOnDisk: StoreChoice.cloudKit.isOnDisk)
                == ProcessingFailures().defaultsSuite)
        #expect(
            DokumentumApp.settingsSuite(isOnDisk: StoreChoice.cloudKit.isOnDisk)
                != DokumentumApp.inMemorySettingsSuite)
    }
}
