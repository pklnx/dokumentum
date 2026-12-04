import DokumentumKit
import Foundation
import SwiftData
import Synchronization

public struct FallbackTakeoverReport: Sendable {
    public enum End: Sendable, Equatable {
        case finished, cancelled, blocked
        case failed(code: String)
        /// A group's save had no room on the device (#61): what was taken over stays, the rest stays in the separate
        /// archive, and taking over again continues.
        case noRoom
    }
    public var end: End = .finished
    /// Plain inserts, excluding forks.
    public var imported = 0
    public var inTrash = 0
    public var forked = 0
    public var notTakenOver = 0
    public var inspection: FallbackArchive.Inspection?

    public init() {}
}

extension FallbackArchive {
    public struct Hooks: Sendable {
        public var exporter = ArchiveExporter.Hooks()
        public var importer = ArchiveImporter.Hooks()
        var temporaryParent = FileManager.default.temporaryDirectory
        var temporaryCreated: (@Sendable (URL) throws -> Void)?
        /// A simulated process kill suppresses only the in-process follow-up inspection.
        var inspectAfterRun = true

        public init() {}
    }

    /// One run per fallback, serialized by the session's owner (the app model in part 2).
    /// A stopped run keeps its committed groups; repeating it continues by content and identity.
    @concurrent
    public static func takeOver(
        _ holding: Holding, into primary: ModelContainer, deviceID: String,
        gate: @escaping @Sendable () async -> ArchiveImportGate,
        progress: @escaping @Sendable (ArchiveImportProgress) -> Void = { _ in }, hooks: Hooks = Hooks()
    ) async -> FallbackTakeoverReport {
        var report = FallbackTakeoverReport()
        guard await gate() == .open else {
            report.end = .blocked
            return report
        }
        if case .unavailable(let code) = holding.recordStatus {
            report.end = .failed(code: code)
            return report
        }
        guard let stores = holding.stores else {
            report.end = .failed(code: "missingStoreIdentifier")
            return report
        }
        // The fallback file's UUID names its scratch folder across launches, so a killed run's folder
        // can be removed without sweeping another fallback's or another process's temporary files.
        let temporary = hooks.temporaryParent.appending(path: "DokumentumTakeover-\(stores.fallback)")
        do {
            report = try await transfer(
                holding, primary: primary, stores: stores, deviceID: deviceID, temporary: temporary,
                gate: gate, progress: progress, hooks: hooks)
        } catch is CancellationError {
            report.end = .cancelled
        } catch {
            report.end = .failed(code: Log.code(of: error))
            Log.archive.error("Fallback take-over failed: \(Log.code(of: error), privacy: .public)")
        }
        if hooks.inspectAfterRun {
            do {
                report.inspection = try await inspectOpened(
                    fallbackURL: holding.fallbackURL, container: holding.container, primary: primary,
                    record: holding.record)
            } catch {
                report.inspection = .unavailable(reason: Log.code(of: error))
            }
        }
        return report
    }

