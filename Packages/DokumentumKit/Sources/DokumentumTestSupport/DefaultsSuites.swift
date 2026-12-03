import Foundation
import Synchronization

/// A defaults suite of the test's own (pklnx/dokumentum-legacy#387): a unique name for a suite the test reads and writes through
/// `UserDefaults(suiteName:)` or a type that takes a `defaultsSuite`, and `remove()` in a `defer`. Clearing
/// the domain with `removePersistentDomain(forName:)` alone leaves the suite's plist behind on macOS, in
/// `~/Library/Preferences` — one file per suite and run, which adds up over thousands of runs. `remove()`
/// takes the file away too, by its exact name: the file of this suite only, never a pattern.
///
/// `cfprefsd` rewrites the plist of a removed suite with the empty state up to about fifteen seconds after
/// the removal — measured on the build machine; it happens even after the process that used the suite has ended —
/// so a deletion at the removal alone does not stick. `remove()` therefore also registers the suite with
/// `RemovedSuitePlists`, whose exit hook deletes the file once more when the test process ends. The hook
/// catches only suites removed more than about ten seconds before the process ends: a short or filtered
/// run still leaves about one file per written suite. The first suite use of a process runs the janitor
/// (`SuitePlistJanitor`), which sweeps those files up on a later test run, one that starts five minutes
/// or more after the last.
///
/// On iOS the simulator's container is thrown away with the simulator, and on Linux `UserDefaults` keeps
/// suites in memory only, so the file is a macOS matter alone.
public struct TestDefaultsSuite: Sendable {
    /// The prefix the suites share with the tests' temporary folders, and the first rule of
    /// `isOwnSuiteName`; the janitor deletes only files whose name passes the whole check.
    public static let prefix = "DokumentumTests-"

    /// `DokumentumTests-<topic>-<UUID>`: the topic says what the suite is for, the UUID keeps the suites of
    /// parallel tests apart.
    public let name: String

    public init(topic: String) {
        #if os(macOS)
            // The process's first suite use runs the janitor (pklnx/dokumentum-legacy#397): it sweeps the plists earlier test
            // processes left in ~/Library/Preferences before this one writes its own.
            SuitePlistJanitor.shared.sweepOnce()
        #endif
        name = "\(Self.prefix)\(topic)-\(UUID().uuidString)"
    }

    /// Whether `name` is the name of a suite this module made: the prefix, a topic, `-`, and a UUID at the
    /// end. The exit hook deletes files by name alone, so it refuses every name that is not such a suite's.
    static func isOwnSuiteName(_ name: String) -> Bool {
        guard name.hasPrefix(prefix), !name.contains("/") else { return false }
        // A UUID string is 36 characters; the name ends in `-` and then the UUID.
        let uuid = name.suffix(36)
        return name.dropLast(36).hasSuffix("-") && UUID(uuidString: String(uuid)) != nil
    }

    /// Removes the suite's values and, on macOS, its plist file. Call from a `defer`.
    public func remove() {
        UserDefaults().removePersistentDomain(forName: name)
        RemovedSuitePlists.shared.register(name)
        #if os(macOS)
            try? FileManager.default.removeItem(at: plistURL)
        #endif
    }

    #if os(macOS)
        /// The suite's plist: `cfprefsd` writes it on the suite's first change and leaves it behind even after
        /// `removePersistentDomain`.
        public var plistURL: URL { suitePlistURL(name) }
    #endif
}

/// The plists of the suites a test process removed, so that the exit hook can delete them again: `cfprefsd`
/// may write a removed suite's empty plist back after the removal (see `TestDefaultsSuite`), and a deletion
/// only sticks once more than about ten seconds have passed. The pattern is `TemporaryDirectories`
/// (DokumentumCoreTestSupport), with the same rules: `shared` is the only registry that installs the exit
/// hook, and only files whose name `TestDefaultsSuite.isOwnSuiteName` accepts are deleted. Internal, like
/// its test entry points: no other module hands names to it.
final class RemovedSuitePlists: Sendable {
    /// The registry `TestDefaultsSuite.remove()` uses; the only one that installs the exit hook.
    static let shared = RemovedSuitePlists(installsExitHook: true)

    private struct State {
        var names: Set<String> = []
        /// The one registration that may install the exit hook; the same lock that claims it installs
        /// the hook, so a reader never sees a claim without the hook that goes with it.
        var exitHookClaimed = false
        /// Whether the exit hook is in place. Set with the hook, never by the claim alone, so
        /// `hasInstalledExitHook` never says a hook that was never installed is there.
        var exitHookInstalled = false
    }

    private let installsExitHook: Bool
    private let state = Mutex(State())

    /// `installsExitHook: true` only for `shared`: the hook runs `shared.removeAll()`, so any other registry
    /// with a hook would install it for the wrong one.
    init(installsExitHook: Bool = false) {
        self.installsExitHook = installsExitHook
    }

    /// The names registered and not yet cleared.
    var names: Set<String> { state.withLock { $0.names } }

    /// Whether this registry has installed the exit hook (only `shared` ever does).
    var hasInstalledExitHook: Bool { state.withLock { $0.exitHookInstalled } }

    /// Registers the name of a removed suite; the first registration installs the exit hook. The claim
    /// and the `atexit` call share one lock (pklnx/dokumentum-legacy#397, delta review N2): with the install outside it, a
    /// parallel registration could claim first and leave `hasInstalledExitHook` false for the moment
    /// in between, a possible flake of `removalRegistersTheSuiteAndInstallsTheExitHook`. `atexit`
    /// does not touch this mutex, so calling it under the lock is safe.
    func register(_ name: String) {
        state.withLock { state in
            state.names.insert(name)
            guard installsExitHook, !state.exitHookClaimed else { return }
            state.exitHookClaimed = true
            #if os(macOS)
                atexit { RemovedSuitePlists.shared.removeAll() }
                state.exitHookInstalled = true
            #endif
        }
    }

