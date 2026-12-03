import DokumentumKit
import Foundation
import SwiftData
import Synchronization

/// What one session observed for the release gate (pklnx/dokumentum-legacy#54 item 11, part 3; plan §2, B4): the record owner's entry writes
/// and the export events of the CloudKit mirroring, in the order this process observed them. One per record owner, so
/// one per fallback file and session; `launch` names this session (the launch UUID of `firstExportLaunch`).
///
/// The app feeds every event in on the notification's posting thread (`CloudSyncEvents.observe`), before anything else
/// of the process acts on it, so an export's start lands in the log before any record write that follows it. The
/// record owner adds its entry writes after each successful atomic write. The log keeps every entry write; of the
/// export events it keeps the newest `exportLimit`: a dropped start only makes its end count for nothing.
public final class FallbackExportObservations: Sendable {
    /// This process's launch: the app's record owner uses it (`FallbackArchive.makeRecordStore`).
    public static let processLaunch = UUID()
    public let launch: UUID
    static let exportLimit = 2_000

    private struct State {
        var log: [FallbackReleaseGate.Observation] = []
        var exports = 0
        var succeeded: [String: Int] = [:]
        var account: String?
    }

    private let state = Mutex(State())

    public init(launch: UUID = UUID()) {
        self.launch = launch
    }

    /// One mapped event; only exports are kept.
    public func observe(_ event: CloudSyncEvent) {
        guard event.kind == .exporting else { return }
        state.withLock { state in
            state.log.append(
                .export(
                    identifier: event.identifier, storeIdentifier: event.storeIdentifier, started: event.started,
                    ended: event.ended, succeeded: event.succeeded))
            state.exports += 1
            if event.ended != nil, event.succeeded { state.succeeded[event.storeIdentifier, default: 0] += 1 }
            if state.exports > Self.exportLimit,
                let oldest = state.log.firstIndex(where: { if case .export = $0 { true } else { false } })
            {
                state.log.remove(at: oldest)
                state.exports -= 1
            }
        }
    }

    /// The record owner wrote these entries (after the write).
    func entriesWritten(_ instances: [UUID], at date: Date = .now) {
        guard !instances.isEmpty else { return }
        state.withLock { state in
            for instance in instances { state.log.append(.entryWritten(instance: instance, at: date)) }
        }
    }

    /// The current iCloud account as a release pass reads it. When it is another than the one seen before, the log gets
    /// `accountChanged`: no export observed until now counts any more (the amendment for N2 of the review of pklnx/dokumentum-legacy#438).
    func accountSeen(_ account: String?) {
        guard let account, !account.isEmpty else { return }
        state.withLock { state in
            if let seen = state.account, seen != account { state.log.append(.accountChanged) }
            state.account = account
        }
    }

    /// The log, oldest first.
    public var observations: [FallbackReleaseGate.Observation] {
        state.withLock { $0.log }
    }

    /// The successful export events of `store` observed since this session started (the Sync lab's
    /// `exports this launch`): information only, no decision reads it.
    public func succeededExports(of store: String) -> Int {
        state.withLock { $0.succeeded[store] ?? 0 }
    }
}

extension FallbackArchive {
    /// What one release pass did and found (part 3), for the Sync lab's fallback line and the log.
    public struct ReleaseReport: Sendable, Equatable {
        /// Documents whose rows this pass deleted from the fallback file.
        public var released = 0
        /// Taken-over documents (recorded, per the inspection) whose gate waits for an export in this launch.
        public var waitingForExport = 0
        /// Taken-over documents whose first export was observed in this launch: they wait for a later launch.
        public var waitingForLaterLaunch = 0
        /// Releasable by the gate, but the step found something unequal or missing and kept them.
        public var kept = 0
        /// Entries whose gate started over: marked under another iCloud account, or under none.
        public var restarted = 0
        /// The record as the pass read it; nothing is released unless it is valid.
        public var recordStatus: FallbackTakeoverRecord.Status = .missing
        /// A write or read that failed and ended the pass.
        public var failure: String?

        public init() {}
    }

    public struct ReleaseHooks: Sendable {
        /// Inside the step, after the record's entry was read and before the gate is asked again and the fallback pick
        /// and the archive's row are read (R5, R6, N1 of the review of pklnx/dokumentum-legacy#438): a test changes them here.
        var beforeDecision: (@Sendable (UUID) throws -> Void)?

