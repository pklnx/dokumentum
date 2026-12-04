import DokumentumCore
import DokumentumKit
import Foundation
import Observation
import SwiftData

/// The backup import in the app (pklnx/dokumentum-legacy#268, part 2): File › Import Archive… on the Mac, Settings › Import Archive on the
/// iPhone. The user picks an archive folder; the import (`ArchiveImporter`, part 1) checks it, the user confirms the
/// summary, and the import inserts what the archive holds and the store does not, with its progress and Cancel, and
/// ends with its result. The app holds one, so one import runs at a time and every window shows the same one.
///
/// - **Two steps.** `start(from:)` checks the folder (reads only) and ends in `ready` with the summary, in `refused`
///   for a folder that is not imported at all, or in `failed`. `confirm()` imports the checked folder.
/// - **The gate (P8).** On a CloudKit store the import is blocked until a CloudKit import of this store succeeded in
///   this session (`ArchiveImportGate.decide`). `gate` is what the summary shows; `confirm()` reads it again, so no
///   import starts on a gate that is blocked at that moment, whatever the sheet showed when it opened. The app
///   refreshes it at each CloudKit import event, so "Import" enables itself.
/// - **Export and import exclude each other** (`isExcluded`): nothing starts while the export runs, and the export
///   starts nothing while this model is busy (from the check to the end of the import, the summary included).
/// - **The folder's security scope** is held from the start of the check to the end of the import, the summary
///   included (the import reads each PDF from the folder), and given back exactly once on every path: a refusal, a
///   failure, a cancellation, the summary dismissed, the import's end.
/// - **Reads are coordinated** inside that scope (`ArchiveImporter.coordinatedRead`, part 1): the folder's records in
///   one read, each PDF and text in its own, so iCloud Drive downloads a file that is not local yet.
///
/// The check and the import run off the main actor; their progress arrives through a stream and is shown in order.
/// Cancel cancels the task: the importer stops between two groups of documents (one document each, unless the archive
/// holds copies of one `id`, pklnx/dokumentum-legacy#381), and what it saved stays (there is no rollback; importing the folder again
/// continues). On the iPhone the import asks for its own continued processing (`ArchiveImportBackground`), whose expiry
/// cancels it the same way.
@MainActor @Observable
final class ArchiveImportModel {
    typealias Progress = @Sendable (ArchiveImportProgress) -> Void

    /// A checked folder: what an import would do, and the import of exactly that folder.
    struct Checked: Sendable {
        var summary: ArchiveImportSummary
        /// Imports the checked folder; it does not throw, the report's `end` says how it ended.
        var run: @Sendable (_ progress: @escaping Progress) async -> ArchiveImportReport
    }

    /// Checks `folder`: reports progress to its argument and returns the checked folder, or throws
    /// (`ArchiveIntegrity.Refusal`, `CancellationError`, or the error of a read).
    typealias Check = @Sendable (_ folder: URL, _ progress: @escaping Progress) async throws -> Checked

    /// The folder's security-scoped access: `begin` starts it and returns what ends it.
    @MainActor
    struct Access {
        var begin: @MainActor (URL) -> (@MainActor () -> Void)

        /// The picked folder's own scope (the folder picker's URL; the Mac's `user-selected.read-write`).
        static let securityScope = Access { folder in
            let accessing = folder.startAccessingSecurityScopedResource()
            return { if accessing { folder.stopAccessingSecurityScopedResource() } }
        }
    }

    enum Phase: Equatable {
        /// Nothing to show: no import since the app started, or its end was dismissed.
        case idle
        /// The folder is being checked; the newest progress, `nil` before the first.
        case checking(ArchiveImportProgress?)
        /// Checked: the summary the user confirms or cancels.
        case ready(ArchiveImportSummary)
        /// The import runs; the newest progress, `nil` before the first document.
        case importing(ArchiveImportProgress?)
        case finished(ArchiveImportReport)
        /// Cancelled by the user: during the check (`nil`), or during the import, with what was imported until then.
        case cancelled(ArchiveImportReport?)
        /// Cancelled because the system ended the iPhone's continued processing.
        case stoppedInBackground(ArchiveImportReport)
        /// The folder is not imported at all.
        case refused(ArchiveIntegrity.Refusal)
        /// The check or the import failed: the system's description or the error's code, and what an import saved
        /// before it failed.
        case failed(String, ArchiveImportReport?)
        /// A group's save had no room on the device (#61): the import stopped; earlier documents stay.
        case noRoom(ArchiveImportReport)

