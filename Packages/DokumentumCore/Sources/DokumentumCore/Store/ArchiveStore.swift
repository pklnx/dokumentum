import CoreData
import Foundation
import SwiftData

#if os(macOS)
    import Security
#endif

/// Which store the app opens at launch. Decided before anything touches the disk: test runs never open
/// the archive on disk, never run a migration and never contact iCloud.
public enum StoreChoice: Hashable, Sendable {
    /// Unit tests and UI tests: nothing is read from or written to disk, never synced. `seed` fills it with
    /// sample documents (the seed comes from the app, pklnx/dokumentum-legacy#3).
    case inMemory(seed: Bool)
    /// The archive on disk, synced through the private CloudKit database.
    case cloudKit
    /// The archive on disk, not synced: a build without the CloudKit entitlement.
    case local

    /// Launch argument for UI tests and screenshots: an in-memory store with sample documents. Honoured in
    /// DEBUG builds only. UI tests pass it as a pair (`-UITestSeed YES`), so the value is not left over as a
    /// file to open.
    public static let uiTestSeedArgument = "-UITestSeed"
    /// Launch argument for UI tests that need an empty archive: an empty in-memory store. Honoured in DEBUG
    /// builds only; passed as a pair like `uiTestSeedArgument`.
    public static let uiTestEmptyStoreArgument = "-UITestEmptyStore"

    public static func decide(isRunningTests: Bool, arguments: [String], cloudKitAvailable: Bool) -> StoreChoice {
        if isRunningTests { return .inMemory(seed: false) }
        if isUITestLaunch(arguments: arguments) {
            return .inMemory(seed: arguments.contains(uiTestSeedArgument))
        }
        return cloudKitAvailable ? .cloudKit : .local
    }

    /// Whether a UI test launched the app with one of the in-memory arguments; always `false` in a Release
    /// build, which ignores them.
    public static func isUITestLaunch(arguments: [String]) -> Bool {
        #if DEBUG
            arguments.contains(uiTestSeedArgument) || arguments.contains(uiTestEmptyStoreArgument)
        #else
            false
        #endif
    }

    /// Whether this choice opens the store file.
    public var isOnDisk: Bool {
        if case .inMemory = self { return false }
        return true
    }
}

/// Creates the SwiftData container for a `StoreChoice`. The one boundary around the store (plan.md,
/// section 3.2): features get the container from here and never build their own configuration.
@MainActor
public enum ArchiveStore {
    /// The CloudKit container; named explicitly, never `.automatic`.
    public nonisolated static let cloudKitContainerIdentifier = "iCloud.space.pklnx.Dokumentum"

    /// The current schema (`DokumentumMigrationPlan.current`); every container opens through
    /// `DokumentumMigrationPlan`.
    public nonisolated static var schema: Schema { Schema(versionedSchema: DokumentumMigrationPlan.current) }

    /// `<Application Support>/Dokumentum/Dokumentum.store`, in the app's own container (the sandbox
    /// container on macOS, the data container on iOS), never in the app group: the share extension never
    /// opens the store (plan.md, section 3.4). The CloudKit and the local store use the same file, so
    /// nothing is lost when sync is turned on later. Moving it would be a migration.
    public nonisolated static var storeURL: URL {
        URL.applicationSupportDirectory.appending(path: "Dokumentum/Dokumentum.store")
    }

    /// The second fallback, used only when the store at `storeURL` cannot be opened at all.
    public nonisolated static var fallbackStoreURL: URL {
        URL.applicationSupportDirectory.appending(path: "Dokumentum/Dokumentum-local.store")
    }

    /// The store the app opened at launch; `nil` before. Only `openAtLaunch` sets it, so a test that makes
    /// a container cannot change it.
    public private(set) static var opened: OpenedStore?

    /// The container the app opened at launch; `nil` before. Set with `opened`, only by `openAtLaunch`.
    public private(set) static var current: ModelContainer?

    /// What `makeContainer` actually opened: a CloudKit choice can fall back to local storage.
    public enum OpenedStore: String, Sendable {
        case inMemory = "in memory"
        case sampleData = "in memory with sample data"
        case cloudKit = "CloudKit"
        case local = "local"
        /// The second fallback (`fallbackStoreURL`), after the store at `storeURL` failed.
        case localFallback = "local fallback"
    }

    /// A container and the store it actually opened.
    public struct Opened {
        public let container: ModelContainer
        public let store: OpenedStore

        public init(container: ModelContainer, store: OpenedStore) {
            self.container = container
            self.store = store
        }
    }

    /// What `makeContainer` made: a container, or the refusal of a store that must not be opened (pklnx/dokumentum-legacy#54), with the
    /// file that was refused.
    public enum MakeResult {
        case opened(Opened)
        case refused(StoreRefused, at: StoreFile)