        public init() {}
    }

    /// The release (part 3; plan §2): deletes the rows of taken-over documents from **the fallback file only**, one
    /// document at a time, when every condition holds, and changes nothing otherwise. Never the archive's rows, never the
    /// fallback file itself (Q2), never on a launch that may not release (`allowsRelease`, the UI-test fixture's).
    ///
    /// 1. The record must be valid for both files (missing, damaged, foreign or unavailable: nothing).
    /// 2. The gate's first exports are marked through the owner (`markFirstExport`), with `account`, each entry
    ///    checked again inside the owner as it is read there. Before that, on a syncing archive, an entry whose mark
    ///    belongs to another iCloud account than `account`, or to none, starts its gate over (`restartGate`), and with
    ///    `account` unknown (`nil`: none yet, or not available) nothing is marked or released (the amendment for N2 of
    ///    the review of pklnx/dokumentum-legacy#438).
    /// 3. For each entry whose gate says `release`: **one synchronous step** inside the owner
    ///    (`FallbackTakeoverRecordStore.release`): the record and its entry read again, the gate asked again, the two
    ///    files' identities checked, the fallback pick read in a fresh context and its fingerprint computed, the
    ///    archive's rows of the entry's target read in another fresh context and compared with the rows the entry is
    ///    bound to, and only on `FallbackTakeoverPlan`'s first row (unchanged recorded content, its target present)
    ///    with those very rows are all fallback rows of the pick's `instanceID` deleted and the fallback context saved;
    ///    then the entry is removed. Nothing is awaited inside the step.
    ///
    /// Before 2, entries are removed whose `instanceID` has no row in the fallback any more (a kill between a step's
    /// save and its entry's removal leaves one), or whose target has no row in the archive (it was deleted there: the
    /// Trash, the purge, the dedupe, an account change); such a document reads as pending again. Every other entry is
    /// bound to its target's rows as they are now (`rebind`): an entry whose rows differ (a target deleted and inserted
    /// again by any path, with no pass in between or inside a running export), or which has none (written before the
    /// binding), has its marks cleared and counts as written now, so only exports observed after that count (B1 of the
    /// second review of pklnx/dokumentum-legacy#438).
    ///
    /// The waiting counts are for the Sync lab only: they count the entries the inspection found taken over and
    /// recorded.
    @concurrent
    public static func release(
        _ holding: Holding, from primary: ModelContainer, archive: FallbackReleaseGate.Archive, allowsRelease: Bool,
        account: String? = nil, hooks: ReleaseHooks = ReleaseHooks()
    ) async -> ReleaseReport {
        var report = ReleaseReport()
        guard allowsRelease, let stores = holding.stores else { return report }
        do {
            // A test run never deletes outside a temporary folder, and the fallback is never the archive's own file.
            try ArchiveStore.refuseLiveStorePath(holding.fallbackURL, isRunningTests: TestEnvironment.isRunningTests)
            // The record owner is this fallback's (N5 of the review of pklnx/dokumentum-legacy#430), and the container is its file.
            guard sameFile(holding.record.url, FallbackTakeoverRecordStore.recordURL(for: holding.fallbackURL)),
                let fallbackFile = holding.container.configurations.first?.url,
                sameFile(fallbackFile, holding.fallbackURL),
                let archiveFile = primary.configurations.first?.url,
                !sameFile(archiveFile, holding.fallbackURL)
            else { return report }
            let snapshot = await holding.record.read(for: stores)
            report.recordStatus = snapshot.status
            guard snapshot.status == .valid, var record = snapshot.record else { return report }
            // Evidence whose document left the fallback, or whose target left the archive, goes first. Then every entry
            // is bound to the archive's rows of its target as they are now: rows that differ from the ones the entry
            // was written or last bound for (a row deleted and inserted again by any path: a backup import, a
            // take-over that died before its entry, sync), or an entry without rows (written before the binding),
            // clear the export marks and count as written now. A mark therefore only ever covers rows that existed
            // when its export was observed (B1 of the second review of pklnx/dokumentum-legacy#438); the step checks the rows again.
            let present = try instanceIDs(in: holding.container)
            let archived = try targetRows(Set(record.entries.values.map(\.target)), in: primary)
            var bindings: [UUID: [String]] = [:]
            for (key, entry) in record.entries.sorted(by: { $0.key < $1.key }) {
                guard let instance = UUID(uuidString: key) else { continue }
                guard present.contains(instance), let rows = archived[entry.target] else {
                    try await holding.record.removeEntry(instance, for: stores)
                    continue
                }
                if !boundTo(entry, rows) { bindings[instance] = rows }
            }
            if !bindings.isEmpty {
                let rebound = try await holding.record.rebind(bindings, for: stores)
                report.restarted += rebound
                Log.store.notice(
                    "Fallback release: \(rebound, privacy: .public) entries start over (other archive rows)")
            }
            let pruned = await holding.record.read(for: stores)
            report.recordStatus = pruned.status
            guard pruned.status == .valid, let read = pruned.record else { return report }
            record = read
            let exports = holding.record.exports
            let launch = exports.launch
            exports.accountSeen(account)
            let verdict: @Sendable (UUID, FallbackTakeoverRecord.Entry) -> FallbackReleaseGate.Verdict = {
                FallbackReleaseGate.decide(
                    $0, entry: $1, archive: archive, launch: launch, allowsRelease: allowsRelease, account: account,
                    observations: exports.observations)
            }
            // A mark of another iCloud account, or one without an account, does not count: the gate starts over.
            let restarts = record.entries.compactMap { key, entry -> UUID? in
                guard let instance = UUID(uuidString: key), verdict(instance, entry) == .restart else { return nil }
                return instance
            }
            if !restarts.isEmpty {
                report.restarted += try await holding.record.restartGate(restarts, for: stores) {
                    verdict($0, $1) == .restart
                }
                Log.store.notice(
                    "Fallback release: \(report.restarted, privacy: .public) entries start over (another account)")
                let restarted = await holding.record.read(for: stores)
                report.recordStatus = restarted.status
                guard restarted.status == .valid, let read = restarted.record else { return report }
                record = read
            }
            let marks = record.entries.compactMap { key, entry -> UUID? in
                guard let instance = UUID(uuidString: key), verdict(instance, entry) == .markFirstExport else {
                    return nil
                }
                return instance
            }
            if !marks.isEmpty {
                try await holding.record.markFirstExport(marks, launch: launch, account: account, for: stores) {
                    verdict($0, $1) == .markFirstExport
                }
            }
            let current = await holding.record.read(for: stores)
            report.recordStatus = current.status
            guard current.status == .valid, let entries = current.record?.entries else { return report }
            for key in entries.keys.sorted() {
                guard let instance = UUID(uuidString: key), let entry = entries[key] else { continue }
                switch verdict(instance, entry) {
                case .release:
                    let released = try await holding.record.release(instance, for: stores) { entry in
                        try step(
                            instance, entry: entry, holding: holding, primary: primary, stores: stores,
                            verdict: verdict, hooks: hooks)
                    }
                    if released { report.released += 1 } else { report.kept += 1 }
                case .waitForExport, .waitForAccount, .restart:
                    if isRecorded(instance, in: holding) { report.waitingForExport += 1 }
                case .markFirstExport, .waitForLaterLaunch:
                    if isRecorded(instance, in: holding) { report.waitingForLaterLaunch += 1 }
                case .never:
                    break
                }
            }
        } catch {
            report.failure = Log.code(of: error)
            Log.store.error("Fallback release stopped: \(Log.code(of: error), privacy: .public)")
        }
        Log.store.notice(
            """
            Fallback release: released \(report.released, privacy: .public), kept \(report.kept, privacy: .public), \
            waiting for export \(report.waitingForExport, privacy: .public), waiting for a later launch \
            \(report.waitingForLaterLaunch, privacy: .public), record \(report.recordStatus.logText, privacy: .public)
            """)
        return report
    }