        /// What the import did, for the lists under its end: the report of a finished, failed, cancelled or stopped
        /// import (a failed or cancelled one has none when it ended before the import began); `nil` for every
        /// phase that has no end.
        var resultReport: ArchiveImportReport? {
            switch self {
            case .finished(let report), .stoppedInBackground(let report), .noRoom(let report): report
            case .failed(_, let report), .cancelled(let report): report
            case .idle, .checking, .ready, .importing, .refused: nil
            }
        }
    }

    private(set) var phase = Phase.idle
    /// Whether an import may run now, as the summary shows it (`refreshGate`).
    private(set) var gate: ArchiveImportGate
    /// The running check's or import's task, for tests: they await its `value`.
    private(set) var task: Task<Void, Never>?
    /// Whether the store syncs with iCloud: the summary then says what an import means there.
    let syncs: Bool
    /// The folder a Debug UI test launch imports without a folder picker (`UITestArchiveImport`); `nil` in the app.
    var folderWithoutPicker: URL?
    /// Whether the backup export runs: nothing starts then. The app sets it.
    var isExcluded: @MainActor () -> Bool = { false }

    private let check: Check
    private let readGate: @MainActor () -> ArchiveImportGate
    private let access: Access
    private let background: ArchiveImportBackground?
    /// The checked folder, from the summary to the import's start.
    private var checked: Checked?
    /// Ends the folder's security-scoped access; set while it is held.
    private var endAccess: (@MainActor () -> Void)?
    /// Whether the running import was cancelled by the system's expiry, not by the user.
    private var isExpired = false

    init(
        check: @escaping Check, gate: @escaping @MainActor () -> ArchiveImportGate = { .open }, syncs: Bool = false,
        access: Access = .securityScope, background: ArchiveImportBackground? = nil
    ) {
        self.check = check
        readGate = gate
        self.gate = gate()
        self.syncs = syncs
        self.access = access
        self.background = background
    }

    /// The app's model: `ArchiveImporter` on the app's container.
    convenience init(
        container: ModelContainer, deviceID: String, gate: @escaping @MainActor () -> ArchiveImportGate, syncs: Bool,
        background: ArchiveImportBackground?
    ) {
        self.init(
            check: Self.liveCheck(container: container, deviceID: deviceID), gate: gate, syncs: syncs,
            background: background)
    }

    /// The live check, whose result imports the folder it checked.
    nonisolated static func liveCheck(container: ModelContainer, deviceID: String) -> Check {
        let importer = ArchiveImporter(container: container, deviceID: deviceID)
        return { folder, progress in
            let check = try await importer.check(folder, progress: progress)
            return Checked(summary: check.summary) { await importer.run(check, progress: $0) }
        }
    }

    /// Whether a check or an import runs.
    var isRunning: Bool {
        switch phase {
        case .checking, .importing: true
        default: false
        }
    }

    /// Whether an import is under way, the summary that waits for the user included: the export starts nothing then.
    var isBusy: Bool {
        if case .ready = phase { return true }
        return isRunning
    }

    /// Reads the gate again: the app calls it at each CloudKit import event, the views when the summary appears.
    func refreshGate() {
        let now = readGate()
        if now != gate { gate = now }
    }