        /// The opened store; `nil` when refused.
        public var opened: Opened? {
            if case .opened(let opened) = self { opened } else { nil }
        }

        /// The refusal; `nil` when a store opened.
        public var refusal: StoreRefused? {
            if case .refused(let refusal, _) = self { refusal } else { nil }
        }

        /// The file that was refused; `nil` when a store opened.
        public var refusedFile: StoreFile? {
            if case .refused(_, let file) = self { file } else { nil }
        }

        /// The opened store, for a caller that cannot be refused (an in-memory choice reads no file). Traps on a
        /// refusal, with a fixed text.
        public func requireOpened() -> Opened {
            guard case .opened(let opened) = self else { fatalError("A store that cannot be refused was refused") }
            return opened
        }
    }

    /// What a refused launch runs on: an empty store in memory, with no sample documents. It is the launch's
    /// effective choice, so everything that keys on `isOnDisk` (the repair, the trash purge, the processing queue,
    /// reminders, Spotlight, the settings suite) stays off, and nothing reads or writes the archive (pklnx/dokumentum-legacy#54, PR B).
    public nonisolated static let refusedLaunchChoice = StoreChoice.inMemory(seed: false)

    /// The launch's result for `result`, without touching global state: a store that opened keeps the requested
    /// choice; a refusal runs on a new in-memory store under `refusedLaunchChoice`, and names the file to check
    /// again (`url` for the archive's file, `fallbackURL` for the second fallback's).
    public static func launchResult(
        from result: MakeResult, requested: StoreChoice, url: URL, fallbackURL: URL
    ) -> LaunchResult {
        switch result {
        case .opened(let opened):
            return LaunchResult(
                choice: requested, opened: opened.store, container: opened.container, refusal: nil,
                fallbackURL: requested.isOnDisk ? fallbackURL : nil)
        case .refused(let refusal, let file):
            let throwaway = makeContainer(for: refusedLaunchChoice).requireOpened()
            return LaunchResult(
                choice: refusedLaunchChoice, opened: throwaway.store, container: throwaway.container,
                refusal: LaunchRefusal(reason: refusal.reason, file: file == .primary ? url : fallbackURL))
        }
    }

    /// The choice for this launch.
    public static func currentChoice() -> StoreChoice {
        StoreChoice.decide(
            isRunningTests: TestEnvironment.isRunningTests,
            arguments: ProcessInfo.processInfo.arguments,
            cloudKitAvailable: cloudKitAvailable())
    }

    /// Opens the store of the app's launch: the only place that records it in `opened` and `current`. Only the app's
    /// launch calls it. A refused store (`StoreRefused`) opens no store and no fallback store (pklnx/dokumentum-legacy#54): the result runs on
    /// a throwaway in-memory store (`refusedLaunchChoice`) and carries the refusal, which the app shows as its refused
    /// screen.
    /// - Parameters:
    ///   - choice: the requested choice; the result's `choice` is the effective one.
    ///   - url: the store file; only a DEBUG UI test launch passes a temporary one (`-UITestLocalStore`).
    ///   - fallbackURL: the second fallback's file, likewise.
    ///   - seed: fills an `.inMemory(seed: true)` store; unused otherwise.
    public static func openAtLaunch(
        _ choice: StoreChoice, at url: URL = storeURL, fallbackURL: URL = fallbackStoreURL,
        seed: (ModelContext) -> Void = { _ in }
    ) -> LaunchResult {
        let result = launchResult(
            from: makeContainer(for: choice, at: url, fallbackURL: fallbackURL, seed: seed), requested: choice,
            url: url, fallbackURL: fallbackURL)
        opened = result.opened
        current = result.container
        if let refusal = result.refusal {
            // The reason and whether iOS prewarmed this launch (pklnx/dokumentum-legacy#54: a prewarm before the first unlock may refuse a
            // readable archive), public: no path.
            let prewarm = ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"
            Log.store.fault(
                "Store refused: \(refusal.reason.rawValue, privacy: .public), prewarm \(prewarm ? "yes" : "no", privacy: .public)"
            )
        } else {
            Log.store.notice("Store opened: \(result.opened.rawValue, privacy: .public)")
        }
        return result
    }

