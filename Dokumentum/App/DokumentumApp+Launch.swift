import DokumentumCore
import Foundation

extension DokumentumApp {
    /// Opens the store of this launch and hands back the result; the one place that reads the requested choice
    /// (`currentChoice` of `ArchiveStore`). `init` works with `LaunchResult.choice` only, which is the effective choice:
    /// on a refused launch `ArchiveStore.refusedLaunchChoice`, so the repair, the trash purge, the processing queue,
    /// reminders, Spotlight and the settings suite all stay off. The requested choice is a local of this function, so a
    /// late use in `init` does not compile (pklnx/dokumentum-legacy#54, PR B).
    ///
    /// In Debug builds the arguments can change the store: `-SearchBenchmark` runs on an empty in-memory store, and
    /// `-UITestLocalStore <name>` on a local store in a temporary folder, which `-UITestRefusedStore <reason>` fills with
    /// a store the guard refuses and `-UITestFallbackArchive <mode>` with a second fallback that holds documents. The
    /// folder is emptied first and the fixtures written after it, before `open`. `-DebugSeedFallbackArchive <n>` writes
    /// `n` documents into the launch's own fallback when it holds none (`DebugSeedFallbackArchive`).
    /// - Parameters:
    ///   - arguments: the launch arguments.
    ///   - open: opens the store for the requested choice, the store file and the fallback file; the real
    ///     `ArchiveStore.openAtLaunch` except in tests, which must not write the process-wide launch record.
    @MainActor
    static func openStore(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        open: (StoreChoice, URL, URL) -> LaunchResult = { choice, url, fallbackURL in
            #if DEBUG
                return ArchiveStore.openAtLaunch(
                    choice, at: url, fallbackURL: fallbackURL, seed: { FixtureSeeder.seedForUITests($0) })
            #else
                return ArchiveStore.openAtLaunch(choice, at: url, fallbackURL: fallbackURL)
            #endif
        }
    ) -> LaunchResult {
        var choice = ArchiveStore.currentChoice()
        #if DEBUG || SEARCH_BENCHMARK
            // A `-SearchBenchmark` launch runs on an empty in-memory store (pklnx/dokumentum-legacy#7, part 2).
            choice = SearchBenchmarkArgument.storeChoice(choice, arguments: arguments)
        #endif
        var url = ArchiveStore.storeURL
        var fallbackURL = ArchiveStore.fallbackStoreURL
        #if DEBUG
            if let folder = UITestLocalStore.folder(arguments: arguments) {
                // A fresh local store on disk in a temporary folder, never the archive's; removed again when
                // the app terminates.
                UITestLocalStore.removeFolder(arguments: arguments)
                UITestLocalStore.removeFolderWhenTerminating(arguments: arguments)
                // After the folder was emptied, before the store opens: the real guard decides.
                UITestRefusedStore.write(arguments: arguments, in: folder)
                // The take-over's fixture (pklnx/dokumentum-legacy#54 item 11, part 2): a second fallback with documents, in this folder only.
                UITestFallbackArchive.write(arguments: arguments, in: folder)
                choice = .local
                url = folder.appending(path: "Dokumentum.store")
                fallbackURL = folder.appending(path: "Dokumentum-local.store")
            }
            // The take-over's device checks (pklnx/dokumentum-legacy#54 item 11, part 3): synthetic documents in the launch's fallback, only
            // when it holds none; never in a test run or on a `-UITest*` launch.
            DebugSeedFallbackArchive.seed(
                arguments: arguments, choice: choice, storeURL: url, fallbackURL: fallbackURL,
                isRunningTests: TestEnvironment.isRunningTests)
        #endif
        return open(choice, url, fallbackURL)
    }
}
