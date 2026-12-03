import DokumentumCore
import DokumentumKit
import Foundation

/// The backup import's own continued processing on the iPhone (pklnx/dokumentum-legacy#268, part 2): each import asks for a
/// `BGContinuedProcessingTask` of its own when the user confirms the summary, so it goes on when the user leaves the
/// app. The same pattern as the export's (`ArchiveExportBackground`), with its own request and texts; the check
/// before the summary only reads and asks for none.
///
/// - **Identifier:** `continuedPrefix` followed by a new UUID per import, registered just before its submission and
///   submitted only when that registration succeeded. The Info.plist's `space.pklnx.Dokumentum.continued.*` covers
///   it, so the plist and its pin stay unchanged. Each identifier is registered once per process: the scheduler is
///   the app's `SystemBackgroundTasks`, whose process-wide set refuses a second registration (pklnx/dokumentum-legacy#194).
/// - **Strategy `.fail`:** when the system cannot start the task now, the import runs in the foreground only.
/// - **Progress** (the SDK requires it): "Importing archive", documents handled of all, after each group of one `id`.
/// - **Expiry:** the import is cancelled; what it saved stays, and importing the folder again continues. The task
///   completes (without success) when the import has ended. A process the system ends before that leaves whole
///   groups only (part 1: one save per group of one `id`, a single document unless the archive holds copies, pklnx/dokumentum-legacy#381).
/// - **The end:** the task completes with success when the import finished, without when it failed or was cancelled.
///   A launch of a request that is no longer asked for (the import ended before the system started it) completes at
///   once.
///
/// The logic is platform-independent, so its tests run on the Mac too (`ArchiveImportModelTests`, with the fake
/// scheduler of `BackgroundProcessingTests`); the real task is the maintainer's device check.
@MainActor
final class ArchiveImportBackground {
    private let tasks: any BackgroundTaskScheduling
    /// The identifier registered and submitted for the running import, until the system starts it or refuses it.
    private var requested: String?
    /// The running task, and its identifier (for the log).
    private var running: (any BackgroundTaskHandle)?
    private var runningIdentifier = ""
    /// Cancels the running import (`ArchiveImportModel`); set from its start to its end.
    private var expire: (@MainActor () -> Void)?
    /// Whether the system ended the running task; it completes when the import has ended.
    private var hasExpired = false
    private var latest: ArchiveImportProgress?

    /// Called after each submission attempt with its identifier and whether it was accepted. For tests, which wait
    /// for it instead of polling.
    var didSubmit: (@MainActor (String, Bool) -> Void)?

    init(tasks: any BackgroundTaskScheduling) {
        self.tasks = tasks
    }

    /// An import started: registers and submits a continued-processing request of its own. `expire` cancels it.
    func importStarted(expire: @escaping @MainActor () -> Void) {
        self.expire = expire
        latest = nil
        hasExpired = false
        let identifier = BackgroundTaskIdentifier.continuedPrefix + UUID().uuidString
        let accepted = tasks.register(identifier) { [weak self] task in
            self?.started(task, identifier: identifier)
        }
        guard accepted else {
            Log.archive.error("Background task not registered: \(identifier, privacy: .public)")
            didSubmit?(identifier, false)
            return
        }
        requested = identifier
        let (title, subtitle) = ArchiveImportText.backgroundTexts(nil)
        let tasks = tasks
        Task {
            do {
                try await tasks.submitContinued(identifier: identifier, title: title, subtitle: subtitle)
                Log.archive.notice("Continued import requested: \(identifier, privacy: .public)")
                didSubmit?(identifier, true)
            } catch {
                // `.fail`: the system cannot start it now; the import runs in the foreground only.
                Log.archive.notice("Continued import not started: \(Log.code(of: error), privacy: .public)")
                if requested == identifier { requested = nil }
                didSubmit?(identifier, false)
            }
        }
    }

    /// The import handled another document.
    func progress(_ progress: ArchiveImportProgress) {
        latest = progress
        report()
    }

    /// The import ended: the running task completes, a request not started yet is no longer asked for.
    func importEnded(success: Bool) {
        requested = nil
        expire = nil
        guard let running else { return }
        self.running = nil
        Log.archive.notice(
            "Continued import ended: \(self.runningIdentifier, privacy: .public) success=\(success && !self.hasExpired)"
        )
        running.complete(success: success && !hasExpired)
    }

    private func started(_ task: any BackgroundTaskHandle, identifier: String) {
        guard identifier == requested, expire != nil else {
            Log.archive.notice("Continued import launch ignored: \(identifier, privacy: .public)")
            task.complete(success: false)
            return
        }
        Log.archive.notice("Continued import started: \(identifier, privacy: .public)")
        requested = nil
        running = task
        runningIdentifier = identifier
        task.onExpiration { [weak self, weak task] in
            guard let self, let task, task === self.running else { return }
            Log.archive.notice("Continued import expired: \(self.runningIdentifier, privacy: .public)")
            self.hasExpired = true
            self.expire?()
        }
        report()
    }

    private func report() {
        guard let running else { return }
        let (title, subtitle) = ArchiveImportText.backgroundTexts(latest)
        running.report(completed: latest?.done ?? 0, total: latest?.total ?? 0, title: title, subtitle: subtitle)
    }
}