    static func isRecorded(_ instance: UUID, in holding: Holding) -> Bool {
        if case .takenOver(recorded: true, _, _) = holding.states[instance] { true } else { false }
    }

    /// The archive's rows of each of `instanceIDs` that has any, as `rowIdentities` gives them (a fresh context, only
    /// read).
    static func targetRows(_ instanceIDs: Set<UUID>, in container: ModelContainer) throws -> [UUID: [String]] {
        guard !instanceIDs.isEmpty else { return [:] }
        let wanted = Array(instanceIDs)
        return try autoreleasepool {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let rows = try context.fetch(
                FetchDescriptor<Document>(predicate: #Predicate { wanted.contains($0.instanceID) }))
            return try Dictionary(grouping: rows, by: \.instanceID).mapValues(rowIdentities)
        }
    }

    /// The archive's rows of `target` in `container`, as `rowIdentities` gives them (a fresh context, only read).
    static func rowIdentities(of target: UUID, in container: ModelContainer) throws -> [String] {
        try autoreleasepool {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            return try rowIdentities(
                context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == target })))
        }
    }

    /// Each row's `persistentModelID` in its encoded form (sorted keys), sorted: the same string for the same row in
    /// every container and process on that store file; a row deleted and inserted again has another one, since the
    /// store never gives an identifier twice. A change of the encoding by the system can only make rows differ, which
    /// starts the gate over and never releases.
    static func rowIdentities(_ rows: [Document]) throws -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try rows.map { String(decoding: try encoder.encode($0.persistentModelID), as: UTF8.self) }.sorted()
    }

    /// Whether `entry` is bound to exactly `rows` (an entry without rows never is).
    static func boundTo(_ entry: FallbackTakeoverRecord.Entry, _ rows: [String]) -> Bool {
        entry.targetRows == rows
    }

    /// The `instanceID`s that have at least one row in `container`.
    static func instanceIDs(in container: ModelContainer) throws -> Set<UUID> {
        try autoreleasepool {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            return Set(try context.fetch(FetchDescriptor<Document>()).map(\.instanceID))
        }
    }

    /// One release step, run synchronously inside the record owner (`FallbackTakeoverRecordStore.release`): `true` once
    /// the fallback's rows of `instance` are deleted and saved, `false` when anything is unequal, missing or unknown.
    /// Reads both files in fresh contexts; the archive's context only reads and is never saved.
    static func step(
        _ instance: UUID, entry: FallbackTakeoverRecord.Entry, holding: Holding, primary: ModelContainer,
        stores: FallbackTakeoverRecordStore.Stores,
        verdict: (UUID, FallbackTakeoverRecord.Entry) -> FallbackReleaseGate.Verdict, hooks: ReleaseHooks
    ) throws -> Bool {
        try hooks.beforeDecision?(instance)
        // The gate again, as the step reads it: an entry written since the pass asked waits (N1 of the review of pklnx/dokumentum-legacy#438).
        guard verdict(instance, entry) == .release else { return false }
        // Still the two files the record names.
        guard ArchiveStore.storeIdentifier(of: holding.container) == stores.fallback,
            ArchiveStore.storeIdentifier(of: primary) == stores.archive
        else { return false }
        return try autoreleasepool {
            let context = ModelContext(holding.container)
            context.autosaveEnabled = false
            var descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instance })
            // The cascaded rows loaded, as the trash purge does (TrashPurger.purge).
            descriptor.relationshipKeyPathsForPrefetching = [\.file, \.thumbnail, \.text]
            let rows = try context.fetch(descriptor)
            guard let document = DocumentCopies.pick(rows) else { return false }
            let current = try pick(document, in: context)
            let target = entry.target
            let archive = ModelContext(primary)
            archive.autosaveEnabled = false
            let targetRows = try archive.fetch(
                FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == target }))
            let targets = targetRows.map {
                FallbackTakeoverPlan.Pick(
                    id: $0.id, instanceID: $0.instanceID, fingerprint: "", isInTrash: $0.deletedAt != nil)
            }
            // The rows the entry is bound to, and no other: a row inserted after the entry's exports were observed
            // has another identifier, and its document stays (B1 of the second review of pklnx/dokumentum-legacy#438).
            guard boundTo(entry, try rowIdentities(targetRows)) else { return false }
            // Only the table's first row: unchanged recorded content, and the archive holds the entry's target.
            let state = FallbackTakeoverPlan.classify(current, entry: entry, primary: targets)
            guard state == .takenOver(recorded: true, kind: entry.kind, target: target) else { return false }
            for row in rows { context.delete(row) }
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
            return true
        }
    }
}