    private static func transfer(
        _ holding: Holding, primary: ModelContainer, stores: FallbackTakeoverRecordStore.Stores,
        deviceID: String, temporary: URL, gate: @Sendable () async -> ArchiveImportGate,
        progress: @escaping @Sendable (ArchiveImportProgress) -> Void, hooks: Hooks
    ) async throws -> FallbackTakeoverReport {
        try Task.checkCancellation()
        let snapshot = await holding.record.read(for: stores)
        if case .unavailable(let code) = snapshot.status { throw FallbackTakeoverRecordStore.Unavailable(code: code) }
        try ArchiveStore.refuseLiveStorePath(temporary, isRunningTests: TestEnvironment.isRunningTests)
        if FileManager.default.fileExists(atPath: temporary.path) { ArchiveExporter.remove(temporary) }
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { ArchiveExporter.remove(temporary) }
        try hooks.temporaryCreated?(temporary)
        let exported = Mutex<[UUID: FallbackTakeoverPlan.Pick]>([:])
        var exporterHooks = hooks.exporter
        exporterHooks.documentRead = { document, context in
            let pick = try pick(document, in: context)
            exported.withLock { $0[pick.instanceID] = pick }
        }
        let export = try await ArchiveExporter(appVersion: "takeover", appBuild: "1", hooks: exporterHooks)
            .export(from: holding.container, into: temporary)
        let picks = exported.withLock { Array($0.values) }
        let states = try classify(picks, primary: primary, record: snapshot.record)
        let folder = try ArchiveFolder.read(at: export.folder)
        var sources: [UUID: FallbackTakeoverPlan.Pick] = [:]
        var forks: Set<UUID> = []
        for document in folder.documents {
            guard let source = exported.withLock({ $0[document.record.instanceID] }) else { continue }
            let fork: Bool
            switch states[source.instanceID] {
            case .changed, .takenOver(_, .forked, _): fork = true
            default: fork = false
            }
            var record = document.record
            if fork {
                record = FallbackTakeoverPlan.forkIdentity(source).applying(to: record)
                forks.insert(record.instanceID)
                try ArchiveFormat.encoder().encode(record).write(
                    to: folder.url.appending(path: document.path).appending(path: ArchiveFormat.documentFile),
                    options: .atomic)
            }
            sources[record.instanceID] = source
        }
        let sourceByTarget = sources
        let forkTargets = forks
        // The progress counts the documents this run takes over (the offered ones: pending and changed), not every
        // document of the folder: the export holds every pick of the fallback, also those taken over before, which
        // the importer finds present and counts as done (review B1 of pklnx/dokumentum-legacy#433).
        let offered = Set(
            sources.filter { states[$0.value.instanceID]?.isOffered == true }.keys)
        let counter = OfferedProgress(total: offered.count)
        let saved = Mutex<Set<UUID>>([])
        var importerHooks = hooks.importer
        let beforeDocument = importerHooks.beforeDocument
        importerHooks.beforeDocument = { member in
            if offered.contains(member) { counter.started(member) }
            try beforeDocument?(member)
        }
        let afterSave = importerHooks.afterSave
        importerHooks.afterSave = { step, inserted in
            saved.withLock { $0.formUnion(inserted) }
            try await afterSave?(step, inserted)
            guard !inserted.isEmpty else { return }
            var entries: [String: FallbackTakeoverRecord.Entry] = [:]
            for target in inserted {
                guard let source = sourceByTarget[target],
                    let current = try readPick(source.instanceID, in: holding.container),
                    current.fingerprint == source.fingerprint
                else { continue }
                // Bound to the rows this save inserted (B1 of the second review of pklnx/dokumentum-legacy#438).
                entries[source.instanceID.uuidString] = .init(
                    fingerprint: source.fingerprint, kind: forkTargets.contains(target) ? .forked : .inserted,
                    target: target, targetRows: try rowIdentities(of: target, in: primary))
            }
            // A write failure ends ArchiveImporter.run before the next group, with this save still counted.
            // New evidence for rows this save inserted: replaces an equal stored entry and its export mark (B1, pklnx/dokumentum-legacy#438).
            try await holding.record.addEntries(entries, for: stores, inserted: true)
        }
        let importer = ArchiveImporter(container: primary, deviceID: deviceID, hooks: importerHooks)
        let check = try await importer.check(export.folder)
        guard await gate() == .open else {
            var report = FallbackTakeoverReport()
            report.end = .blocked
            return report
        }
        let imported = await importer.run(check) { folderProgress in
            progress(counter.progress(afterFolderDone: folderProgress.done))
        }
        var report = FallbackTakeoverReport()
        switch imported.end {
        case .finished: report.end = .finished
        case .cancelled: report.end = .cancelled
        case .failed(let code): report.end = .failed(code: code)
        case .noRoom: report.end = .noRoom
        }
        let inserted = saved.withLock { $0 }
        report.forked = inserted.intersection(forkTargets).count
        report.imported = imported.imported - report.forked
        report.inTrash = inserted.filter { sourceByTarget[$0]?.isInTrash == true }.count
        report.notTakenOver = imported.damaged.count + imported.conflicts.count + imported.duplicates.count
        return report
    }
}

/// The take-over's progress over the offered documents only (review B1 of pklnx/dokumentum-legacy#433). The importer calls its member hook
/// for each document of a group before the group's turn and reports its progress after the group, so the offered
/// members started since the last report are the ones that report finished.
final class OfferedProgress: Sendable {
    private struct State {
        var started: [UUID] = []
        var done = 0
    }

    let total: Int
    private let state = Mutex(State())

    init(total: Int) {
        self.total = total
    }

    func started(_ member: UUID) {
        state.withLock { $0.started.append(member) }
    }

    /// The progress to show for the importer's report that `folderDone` documents of the folder are done.
    func progress(afterFolderDone folderDone: Int) -> ArchiveImportProgress {
        state.withLock { state in
            if folderDone > 0 {
                state.done = min(total, state.done + state.started.count)
                state.started = []
            }
            return ArchiveImportProgress(done: state.done, total: total)
        }
    }
}
