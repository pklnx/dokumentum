import Darwin
import Foundation

/// Decides whether a path lies where the real archive lives (`ArchiveStore.isLiveStorePath`, pklnx/dokumentum-legacy#54, item 8). The
/// guard compares two forms of the path with the live folder: the form as written, and the physical form, which
/// is the path the file system reaches. The physical form follows every link, also one whose target or whose
/// parts below it do not exist yet (`physicalPath`); `resolvingSymlinksInPath` leaves such a link unresolved.
enum LiveStorePath {
    /// The most links one resolution follows; the kernel stops at 32 as well.
    static let maxLinkHops = 32
    private static let dataVolumePrefix = "/System/Volumes/Data"
    private static let groupName = "group.space.pklnx.dokumentum"

    /// The live folder in the forms the comparison needs: its components as written, and as the file system reaches
    /// them. `physical` is `nil` when the folder cannot be resolved; the written form decides alone then, so a folder
    /// that cannot be resolved never makes every path live.
    struct Folder: Sendable {
        let written: [String]
        let physical: [String]?

        init(_ url: URL) {
            written = LiveStorePath.components(of: url.standardizedFileURL.path(percentEncoded: false))
            physical = LiveStorePath.physicalPath(url.path(percentEncoded: false)).map {
                LiveStorePath.components(of: $0)
            }
        }
    }

    /// The default live folder, resolved once.
    static let defaultFolder = Folder(ArchiveStore.liveStoreFolder)

    /// Whether `url` is a live path, against `liveFolder` resolved on each call (tests pass a stand-in folder).
    static func isLive(_ url: URL, liveFolder: URL) -> Bool {
        isLive(url, folder: { Folder(liveFolder) })
    }

    /// Whether `url` is a live path against the default live folder.
    static func isLive(_ url: URL) -> Bool {
        isLive(url, folder: { defaultFolder })
    }

    /// 1. The written form first, against the written live folder and the group rules, without the physical
    ///    resolution: a real live path, the share queue's real group container included, ends here.
    /// 2. The physical form of the raw path (never the standardized one, which has already lost a link in front of a
    ///    `..`), against both forms of the live folder. A path that cannot be resolved with certainty counts as live.
    private static func isLive(_ url: URL, folder: () -> Folder) -> Bool {
        let writtenParts = components(of: url.standardizedFileURL.path(percentEncoded: false))
        if matches(writtenParts, folders: []) { return true }
        let live = folder()
        if matches(writtenParts, folders: [live.written]) { return true }
        guard let physical = physicalPath(url.path(percentEncoded: false)) else { return true }
        let folders = [live.written] + (live.physical.map { [$0] } ?? [])
        return matches(writtenParts, folders: folders) || matches(components(of: physical), folders: folders)
    }

    /// The lower-cased components of `path`. Case is ignored for every rule: the data volume may ignore it, and
    /// ignoring it can only over-refuse on a volume that does not.
    static func components(of path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map { $0.lowercased() }
    }

    /// The rules: inside one of `folders`, a `Group Containers` component, `/Shared/AppGroup/`, or the group's name.
    private static func matches(_ parts: [String], folders: [[String]]) -> Bool {
        for folder in folders where !folder.isEmpty && parts.starts(with: folder) { return true }
        if parts.contains("group containers") { return true }
        let joined = "/" + parts.joined(separator: "/") + "/"
        return joined.contains("/shared/appgroup/") || joined.contains(groupName)
    }

    /// The path the file system reaches for the absolute `path`, with the parts that do not exist yet added back
    /// unchanged; `nil` when that cannot be said for certain, which the caller counts as live.
    /// - Walks the ancestors on the path string with `NSString` (the URL form of a prefix ending in `..` stops at a
    ///   fixed point such as `/a/b/../` and never reaches a base). The first prefix, from the full path upwards,
    ///   that `realpath` resolves is the base.
    /// - A prefix that `realpath` cannot resolve and that is a link is followed through its text (`readlink`), with
    ///   the parts stripped so far added back. This holds for every error except ELOOP: a link whose target cannot
    ///   be resolved for another reason (a folder that cannot be searched, the sandbox) is judged by where it points,
    ///   not by its own name. ELOOP stays a plain name: `realpath` gives it only where the kernel does too.
    /// - `nil` when the stripped parts hold `.` or `..`, when the links pass `maxLinkHops`, when `readlink` fails or
    ///   the walk reaches `/` without a base.
    static func physicalPath(_ path: String, hops: Int = 0) -> String? {
        guard hops <= maxLinkHops, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        var stripped: [String] = []  // the removed parts, last one first
        var prefix = path
        while true {
            let resolved = realPath(prefix)
            if let base = resolved.path {
                if stripped.contains(where: { $0 == "." || $0 == ".." }) { return nil }
                return join(dropDataVolume(base), stripped.reversed())
            }
            if resolved.error != ELOOP, isLink(prefix) {
                guard let target = linkText(prefix) else { return nil }
                let parent = (prefix as NSString).deletingLastPathComponent
                let joined = target.hasPrefix("/") ? target : parent + "/" + target
                return physicalPath(join(joined, stripped.reversed()), hops: hops + 1)
            }
            let parent = (prefix as NSString).deletingLastPathComponent
            if parent == prefix || parent.isEmpty { return nil }
            stripped.append((prefix as NSString).lastPathComponent)
            prefix = parent
        }
    }

    private static func join(_ base: String, _ parts: [String]) -> String {
        parts.isEmpty ? base : (base == "/" ? "" : base) + "/" + parts.joined(separator: "/")
    }

    /// `realpath` drops no `/System/Volumes/Data` prefix itself; the firmlinked form names the same files.
    private static func dropDataVolume(_ path: String) -> String {
        guard path == dataVolumePrefix || path.hasPrefix(dataVolumePrefix + "/") else { return path }
        let rest = String(path.dropFirst(dataVolumePrefix.count))
        return rest.isEmpty ? "/" : rest
    }

    /// `realpath` with its error code, read inside the call so that nothing can run between the call and the read
    /// (as in `StoreCompatibility`). `error` is 0 when `path` is set.
    private static func realPath(_ path: String) -> (path: String?, error: Int32) {
        guard let resolved = realpath(path, nil) else { return (nil, errno) }
        defer { free(resolved) }
        return (String(cString: resolved), 0)
    }

    private static func isLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    private static func linkText(_ path: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = readlink(path, &buffer, Int(PATH_MAX))
        guard count > 0, count < Int(PATH_MAX) else { return nil }
        return String(validating: buffer[0..<count], as: UTF8.self)
    }
}