    /// Creates the container for `choice` without changing any global state. A disk store tries CloudKit
    /// first (for `.cloudKit`), then a local store at the same file, then a local store at `fallbackURL`.
    /// Before the first step at a file, `StoreCompatibility.check` decides whether the file may be opened: a
    /// store that is too new, matches no known model or cannot be read is refused at once (`.refused`), with no
    /// local step, no fallback and no empty store (pklnx/dokumentum-legacy#54). A `StoreRefused` thrown by `opener` is a refusal too.
    /// - Parameters:
    ///   - url: the store file; tests pass a temporary one.
    ///   - fallbackURL: the second fallback's file; tests pass a temporary one.
    ///   - seed: fills an `.inMemory(seed: true)` store.
    ///   - opener: opens one configuration; `open(_:)` except in tests, which make one step fail without
    ///     CloudKit (a CloudKit configuration is never opened in a test).
    ///   - check: decides whether a store file may be opened; `StoreCompatibility.check` except in tests, which make
    ///     it throw.
    public static func makeContainer(
        for choice: StoreChoice,
        at url: URL = storeURL,
        fallbackURL: URL = fallbackStoreURL,
        seed: (ModelContext) -> Void = { _ in },
        opener: (ModelConfiguration) throws -> ModelContainer = { try ArchiveStore.open($0) },
        check: (URL) throws -> StoreCompatibility.Verdict = { try StoreCompatibility.check(at: $0) }
    ) -> MakeResult {
        if case .inMemory(let seeded) = choice {
            do {
                let container = try opener(configuration(for: choice, at: url))
                if seeded { seed(container.mainContext) }
                return .opened(Opened(container: container, store: seeded ? .sampleData : .inMemory))
            } catch {
                Log.store.fault("Could not create the in-memory store: \(Log.code(of: error), privacy: .public)")
                fatalError("Could not create the in-memory store")
            }
        }
        if let refusal = refusal(forFileAt: url, label: "Store check", check: check) {
            return .refused(refusal, at: .primary)
        }
        if choice == .cloudKit {
            do {
                return .opened(
                    Opened(container: try opener(configuration(for: .cloudKit, at: url)), store: .cloudKit))
            } catch let refusal as StoreRefused {
                return .refused(refusal, at: .primary)
            } catch {
                Log.store.error(
                    """
                    CloudKit store failed, using local storage: \(Log.code(of: error), privacy: .public) \
                    \(error.localizedDescription, privacy: .private)
                    """)
            }
        }
        do {
            return .opened(Opened(container: try opener(configuration(for: .local, at: url)), store: .local))
        } catch let refusal as StoreRefused {
            return .refused(refusal, at: .primary)
        } catch {
            Log.store.error(
                """
                Local store failed, trying the fallback store: \(Log.code(of: error), privacy: .public) \
                \(error.localizedDescription, privacy: .private)
                """)
        }
        if let refusal = refusal(forFileAt: fallbackURL, label: "Fallback store check", check: check) {
            return .refused(refusal, at: .fallback)
        }
        do {
            return .opened(
                Opened(
                    container: try opener(configuration(for: .local, at: fallbackURL)), store: .localFallback))
        } catch let refusal as StoreRefused {
            return .refused(refusal, at: .fallback)
        } catch {
            // The details only into the log, privately: the error contains the store's path, and a fatalError
            // message goes into crash reports as it is.
            Log.store.fault(
                "Could not create the store: \(Log.code(of: error), privacy: .public) \(String(describing: error), privacy: .private)"
            )
            fatalError("Could not create the store")
        }
    }

    /// The refusal for the store file at `url`, or `nil` when it may be opened. Logs the verdict. In a test run
    /// at a live path the check throws `LiveStorePathRefused` before it reads; nothing is decided here then, and
    /// the opener refuses the path as it always did. Any other error of the check is a refusal (`unreadable`):
    /// the gate never fails open.
    private static func refusal(
        forFileAt url: URL, label: String, check: (URL) throws -> StoreCompatibility.Verdict
    ) -> StoreRefused? {
        do {
            let verdict = try check(url)
            Log.store.notice("\(label, privacy: .public): \(verdict.logText, privacy: .public)")
            return verdict.refusal
        } catch is LiveStorePathRefused {
            return nil
        } catch {
            Log.store.notice("\(label, privacy: .public): failed(\(Log.code(of: error), privacy: .public))")
            return StoreRefused(.unreadable)
        }
    }