    /// Checks `folder`; nothing while an import is under way or the export runs.
    func start(from folder: URL) {
        guard !isBusy, !isExcluded() else { return }
        refreshGate()
        endAccess = access.begin(folder)
        phase = .checking(nil)
        let check = check
        task = Task { [weak self] in
            let (updates, continuation) = AsyncStream.makeStream(
                of: ArchiveImportProgress.self, bufferingPolicy: .bufferingNewest(1))
            let shown = Task { [weak self] in
                for await progress in updates {
                    guard let self, case .checking = self.phase else { continue }
                    self.phase = .checking(progress)
                }
            }
            var result: Result<Checked, any Error>
            do {
                result = .success(try await check(folder) { continuation.yield($0) })
            } catch {
                result = .failure(error)
            }
            continuation.finish()
            await shown.value
            // The check observes a cancellation only between two groups of documents; one that came later is still a
            // Cancel.
            if case .success = result, Task.isCancelled { result = .failure(CancellationError()) }
            self?.checkEnded(result)
        }
    }

    /// Imports the checked folder. Nothing unless the summary is shown, while the gate is blocked (read again now), or
    /// while the export runs.
    func confirm() {
        guard case .ready = phase, let checked else { return }
        refreshGate()
        guard gate == .open, !isExcluded() else { return }
        self.checked = nil
        phase = .importing(nil)
        isExpired = false
        background?.importStarted { [weak self] in self?.expire() }
        task = Task { [weak self] in
            let (updates, continuation) = AsyncStream.makeStream(
                of: ArchiveImportProgress.self, bufferingPolicy: .bufferingNewest(1))
            let shown = Task { [weak self] in
                for await progress in updates {
                    guard let self, case .importing = self.phase else { continue }
                    self.phase = .importing(progress)
                    self.background?.progress(progress)
                }
            }
            let report = await checked.run { continuation.yield($0) }
            continuation.finish()
            await shown.value
            self?.importEnded(report)
        }
    }

    /// The folder picker failed before a check started.
    func pickerFailed(_ error: any Error) {
        guard !isBusy else { return }
        Log.archive.error("The folder picker failed: \(Log.code(of: error), privacy: .public)")
        phase = .failed(error.localizedDescription, nil)
    }

    /// Stops the check, or the import after its current document (what it saved stays); with the summary shown, the
    /// folder is not imported.
    func cancel() {
        if case .ready = phase {
            release()
            phase = .idle
        } else {
            task?.cancel()
        }
    }

    /// The iPhone's settings were closed (Done or the swipe): a summary that waits is dropped and a running check is
    /// cancelled, so the folder's scope is given back and the export is free again. A running import is left alone
    /// (it has its continued processing, and Cancel is the user's own); a result holds no scope.
    func settingsClosed() {
        switch phase {
        case .ready: cancel()
        case .checking: task?.cancel()
        default: break
        }
    }

    /// Clears an ended import's result, or the summary without importing; nothing while a check or an import runs.
    func dismiss() {
        guard !isRunning else { return }
        release()
        phase = .idle
    }

    /// The system ended the continued processing: the import is cancelled as by Cancel.
    private func expire() {
        guard case .importing = phase else { return }
        isExpired = true
        task?.cancel()
    }

    private func checkEnded(_ result: Result<Checked, any Error>) {
        task = nil
        switch result {
        case .success(let checked):
            self.checked = checked
            refreshGate()
            phase = .ready(checked.summary)
            return
        case .failure(let error) where error is CancellationError:
            phase = .cancelled(nil)
        case .failure(let refusal as ArchiveIntegrity.Refusal):
            phase = .refused(refusal)
        case .failure(let error):
            phase = .failed(error.localizedDescription, nil)
        }
        release()
    }

    private func importEnded(_ report: ArchiveImportReport) {
        task = nil
        switch report.end {
        case .finished: phase = .finished(report)
        case .cancelled: phase = isExpired ? .stoppedInBackground(report) : .cancelled(report)
        case .failed(let code): phase = .failed(code, report)
        case .noRoom: phase = .noRoom(report)
        }
        release()
        background?.importEnded(success: report.end == .finished)
    }

    /// Gives the folder's access back and forgets the checked folder; nothing when neither is held.
    private func release() {
        checked = nil
        endAccess?()
        endAccess = nil
    }
}
