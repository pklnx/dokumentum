import CoreData
import Foundation
import SwiftData

/// A store was refused: it was written by a newer build, matches no model this build knows, or cannot be read.
/// Nothing was opened, migrated or written. It carries no path, so it is safe in logs and crash text (pklnx/dokumentum-legacy#54).
public struct StoreRefused: Error, Hashable, Sendable {
    public enum Reason: String, Sendable {
        /// The file carries a model version above this build's current one.
        case tooNew
        /// The file matches none of the versions of `DokumentumMigrationPlan.schemas`, and no newer version number.
        case incompatible
        /// The store's path cannot be stat'ed (any error but "no such file"), a link or a directory sits at the store
        /// path, a link in the folder path is broken, or the file exists and is not empty but its metadata cannot be
        /// read.
        case unreadable
    }

    public let reason: Reason

    public init(_ reason: Reason) { self.reason = reason }
}

/// Decides, before a store is opened, whether this build may open the store file: it compares the file's model
/// with every version of the migration plan. The check reads the file's metadata only and never adds the store to
/// a coordinator, so it cannot start a migration (pklnx/dokumentum-legacy#54; `docs/development/data-model.md`, "Data model and sync").
///
/// **Side effect:** the metadata read writes the store's `-shm` file (and creates `-wal` and `-shm` when they are
/// missing). It never changes the store file or a live `-wal`.
public enum StoreCompatibility {
    public enum Verdict: Equatable, Sendable {
        /// No store yet (a first launch): the file is empty, or its name is missing inside a folder that exists
        /// (`lstat` answers ENOENT and the nearest existing ancestor is a folder). Any other stat error is
        /// `unreadable`. Known limit: any existing folder is trusted, so an empty mount point reached through a valid
        /// folder link, or a gone volume with no link in its path, reads as `absent`; the app's container is never
        /// on such a path.
        case absent
        /// The file matches a version of the plan; `isCurrent` is true only for the last one. An older version is
        /// migrated by the plan's stages when the store opens.
        case compatible(isCurrent: Bool)
        case tooNew
        case incompatible
        /// The store cannot be read: `code` is `NSPOSIXErrorDomain <errno>` for a path that cannot be stat'ed,
        /// `notAFile` for a directory or a link (dangling or not) at the store path, `brokenLink` for a link in the
        /// folder path that does not resolve, or the error domain and code of a failed metadata read. Safe to log
        /// as public.
        case unreadable(code: String)

        /// The refusal for a verdict that must not be opened; `nil` for the others.
        public var refusal: StoreRefused? {
            switch self {
            case .absent, .compatible: nil
            case .tooNew: StoreRefused(.tooNew)
            case .incompatible: StoreRefused(.incompatible)
            case .unreadable: StoreRefused(.unreadable)
            }
        }

        /// The text of the launch log (`Store check: ...`): no path, public.
        public var logText: String {
            switch self {
            case .absent: "absent"
            case .compatible(let isCurrent): "compatible(isCurrent: \(isCurrent))"
            case .tooNew: "tooNew"
            case .incompatible: "incompatible"
            case .unreadable(let code): "unreadable(\(code))"
            }
        }
    }

    /// The code of `Verdict.unreadable` for a path that is not a regular file.
    public nonisolated static let notAFile = "notAFile"

    /// The code of `Verdict.unreadable` for a link in the store's folder path that does not resolve (a gone volume).
    public nonisolated static let brokenLink = "brokenLink"

    /// The result of one `lstat` or `stat`. `errno` is read inside the closure that makes the call, so nothing can
    /// overwrite it first.
    enum StatResult {
        case found(mode: mode_t, size: Int64)
        case failed(errno: Int32)
    }

    nonisolated static func statPath(_ url: URL, followLinks: Bool) -> StatResult {
        url.withUnsafeFileSystemRepresentation { path -> StatResult in
            guard let path else { return .failed(errno: EINVAL) }
            var info = stat()
            let result = followLinks ? stat(path, &info) : lstat(path, &info)
            guard result == 0 else { return .failed(errno: errno) }
            return .found(mode: info.st_mode, size: Int64(info.st_size))
        }
    }

    nonisolated static func posixCode(_ errno: Int32) -> String { "NSPOSIXErrorDomain \(errno)" }

