import DokumentumCore
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization

/// Every container helper turns on `SQLLog` first: Core Data reads that setting once per process, when the
/// first persistent container or store is created (a container that loads no store counts, pklnx/dokumentum-legacy#275), so a test
/// that creates any Core Data container another way calls `SQLLog.enable()` before it.
extension TestSupport {
    /// A fresh in-memory archive with the app's schema and migration plan, never synced. It lives until the
    /// end of the test run (`ContainerKeeper`).
    @discardableResult
    public static func makeContainer() throws -> ModelContainer {
        SQLLog.enable()
        return try keepAlive(ArchiveStore.open(ArchiveStore.configuration(for: .inMemory(seed: false))))
    }

    /// A fresh archive in a new temporary folder, never synced. For tests that need a file: store change
    /// notifications (in-memory stores all report `/dev/null` as their URL), SQL evidence, reopening.
    public static func makeContainerOnDisk() throws -> ModelContainer {
        try makeContainerOnDisk(at: makeTemporaryDirectory().appending(path: "Test.store"))
    }

    /// The archive in the store file at `url` (created if missing), never synced. For tests that open the
    /// same file again. It lives until the end of the test run (`ContainerKeeper`).
    public static func makeContainerOnDisk(at url: URL) throws -> ModelContainer {
        SQLLog.enable()
        return try keepAlive(ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url)))
    }

    /// Keeps a container that a test got from elsewhere (`ArchiveStore.makeContainer`) alive until the end
    /// of the test run, like the ones from `makeContainer()`: an autosave or a task that outlives its test
    /// never finds its container gone.
    @discardableResult
    public static func keepAlive(_ container: ModelContainer) -> ModelContainer {
        ContainerKeeper.shared.keep(container)
        return container
    }

    /// A new, empty temporary folder of its own. It is removed when the test process exits
    /// (`TemporaryDirectories`), not at the end of the test: a container from `makeContainerOnDisk` or
    /// `keepAlive` keeps its store open until the process ends.
    public static func makeTemporaryDirectory() throws -> URL {
        try TemporaryDirectories.shared.make()
    }
}

/// The temporary folders a test process created. `removeAll()` runs once when the process exits (`atexit`,
/// registered with the first folder of the shared registry), so stores that tests keep open until the end stay
/// usable and a normal run leaves nothing behind (pklnx/dokumentum-legacy#54, item 9). A process killed or crashed leaves its folders,
/// as before.
///
/// What protects everything else in `$TMPDIR` is that only the paths this registry created and registered are
/// removed: nothing is found by scanning, so a folder of another run or process is never a candidate. A path that
/// is no longer a real directory (replaced by a symbolic link, say) is skipped, never followed. The name check
/// (`isOwnFolder`) is a cheap assertion of that invariant; it cannot fail for a registered URL and protects nothing
/// by itself.
public final class TemporaryDirectories: Sendable {
    public static let prefix = "DokumentumTests-"
    /// The registry `TestSupport.makeTemporaryDirectory()` uses; the only one that installs the exit hook.
    public static let shared = TemporaryDirectories(installsExitHook: true)

    private struct State {
        var folders: [URL] = []
        var exitHookInstalled = false
    }

    private let parent: URL
    private let installsExitHook: Bool
    private let state = Mutex(State())

    /// `parent` is for the test of this type. Only the shared registry passes `installsExitHook: true`: the hook
    /// runs `shared.removeAll()`, so any other registry with a hook would install it for the wrong one.
    public init(parent: URL = FileManager.default.temporaryDirectory, installsExitHook: Bool = false) {
        self.parent = parent
        self.installsExitHook = installsExitHook
    }

    /// A new, empty folder `DokumentumTests-<UUID>` in `parent`, registered for removal.
    public func make() throws -> URL {
        let url = parent.appending(path: "\(Self.prefix)\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let install = state.withLock { state -> Bool in
            state.folders.append(url)
            let install = installsExitHook && !state.exitHookInstalled
            state.exitHookInstalled = state.exitHookInstalled || install
            return install
        }
        if install { atexit { TemporaryDirectories.shared.removeAll() } }
        return url
    }

    /// The folders created and not yet removed.
    public var folders: [URL] { state.withLock { $0.folders } }

    /// Whether this registry has installed the exit hook (only `shared` ever does).
    public var hasInstalledExitHook: Bool { state.withLock { $0.exitHookInstalled } }

    /// Removes every registered folder that is still a real directory; returns how many went.
    @discardableResult
    public func removeAll() -> Int {
        let pending = state.withLock { state -> [URL] in
            defer { state.folders = [] }
            return state.folders
        }
        var removed = 0
        for url in pending where isOwnFolder(url) && isRealDirectory(url) {
            // A test that failed before restoring a mode-000 folder (the folder itself or any below it) would make
            // the removal fail without a trace, so the whole tree is made accessible first.
            makeAccessible(url)
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// A directory itself, not a link to one: `attributesOfItem` uses `lstat` and does not follow symbolic links.
    private func isRealDirectory(_ url: URL) -> Bool {
        let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        return type == .typeDirectory
    }

    /// Sets mode 700 on `url` and on every real directory below it.
    private func makeAccessible(_ url: URL) {
        guard isRealDirectory(url) else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        let children = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        for child in children { makeAccessible(url.appending(path: child)) }
    }

    /// `DokumentumTests-<UUID>` as a direct child of `parent`. An assertion only: it holds for every URL `make()`
    /// registers; the protection is that only registered paths are removed.
    private func isOwnFolder(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix(Self.prefix), UUID(uuidString: String(name.dropFirst(Self.prefix.count))) != nil
        else { return false }
        return url.deletingLastPathComponent().standardizedFileURL.path
            == parent.standardizedFileURL.path
    }
}

/// Holds every test container until the process ends.
///
/// A kept store on disk keeps its files open, about three descriptors (the store, `-wal`, `-shm`), so the
/// `DokumentumCoreTests` process holds some 2,400 of them by its end. The iOS simulator starts a test process with a
/// soft limit of 2,560 open files (macOS runs had far more), and past it every open fails: a store opens as unreadable,
/// text recognition aborts the process (pklnx/dokumentum-legacy#384, fix round 2). The keeper raises the soft limit to `openFileLimit` when it
/// is made, before it keeps the first container.
public final class ContainerKeeper: Sendable {
    public static let shared = ContainerKeeper()

    /// The soft limit of open files a test process gets (`OPEN_MAX`), or the hard limit if that is lower.
    public static let openFileLimit: rlim_t = 10_240

    private let containers = Mutex<[ModelContainer]>([])

    init() {
        Self.raiseOpenFileLimit()
    }

    /// Raises the soft limit of open files to `openFileLimit`, or the hard limit if that is lower; never lowers it.
    /// `ContainerTests.aKeptContainerRaisesTheOpenFileLimit` checks the result.
    private static func raiseOpenFileLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        let wanted = min(openFileLimit, limit.rlim_max)
        guard limit.rlim_cur < wanted else { return }
        limit.rlim_cur = wanted
        setrlimit(RLIMIT_NOFILE, &limit)
    }

    public func keep(_ container: ModelContainer) {
        containers.withLock { $0.append(container) }
    }
}