    /// Deletes every registered suite's plist, the exact name of each, and clears the registry. What the
    /// exit hook runs; a test of this type calls it directly. Only names of suites this module made go;
    /// a name that `isOwnSuiteName` refuses is skipped. Returns how many files went.
    @discardableResult
    func removeAll() -> Int {
        let pending = state.withLock { state -> Set<String> in
            defer { state.names = [] }
            return state.names
        }
        var removed = 0
        #if os(macOS)
            for name in pending where TestDefaultsSuite.isOwnSuiteName(name) {
                if (try? FileManager.default.removeItem(at: suitePlistURL(name))) != nil { removed += 1 }
            }
        #endif
        return removed
    }
}

#if os(macOS)
    /// The janitor (pklnx/dokumentum-legacy#397): `cfprefsd` writes a removed suite's empty plist back even after the process has
    /// ended, so the exit hook of `RemovedSuitePlists` — it runs when the process ends — catches only what
    /// came back before that, and a short or filtered run still leaves about one file per written suite.
    /// A later test process sweeps them up: once per process, at its first `TestDefaultsSuite` use, the
    /// janitor deletes the `DokumentumTests-*.plist` regular files of its folder that are older than
    /// `ageLimit` and whose name `TestDefaultsSuite.isOwnSuiteName` accepts. It lists the folder, without
    /// descending, and deletes each file by its exact path, never a pattern handed to a delete; a file
    /// younger than `ageLimit` stays, because a test process running in parallel may still be waiting for
    /// the plist of one of its suites to come back. What the runs of a machine have left is therefore gone
    /// on a later test run that makes a suite and starts five minutes or more after the last one
    /// (testing.md, "Defaults suites"); the one-off cleanup there remains for the older dot form, whose
    /// name the check refuses.
    ///
    /// A value with its own folder and its own once-claim, the shape of `RemovedSuitePlists`: `shared`
    /// sweeps `~/Library/Preferences` and is the only one `TestDefaultsSuite` uses; the tests make their
    /// own on a temporary folder, so none of them ever touches the real one.
    final class SuitePlistJanitor: Sendable {
        /// The janitor of the test process: the folder is `~/Library/Preferences`.
        static let shared = SuitePlistJanitor(
            folder: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences"))

        /// How old a file must be for the janitor to take it: a younger one may belong to a test process
        /// still running. Its own exit hook takes the file once it came back, and a late write-back that
        /// the hook misses is left for the sweep of a later run.
        static let ageLimit: TimeInterval = 5 * 60

        /// The environment variable that switches the sweep off: the value `0` does, anything else (or no
        /// variable) leaves it on. The first run after the janitor arrived deletes the old
        /// `DokumentumTests-*.plist` files of the machine by their exact names; a machine that must keep
        /// them sets `DOKUMENTUM_PLIST_JANITOR=0` for the test process.
        static let disableVariable = "DOKUMENTUM_PLIST_JANITOR"

        /// Whether `environment` switches the sweep off: the variable set to `0`.
        static func isDisabled(in environment: [String: String]) -> Bool { environment[disableVariable] == "0" }

        /// The folder this janitor sweeps.
        let folder: URL

        /// The once-per-process claim: the first `sweepOnce` sets it inside its lock, so exactly one
        /// sweep runs per janitor, however many tests make a suite.
        private let claimed = Mutex(false)

        init(folder: URL) {
            self.folder = folder
        }

        /// Whether this janitor has claimed its one sweep. `TestDefaultsSuite.init` claims `shared`'s, so a
        /// test pins the wiring by making a suite and reading this; the sweep itself is pinned by the
        /// files `sweepOnce` deletes, since a claim alone proves no deletion.
        var hasClaimed: Bool { claimed.withLock { $0 } }

        /// Runs the sweep once: the first call claims and, unless `disableVariable` is `0` in
        /// `environment`, sweeps; the rest pay one mutex lock. The claim is made either way.
        func sweepOnce(environment: [String: String] = ProcessInfo.processInfo.environment) {
            let first = claimed.withLock { claimed -> Bool in
                if claimed { return false }
                claimed = true
                return true
            }
            if first, !Self.isDisabled(in: environment) { sweep() }
        }

        /// Deletes the `DokumentumTests-*.plist` regular files of `folder` that are older than `ageLimit`
        /// and whose name `TestDefaultsSuite.isOwnSuiteName` accepts, each by its exact path; a directory
        /// or a symlink with such a name is not a plist the tests wrote and stays. A file without a
        /// readable modification date stays: only a date that says old is old enough.
        func sweep() {
            let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
            guard
                let entries = try? FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: keys, options: [.skipsSubdirectoryDescendants])
            else { return }
            let cutoff = Date().addingTimeInterval(-Self.ageLimit)
            for entry in entries {
                guard
                    entry.pathExtension == "plist",
                    TestDefaultsSuite.isOwnSuiteName(entry.deletingPathExtension().lastPathComponent),
                    let values = try? entry.resourceValues(forKeys: Set(keys)),
                    values.isRegularFile == true,
                    let modified = values.contentModificationDate,
                    modified < cutoff
                else { continue }
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    /// The suite's plist in the user's Preferences folder: the exact name, never a pattern.
    private func suitePlistURL(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences/\(name).plist")
    }
#endif