    /// After ENOENT for the store: `absent` if the nearest existing ancestor is a folder (or a link to one),
    /// `unreadable` for anything else, so a failing stat never reads as a first launch.
    nonisolated static func verdictForMissingStore(at url: URL) -> Verdict {
        var folder = url.deletingLastPathComponent()
        while true {
            switch statPath(folder, followLinks: false) {
            case .found(let mode, _):
                switch mode & S_IFMT {
                case S_IFDIR: return .absent
                case S_IFLNK:
                    switch statPath(folder, followLinks: true) {
                    case .found(let target, _):
                        return target & S_IFMT == S_IFDIR ? .absent : .unreadable(code: notAFile)
                    case .failed(let code): return .unreadable(code: code == ENOENT ? brokenLink : posixCode(code))
                    }
                default: return .unreadable(code: notAFile)
                }
            case .failed(let code) where code == ENOENT:
                let parent = folder.deletingLastPathComponent()
                // No ancestor is left: for an absolute path only when a missing name or a broken link is followed
                // by `..`. Fails closed.
                if parent.path == folder.path { return .unreadable(code: posixCode(code)) }
                folder = parent
            case .failed(let code):
                return .unreadable(code: posixCode(code))
            }
        }
    }

    /// The verdict for the store file at `url`.
    /// - Parameters:
    ///   - isRunningTests: whether this is a test run; then a live store path is refused first.
    ///   - versions: the model versions, oldest first; the last is the current one.
    ///   - readMetadata: reads the store file's metadata; tests pass a spy.
    /// - Throws: `ArchiveStore.LiveStorePathRefused`, before anything is read, in a test run at a live path.
    public nonisolated static func check(
        at url: URL,
        isRunningTests: Bool = TestEnvironment.isRunningTests,
        versions: [any VersionedSchema.Type] = DokumentumMigrationPlan.schemas,
        readMetadata: (URL) throws -> [String: Any] = { try readStoreMetadata(at: $0) }
    ) throws -> Verdict {
        try ArchiveStore.refuseLiveStorePath(url, isRunningTests: isRunningTests)
        // `lstat`, never `fileExists`: only ENOENT means "missing", and then only under a folder that exists. Every
        // other stat error (a folder that cannot be searched, a parent that is a file, a link loop, a name that is
        // too long) is `unreadable`. A link at the store path is never followed or opened. An existing store with
        // mode 000 answers 260 on the metadata read, like a missing file, so "absent" is never decided by that code.
        switch statPath(url, followLinks: false) {
        case .failed(let code):
            return code == ENOENT ? verdictForMissingStore(at: url) : .unreadable(code: posixCode(code))
        case .found(let mode, let size):
            guard mode & S_IFMT == S_IFREG else { return .unreadable(code: notAFile) }
            if size == 0 { return .absent }
        }

        let metadata: [String: Any]
        do {
            metadata = try readMetadata(url)
        } catch {
            return .unreadable(code: Log.code(of: error))
        }
        for (index, version) in versions.enumerated() {
            guard let model = NSManagedObjectModel.makeManagedObjectModel(for: version.models) else { continue }
            if model.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) {
                return .compatible(isCurrent: index == versions.count - 1)
            }
        }
        if let current = versions.last?.versionIdentifier,
            let newest = identifiers(in: metadata).compactMap(parse).max(by: { $0.lexicographicallyPrecedes($1) }),
            [current.major, current.minor, current.patch].lexicographicallyPrecedes(newest)
        {
            return .tooNew
        }
        return .incompatible
    }

    /// The metadata of the SQLite store at `url`, read without opening the store.
    public nonisolated static func readStoreMetadata(at url: URL) throws -> [String: Any] {
        try NSPersistentStoreCoordinator.metadataForPersistentStore(type: .sqlite, at: url)
    }

    /// `NSStoreModelVersionIdentifiers` of the metadata: an array, a set or a single string.
    public nonisolated static func identifiers(in metadata: [String: Any]) -> [String] {
        switch metadata[NSStoreModelVersionIdentifiersKey] {
        case let list as [String]: list
        case let set as Set<String>: Array(set)
        case let single as String: [single]
        default: []
        }
    }

    /// "4.0.0" as `[4, 0, 0]`; `nil` for anything that is not dotted numbers.
    nonisolated static func parse(_ identifier: String) -> [Int]? {
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(parts.count), !parts.contains(nil) else { return nil }
        var numbers = parts.compactMap { $0 }
        while numbers.count < 3 { numbers.append(0) }
        return numbers
    }
}
