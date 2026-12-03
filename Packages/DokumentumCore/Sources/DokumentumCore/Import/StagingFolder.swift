import Foundation
import Synchronization

/// The folder in which one pick's photos wait between their uses (pklnx/dokumentum-legacy#73, item 2): `<root>/<UUID>/`, a file per photo
/// named by its place in the selection. The app's root is `<tmp>/PhotoImport`. The same folder holds the PDF an image
/// import builds (pklnx/dokumentum-legacy#451, `DocumentImporter`): `<root>/<UUID>/document.pdf` under `<tmp>/PDFBuild`, removed when the
/// import ends.
///
/// **Removal.** The app removes the folder itself when the pick ends (Save once its import returned, Cancel, a failed
/// or cancelled pick), off the main actor. `remove()` runs once; later calls do nothing. `deinit` calls it too, and
/// every `StagedImageFile` holds the folder, so a folder whose pick ended in a way nobody listed goes with its last
/// reference. That removal runs synchronously wherever the last reference goes, which can be the main thread: it is
/// a safety net behind the explicit removals, which leave it nothing to do, and not something to rely on for timing.
public final class StagingFolder: Sendable {
    /// Writes a photo's bytes to a file; tests pass their own.
    public typealias Writer = @Sendable (_ data: Data, _ url: URL) throws -> Void

    /// Writes atomically, with the default file protection.
    public static let atomicWriter: Writer = { data, url in try data.write(to: url, options: .atomic) }

    public let url: URL
    private let write: Writer
    private let removed = Mutex(false)

    /// Creates `<root>/<UUID>/` (and `root` when it is missing). Throws when it cannot be created, for example when
    /// `root` is a file.
    public init(root: URL, write: @escaping Writer = StagingFolder.atomicWriter) throws {
        url = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        self.write = write
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { remove() }

    /// Writes `data` as `<folder>/<index>` and returns its source.
    public func stage(_ data: Data, index: Int) throws -> StagedImageFile {
        let file = url.appending(path: String(index), directoryHint: .notDirectory)
        try write(data, file)
        return StagedImageFile(url: file, folder: self)
    }

    /// Removes the folder and its files, once.
    public func remove() {
        let first = removed.withLock { removed in
            defer { removed = true }
            return !removed
        }
        guard first else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Log.importing.error("Photo staging folder not removed: \(Log.code(of: error), privacy: .public)")
        }
    }

    /// Removes every folder directly in `root`: what a crash or a kill left there. Files and `root` itself stay.
    public static func removeLeftovers(in root: URL) {
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
        var removedCount = 0
        for entry in entries where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            do {
                try FileManager.default.removeItem(at: entry)
                removedCount += 1
            } catch {
                Log.importing.error("Photo staging leftover not removed: \(Log.code(of: error), privacy: .public)")
            }
        }
        if removedCount > 0 {
            Log.importing.notice("Photo staging leftovers removed: \(removedCount, privacy: .public)")
        }
    }

    /// Whether the launch may remove leftovers from the temporary folder: only where that folder is the app's own. On
    /// iOS it always is. On the Mac only when the app runs sandboxed (`APP_SANDBOX_CONTAINER_ID` is set); the unsigned
    /// build (local runs, tests, the pre-merge gate) has no sandbox, so its temporary folder is the user's, shared
    /// with every other Dokumentum process on the machine.
    public static func removesLeftoversAtLaunch(isIOS: Bool, environment: [String: String]) -> Bool {
        isIOS || environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// `removesLeftoversAtLaunch(isIOS:environment:)` for this process.
    public static var removesLeftoversAtLaunch: Bool {
        #if os(iOS)
            let isIOS = true
        #else
            let isIOS = false
        #endif
        return removesLeftoversAtLaunch(isIOS: isIOS, environment: ProcessInfo.processInfo.environment)
    }
}