    /// The configuration for `choice` with its store file at `url`; it opens nothing.
    public nonisolated static func configuration(for choice: StoreChoice, at url: URL = storeURL)
        -> ModelConfiguration
    {
        switch choice {
        case .inMemory:
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        case .cloudKit:
            ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .private(cloudKitContainerIdentifier))
        case .local:
            ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        }
    }

    /// A container for `configuration` through the migration plan. A store on disk gets its folder first.
    /// In a test run it refuses the live store paths (`isLiveStorePath`) before it touches the disk, so a
    /// bug or a mutation that points a test at them fails instead of writing there.
    /// A store on disk is checked first (`StoreCompatibility`): one that is too new, matches no known model or
    /// cannot be read throws `StoreRefused` before the folder is created and before the store is touched.
    public nonisolated static func open(_ configuration: ModelConfiguration) throws -> ModelContainer {
        try refuseLiveStorePath(configuration.url, isRunningTests: TestEnvironment.isRunningTests)
        if !configuration.isStoredInMemoryOnly {
            if let refusal = try StoreCompatibility.check(at: configuration.url).refusal { throw refusal }
            try FileManager.default.createDirectory(
                at: configuration.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        return try ModelContainer(
            for: schema, migrationPlan: DokumentumMigrationPlan.self, configurations: configuration)
    }

    /// The identifier Core Data gives the store file of `container` (`NSStoreUUIDKey` in the file's metadata), the
    /// `storeIdentifier` that the CloudKit mirroring's events carry (`NSPersistentCloudKitContainer.Event`) and that
    /// `NSPersistentStoreRemoteChange` and the persistent history name. The trash purge counts only the imports of
    /// this identifier (pklnx/dokumentum-legacy#16, part 1b, N2; delta plan review item 3). `nil` for an in-memory store or a file that cannot
    /// be read: the purge's gate then stays shut, which is safe. `StoreIdentifierTests` checks the value against the
    /// remote-change notification and the history of a save.
    public nonisolated static func storeIdentifier(of container: ModelContainer) -> String? {
        guard let configuration = container.configurations.first, !configuration.isStoredInMemoryOnly else {
            return nil
        }
        do {
            let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
                type: .sqlite, at: configuration.url)
            return metadata[NSStoreUUIDKey] as? String
        } catch {
            Log.store.error("Store identifier not read: \(Log.code(of: error), privacy: .public)")
            return nil
        }
    }

    /// A test run asked to open a store at a live path (`isLiveStorePath`).
    public struct LiveStorePathRefused: Error, Equatable {
        public let url: URL

        public init(url: URL) { self.url = url }
    }

    /// The folder of the live store and its fallback, with their `-wal`, `-shm` and external data files.
    public nonisolated static var liveStoreFolder: URL { storeURL.deletingLastPathComponent() }

    /// Whether `url` lies where the real archive lives: inside `liveStoreFolder`, or in an app group
    /// container (`group.space.pklnx.dokumentum`: `Group Containers` on macOS, `Shared/AppGroup` on iOS).
    /// The group container is matched by its path, without asking the system for it. Links count: the path is
    /// judged as written and as the file system reaches it, also when the link, its target or the parts below it do
    /// not exist yet; a path that cannot be resolved with certainty is live (`LiveStorePath`).
    public nonisolated static func isLiveStorePath(_ url: URL) -> Bool {
        LiveStorePath.isLive(url)
    }

    /// `isLiveStorePath` against another live folder, resolved on each call; tests use a stand-in for the real one.
    nonisolated static func isLiveStorePath(_ url: URL, liveFolder: URL) -> Bool {
        LiveStorePath.isLive(url, liveFolder: liveFolder)
    }

    /// Throws `LiveStorePathRefused` when a test run would open a store at a live path; does nothing
    /// outside tests.
    public nonisolated static func refuseLiveStorePath(_ url: URL, isRunningTests: Bool) throws {
        if isRunningTests && isLiveStorePath(url) {
            Log.store.fault("A test tried to open a live store path; refused")
            throw LiveStorePathRefused(url: url)
        }
    }

    /// The same refusal against a stand-in live folder. Internal, for guarded writers' tests.
    nonisolated static func refuseLiveStorePath(_ url: URL, isRunningTests: Bool, liveFolder: URL) throws {
        if isRunningTests && isLiveStorePath(url, liveFolder: liveFolder) {
            Log.store.fault("A test tried to write at a live store path; refused")
            throw LiveStorePathRefused(url: url)
        }
    }

    /// Whether this build can open a CloudKit store. On macOS that needs the CloudKit entitlement: an
    /// unsigned or ad hoc build (agents' local builds, Xcode Cloud's tests) has none and opens a local
    /// store. iOS has no public API to read an entitlement, and every iOS build carries it (pklnx/dokumentum-legacy#22).
    public nonisolated static func cloudKitAvailable() -> Bool {
        #if os(macOS)
            cloudKitAvailable(iCloudServices: entitlement("com.apple.developer.icloud-services"))
        #else
            true
        #endif
    }

    /// Whether the value of the `com.apple.developer.icloud-services` entitlement includes CloudKit.
    public nonisolated static func cloudKitAvailable(iCloudServices value: Any?) -> Bool {
        (value as? [String])?.contains("CloudKit") ?? false
    }

    #if os(macOS)
        /// The value of one of this process's entitlements; `nil` when it has none.
        nonisolated static func entitlement(_ key: String) -> Any? {
            guard let task = SecTaskCreateFromSelf(nil) else { return nil }
            return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        }
    #endif
}
