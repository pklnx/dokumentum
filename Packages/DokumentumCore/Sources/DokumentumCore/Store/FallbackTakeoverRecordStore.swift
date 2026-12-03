import DokumentumKit
import Foundation

/// One owner per fallback file, shared by inspection, take-over, the export observations and the release.
/// Every actor-isolated method is synchronous: NEVER await between reading, changing and atomically
/// writing the record. Actor reentrancy in that interval would overwrite another call's changes. The release's step
/// (`release(_:for:step:)`) runs inside such a method too, so nothing changes the record between the step's read and
/// the removal of its entry.
///
/// Only a take-over run or an inspection creates or replaces the record (`addEntries`, `replaceInvalid`). The export
/// mark and the release change a **valid** record only: on a missing, damaged, foreign or unavailable one they refuse
/// with `NotValid` and write nothing (N6 of the review of pklnx/dokumentum-legacy#430).
public actor FallbackTakeoverRecordStore {
    public struct Stores: Sendable, Equatable {
        public let fallback: String
        public let archive: String

        public init(fallback: String, archive: String) {
            self.fallback = fallback
            self.archive = archive
        }
    }

    public struct Snapshot: Sendable {
        public let status: FallbackTakeoverRecord.Status
        public let record: FallbackTakeoverRecord?
    }

    struct Hooks: Sendable {
        var read: (@Sendable (URL) throws -> Data)?
        var write: (@Sendable (Data, URL, Data.WritingOptions) throws -> Void)?
        var afterRead: (@Sendable () -> Void)?
        var markEntered: (@Sendable () -> Void)?
        var liveFolder: URL?
    }

    public nonisolated let url: URL
    /// What this session observed for the release gate: this owner's entry writes and the export events the app feeds
    /// in (part 3). One per owner, so one per fallback file and session; its `launch` names this session.
    public nonisolated let exports: FallbackExportObservations
    private let hooks: Hooks
    private var unavailable: String?

    /// Internal so the app has one construction site: `FallbackArchive.makeRecordStore`.
    init(fallbackURL: URL, hooks: Hooks = Hooks(), exports: FallbackExportObservations = FallbackExportObservations()) {
        url = Self.recordURL(for: fallbackURL)
        self.hooks = hooks
        self.exports = exports
    }

    /// `Dokumentum-local.takeover.json` beside the fallback file.
    nonisolated static func recordURL(for fallbackURL: URL) -> URL {
        fallbackURL.deletingPathExtension().appendingPathExtension("takeover.json")
    }

    public func read(for stores: Stores) -> Snapshot {
        if let unavailable { return Snapshot(status: .unavailable(code: unavailable), record: nil) }
        do {
            try refuseLivePath()
            let data = try (hooks.read ?? { try Data(contentsOf: $0) })(url)
            let result = FallbackTakeoverRecord.read(
                data, fallbackStore: stores.fallback, archiveStore: stores.archive)
            return Snapshot(status: result.status, record: result.record)
        } catch {
            let nsError = error as NSError
            // Foundation can report "no such file" for an existing protected file. Confirm absence by lstat.
            if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError)
                || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT))
            {
                if case .failed(let code) = StoreCompatibility.statPath(url, followLinks: false), code == ENOENT {
                    return Snapshot(status: .missing, record: nil)
                }
            }
            let code = Log.code(of: error)
            unavailable = code
            return Snapshot(status: .unavailable(code: code), record: nil)
        }
    }

    /// Adds or replaces entries; creates the record when it is missing.
    ///
    /// - The inspection's re-observation (`inserted == false`): an entry whose fingerprint, kind and target equal the
    ///   stored one is left as it is, with its first-export mark, and is not logged.
    /// - The take-over's `afterSave` (`inserted == true`): the archive's row was really inserted by that save, so every
    ///   entry is new evidence. It replaces the stored one with its export mark cleared and is logged as written, also
    ///   when it equals the stored one: a row inserted again after the earlier one left the archive (the Trash emptied,
    ///   the purge, a dedupe loser, an account change) waits for new exports (B1 of the review of pklnx/dokumentum-legacy#438).
    public func addEntries(
        _ entries: [String: FallbackTakeoverRecord.Entry], for stores: Stores, inserted: Bool = false
    ) throws {
        try refuseLivePath()
        var record = try writable(for: stores)
        hooks.afterRead?()
        var written: [String] = []
        for (id, entry) in entries {
            var entry = entry
            if inserted {
                entry.firstExportLaunch = nil
            } else if let old = record.entries[id], old.fingerprint == entry.fingerprint, old.kind == entry.kind,
                old.target == entry.target, old.targetRows == entry.targetRows
            {
                // Re-observation of the same evidence must not clear its first-export mark. The rows are part of
                // "the same": an entry for other rows is new evidence and replaces the old one, marks cleared. No app
                // path reaches that today, since while an entry's target is present the classifier's first row holds
                // and the inspection writes no entry for it; the comparison keeps the owner's rule exact for any
                // caller (pinned by `FallbackTakeoverRecordStoreTests.aReObservationForOtherRowsIsNewEvidence`).
                continue
            }
            record.entries[id] = entry
            written.append(id)
        }
        try write(record, written: written)
    }

    /// Marks the entries of `instances` whose mark is still empty with `launch`, the release gate's first export
    /// (part 3), and with `account`, the iCloud account it was observed under (the amendment for N2 of the review of
    /// pklnx/dokumentum-legacy#438). With `condition`, only the entries it accepts as they are read here. A record that is not valid is refused
    /// (`NotValid`) and nothing is written (N6).
    public func markFirstExport(
        _ instances: [UUID], launch: UUID, account: String? = nil, for stores: Stores,
        if condition: (@Sendable (UUID, FallbackTakeoverRecord.Entry) -> Bool)? = nil
    ) throws {
        hooks.markEntered?()
        var record = try valid(for: stores)
        var changed = false
        for instance in instances {
            guard let entry = record.entries[instance.uuidString], entry.firstExportLaunch == nil,
                condition?(instance, entry) ?? true
            else { continue }
            record.entries[instance.uuidString]?.firstExportLaunch = launch
            record.entries[instance.uuidString]?.firstExportAccount = account
            changed = true
        }
        if changed { try write(record) }
    }

    /// Binds entries to the archive's rows of their targets as read now (`rows`, by fallback `instanceID`), where they
    /// differ from the rows an entry is bound to, or the entry has none (written before the binding): the export marks
    /// are cleared, the rows set, and the entries logged as written now, so only exports observed after this count (B1
    /// of the second review of pklnx/dokumentum-legacy#438). Each entry is compared again as read here. A record that is not valid is refused
    /// (`NotValid`) and nothing is written. Returns how many were rebound.
    @discardableResult
    public func rebind(_ rows: [UUID: [String]], for stores: Stores) throws -> Int {
        var record = try valid(for: stores)
        var rebound: [String] = []
        for (instance, identities) in rows {
            let key = instance.uuidString
            guard let entry = record.entries[key], !FallbackArchive.boundTo(entry, identities) else { continue }
            record.entries[key]?.targetRows = identities
            record.entries[key]?.firstExportLaunch = nil
            record.entries[key]?.firstExportAccount = nil
            rebound.append(key)
        }
        guard !rebound.isEmpty else { return 0 }
        try write(record, written: rebound)
        return rebound.count
    }

    /// Starts the gate over for the entries of `instances` that `condition` accepts as read here: their export marks
    /// are cleared, and they are logged as written now, so only exports observed after this count (a mark of another
    /// iCloud account, or one without an account; the amendment for N2 of the review of pklnx/dokumentum-legacy#438). A record that is not
    /// valid is refused (`NotValid`) and nothing is written. Returns how many started over.
    @discardableResult
    public func restartGate(
        _ instances: [UUID], for stores: Stores,
        if condition: @Sendable (UUID, FallbackTakeoverRecord.Entry) -> Bool
    ) throws -> Int {
        var record = try valid(for: stores)
        var restarted: [String] = []
        for instance in instances {
            let key = instance.uuidString
            guard let entry = record.entries[key], entry.firstExportLaunch != nil || entry.firstExportAccount != nil,
                condition(instance, entry)
            else { continue }
            record.entries[key]?.firstExportLaunch = nil
            record.entries[key]?.firstExportAccount = nil
            restarted.append(key)
        }
        guard !restarted.isEmpty else { return 0 }
        try write(record, written: restarted)
        return restarted.count
    }

    /// Removes the entry of `instance`. A record that is not valid is refused (`NotValid`) and nothing is written (N6).
    public func removeEntry(_ instance: UUID, for stores: Stores) throws {
        var record = try valid(for: stores)
        guard record.entries.removeValue(forKey: instance.uuidString) != nil else { return }
        try write(record)
    }

    /// The release's one step for `instance` (part 3; plan §2, "When"): reads the record, hands its entry to `step`,
    /// which decides and deletes in the fallback file in one synchronous call, and removes the entry once `step` says
    /// the delete is saved. Nothing is awaited between this read and that write, so no other change of the record
    /// interleaves. No step runs without a valid record holding an entry for `instance`; `false` then.
    func release(
        _ instance: UUID, for stores: Stores, step: @Sendable (FallbackTakeoverRecord.Entry) throws -> Bool
    ) throws -> Bool {
        try refuseLivePath()
        let snapshot = read(for: stores)
        guard snapshot.status == .valid, var record = snapshot.record, let entry = record.entries[instance.uuidString]
        else { return false }
        guard try step(entry) else { return false }
        record.entries.removeValue(forKey: instance.uuidString)
        try write(record)
        return true
    }

    /// Replaces missing, damaged or foreign evidence only; never overwrites a valid or unavailable record.
    public func replaceInvalid(with entries: [String: FallbackTakeoverRecord.Entry], for stores: Stores) throws {
        let snapshot = read(for: stores)
        if snapshot.status == .valid { return }
        if case .unavailable(let code) = snapshot.status { throw Unavailable(code: code) }
        try write(
            FallbackTakeoverRecord(fallbackStore: stores.fallback, archiveStore: stores.archive, entries: entries),
            written: Array(entries.keys))
    }

    struct Unavailable: Error { let code: String }

    /// A change that needs a valid record met another one (N6): nothing was written.
    public struct NotValid: Error, Equatable {
        public let status: FallbackTakeoverRecord.Status
    }

    private func valid(for stores: Stores) throws -> FallbackTakeoverRecord {
        let snapshot = read(for: stores)
        if case .unavailable(let code) = snapshot.status { throw Unavailable(code: code) }
        guard snapshot.status == .valid, let record = snapshot.record else { throw NotValid(status: snapshot.status) }
        return record
    }

    private func writable(for stores: Stores) throws -> FallbackTakeoverRecord {
        let snapshot = read(for: stores)
        if let record = snapshot.record { return record }
        if case .unavailable(let code) = snapshot.status { throw Unavailable(code: code) }
        return FallbackTakeoverRecord(fallbackStore: stores.fallback, archiveStore: stores.archive)
    }

    private func refuseLivePath() throws {
        if let liveFolder = hooks.liveFolder {
            try ArchiveStore.refuseLiveStorePath(
                url, isRunningTests: TestEnvironment.isRunningTests, liveFolder: liveFolder)
        } else {
            try ArchiveStore.refuseLiveStorePath(url, isRunningTests: TestEnvironment.isRunningTests)
        }
    }

    /// Writes `record` atomically; `written` names the entries this write set, which the release gate then counts as
    /// written now (`FallbackExportObservations.entriesWritten`, after the write: an export observed to start before
    /// that point does not count for them).
    private func write(_ record: FallbackTakeoverRecord, written: [String] = []) throws {
        // Refuse before encoding or calling even an injected writer.
        try refuseLivePath()
        do {
            let data = try ArchiveFormat.encoder().encode(record)
            try (hooks.write ?? { try $0.write(to: $1, options: $2) })(data, url, .atomic)
        } catch {
            unavailable = Log.code(of: error)
            throw error
        }
        exports.entriesWritten(written.compactMap(UUID.init(uuidString:)))
    }
}
