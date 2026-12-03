import DokumentumCore
import DokumentumKit
import Foundation
import Observation
import SwiftData

/// The backup export in the app (pklnx/dokumentum-legacy#17, part 2; plan §4): File › Export Archive… on the Mac, Settings › Export Archive on
/// the iPhone. The user picks a folder; the export (`ArchiveExporter`, part 1) writes a new archive folder into it, with
/// its progress and Cancel, and ends with its result, the failure, or the cancellation. The app holds one, so one
/// export runs at a time, and every window shows the same one: on the Mac each window presents the sheet while the
/// phase is not idle.
///
/// The export runs off the main actor; its progress arrives through a stream and is shown in order. Cancel cancels the
/// export's task: the exporter stops between documents and removes the folder it created. On the iPhone the export
/// asks for its own continued processing (`ArchiveExportBackground`), whose expiry cancels it the same way.
@MainActor @Observable
final class ArchiveExportModel {
    /// One export into `folder`: reports progress to its argument and returns the report, or throws (also
    /// `CancellationError`).
    typealias Run =
        @Sendable (_ folder: URL, _ progress: @escaping @Sendable (ArchiveExportProgress) -> Void) async throws ->
        ArchiveExportReport

    enum Phase: Equatable {
        /// Nothing to show: no export since the app started, or its end was dismissed.
        case idle
        /// Running; the newest progress, `nil` before the first.
        case running(ArchiveExportProgress?)
        case finished(ArchiveExportReport)
        /// Cancelled by the user.
        case cancelled
        /// Cancelled because the system ended the iPhone's continued processing.
        case stoppedInBackground
        /// Failed, with the system's description of the error.
        case failed(String)
    }

    private(set) var phase = Phase.idle
    /// The running export's task, for tests: they await its `value`.
    private(set) var task: Task<Void, Never>?
    /// The folder a Debug UI test launch exports into without a folder picker (`UITestArchiveExport`); `nil` in the app.
    var folderWithoutPicker: URL?
    /// Whether the backup import is under way (pklnx/dokumentum-legacy#268, part 2): nothing starts then. The app sets it.
    var isExcluded: @MainActor () -> Bool = { false }
    private let run: Run
    private let background: ArchiveExportBackground?
    /// Whether the running export was cancelled by the system's expiry, not by the user.
    private var isExpired = false

    init(run: @escaping Run, background: ArchiveExportBackground? = nil) {
        self.run = run
        self.background = background
    }

    /// The app's model: `ArchiveExporter` on the app's container, inside the picked folder's security-scoped access.
    convenience init(container: ModelContainer, background: ArchiveExportBackground?) {
        self.init(run: Self.liveRun(container: container), background: background)
    }

    /// The live export: the exporter with this build's version, inside the folder's security-scoped access (the
    /// folder picker's URL; the Mac's `user-selected.read-write`).
    nonisolated static func liveRun(container: ModelContainer) -> Run {
        let info = Bundle.main.infoDictionary ?? [:]
        let exporter = ArchiveExporter(
            appVersion: info["CFBundleShortVersionString"] as? String ?? "",
            appBuild: info["CFBundleVersion"] as? String ?? "")
        return { folder, progress in
            let accessing = folder.startAccessingSecurityScopedResource()
            defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
            return try await exporter.export(from: container, into: folder, progress: progress)
        }
    }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// Whether there is nothing to show: no export since the app started, or its end was dismissed. Every Mac window
    /// shows a sheet while this is `false`.
    var isIdle: Bool { phase == .idle }

    /// Starts an export into `folder`; nothing while one runs or the import is under way. Returns whether it started:
    /// a window that is refused can say so.
    @discardableResult
    func start(into folder: URL) -> Bool {
        guard !isRunning, !isExcluded() else { return false }
        phase = .running(nil)
        isExpired = false
        background?.exportStarted { [weak self] in self?.expire() }
        let run = run
        task = Task { [weak self] in
            let (updates, continuation) = AsyncStream.makeStream(
                of: ArchiveExportProgress.self, bufferingPolicy: .bufferingNewest(1))
            let shown = Task { [weak self] in
                for await progress in updates {
                    guard let self, case .running = self.phase else { continue }
                    self.phase = .running(progress)
                    self.background?.progress(progress)
                }
            }
            let result: Result<ArchiveExportReport, any Error>
            do {
                result = .success(try await run(folder) { continuation.yield($0) })
            } catch {
                result = .failure(error)
            }
            continuation.finish()
            await shown.value
            self?.finish(result, folder: folder)
        }
        return true
    }

    #if os(macOS)
        /// What a Mac window does with the answer of its folder panel (pklnx/dokumentum-legacy#280): a folder starts the export only while
        /// there is nothing to show, and a failure is recorded only then. The panel may have been open through another
        /// window's whole export; its folder then replaces no running export and no result that is still shown, and the
        /// window shows what the model has. Returns whether this window started an export.
        func panelAnswered(_ result: Result<URL, any Error>) -> Bool {
            guard isIdle else { return false }
            switch result {
            case .success(let folder): return start(into: folder)
            case .failure(let error):
                pickerFailed(error)
                return false
            }
        }
    #endif

    /// The folder picker failed before an export started.
    func pickerFailed(_ error: any Error) {
        guard !isRunning else { return }
        Log.archive.error("The folder picker failed: \(Log.code(of: error), privacy: .public)")
        phase = .failed(error.localizedDescription)
    }

    /// Stops the export after its current document; it removes the folder it created.
    func cancel() {
        task?.cancel()
    }

    /// Clears an ended export's result; nothing while one runs.
    func dismiss() {
        guard !isRunning else { return }
        phase = .idle
    }

    /// The system ended the continued processing: the export is cancelled as by Cancel.
    private func expire() {
        guard isRunning else { return }
        isExpired = true
        task?.cancel()
    }

    private func finish(_ result: Result<ArchiveExportReport, any Error>, folder: URL) {
        switch result {
        case .success(let report):
            phase = .finished(report)
        case .failure(let error) where error is CancellationError:
            phase = isExpired ? .stoppedInBackground : .cancelled
        case .failure(let error):
            phase = .failed(ArchiveExportText.failureDescription(of: error, in: folder))
        }
        background?.exportEnded(success: { if case .finished = phase { true } else { false } }())
        task = nil
    }
}
