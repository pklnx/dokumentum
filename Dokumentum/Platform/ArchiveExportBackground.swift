import DokumentumCore
import DokumentumKit
import Foundation

/// The backup export's own continued processing on the iPhone (pklnx/dokumentum-legacy#17, part 2; plan §4, re-review N-R6): each export asks
/// for a `BGContinuedProcessingTask` of its own, so it goes on when the user leaves the app. The pattern is the
/// processing queue's after a user's import (`BackgroundProcessing`), with its own request:
///
/// - **Identifier:** `continuedPrefix` followed by a new UUID per export, registered just before its submission and
///   submitted only when that registration succeeded. The Info.plist's `space.pklnx.Dokumentum.continued.*` covers
///   it, so the plist and its pin stay unchanged. Each identifier is registered once per process: the scheduler is
///   the app's `SystemBackgroundTasks`, whose process-wide set refuses a second registration (pklnx/dokumentum-legacy#194).
/// - **Strategy `.fail`:** when the system cannot start the task now, the export runs in the foreground only.
/// - **Progress** (the SDK requires it): "Exporting archive", documents handled of all, after each document. A late
///   successful launch reports its own final count once before completing (unless the total is zero or absent).
/// - **Expiry:** the export is cancelled, which removes its partial folder; the task completes (without success)
///   when the export has ended, so the removal comes first. A process the system ends before that leaves the
///   `….partial` folder, which the README and the format call incomplete.
/// - **The end (pklnx/dokumentum-legacy#280):** each registered request keeps its own outcome, also after dismissal or another export.
///   A launch after the export ended completes at once with that outcome: success only if it finished without expiry.
///   Refused submissions and unmatched launches complete without success. Submission may return after launch or end;
///   it changes only its own record. Registered handlers retain only a small record after end, with no export closure.
///
/// The logic is platform-independent, so its tests run on the Mac too (`ArchiveExportModelTests`, with the fake
/// scheduler of `BackgroundProcessingTests`); the real task is the maintainer's device check.
@MainActor
final class ArchiveExportBackground {
    private let tasks: any BackgroundTaskScheduling
    /// Only the running export. Its registered handler keeps the record after end for a late launch.
    private var current: Request?

    @MainActor private final class Request {
        enum Submission {
            case pending, accepted, refused
        }

        let identifier = BackgroundTaskIdentifier.continuedPrefix + UUID().uuidString
        var submission = Submission.pending
        var outcome: Bool?
        var latest: ArchiveExportProgress?
        var running: (any BackgroundTaskHandle)?
        var expire: (@MainActor () -> Void)?
        var hasExpired = false
        /// A submission error arriving after a launch must not revise that handle's completion path.
        var hasLaunched = false

        init(expire: @escaping @MainActor () -> Void) {
            self.expire = expire
        }
    }

    /// Called after each submission attempt with its identifier and whether it was accepted. For tests, which wait
    /// for it instead of polling.
    var didSubmit: (@MainActor (String, Bool) -> Void)?

    init(tasks: any BackgroundTaskScheduling) {
        self.tasks = tasks
    }

    /// An export started: registers and submits a continued-processing request of its own. `expire` cancels it.
    func exportStarted(expire: @escaping @MainActor () -> Void) {
        let request = Request(expire: expire)
        current = request
        let identifier = request.identifier
        let accepted = tasks.register(identifier) { [weak self] task in
            Self.started(task, request: request, owner: self)
        }
        guard accepted else {
            request.submission = .refused
            Log.archive.error("Background task not registered: \(identifier, privacy: .public)")
            didSubmit?(identifier, false)
            return
        }
        let (title, subtitle) = ArchiveExportText.backgroundTexts(nil)
        let tasks = tasks
        Task { [weak self] in
            do {
                try await tasks.submitContinued(identifier: identifier, title: title, subtitle: subtitle)
                request.submission = .accepted
                Log.archive.notice("Continued export requested: \(identifier, privacy: .public)")
                self?.didSubmit?(identifier, true)
            } catch {
                // `.fail`: the system cannot start it now; the export runs in the foreground only.
                Log.archive.notice("Continued export not started: \(Log.code(of: error), privacy: .public)")
                if !request.hasLaunched { request.submission = .refused }
                self?.didSubmit?(identifier, false)
            }
        }
    }

    /// The export handled another document.
    func progress(_ progress: ArchiveExportProgress) {
        guard let request = current else { return }
        request.latest = progress
        if let running = request.running { Self.report(progress, to: running) }
    }

    /// Save this export's outcome before releasing its live state. A late launch can still report the final count
    /// and complete truthfully; neither dismissal nor a subsequent export changes this record.
    func exportEnded(success: Bool) {
        guard let request = current else { return }
        let completed = success && !request.hasExpired
        request.outcome = completed
        if !completed { request.latest = nil }
        let running = request.running
        request.running = nil
        request.expire = nil
        current = nil
        guard let running else { return }
        Log.archive.notice(
            "Continued export ended: \(request.identifier, privacy: .public) success=\(completed, privacy: .public)"
        )
        running.complete(success: completed)
    }

    /// Terminal records can answer without a live owner; only the owner's current request may attach a live task.
    private static func started(
        _ task: any BackgroundTaskHandle, request: Request, owner: ArchiveExportBackground?
    ) {
        let identifier = request.identifier
        guard request.submission != .refused else {
            Log.archive.notice("Continued export launch refused: \(identifier, privacy: .public)")
            task.complete(success: false)
            return
        }
        if let success = request.outcome {
            request.hasLaunched = true
            if success, let latest = request.latest, latest.total > 0 {
                report(latest, to: task)
            }
            Log.archive.notice(
                "Continued export late launch: \(identifier, privacy: .public) success=\(success, privacy: .public)")
            task.complete(success: success)
            return
        }
        guard let owner, owner.current === request, request.running == nil, request.expire != nil else {
            Log.archive.notice("Continued export launch ignored: \(identifier, privacy: .public)")
            task.complete(success: false)
            return
        }
        Log.archive.notice("Continued export started: \(identifier, privacy: .public)")
        request.hasLaunched = true
        request.running = task
        task.onExpiration { [weak owner, weak request, weak task] in
            guard let owner, let request, let task, let current = owner.current,
                current === request, task === current.running
            else { return }
            Log.archive.notice("Continued export expired: \(current.identifier, privacy: .public)")
            current.hasExpired = true
            current.expire?()
        }
        report(request.latest, to: task)
    }

    private static func report(_ progress: ArchiveExportProgress?, to task: any BackgroundTaskHandle) {
        let (title, subtitle) = ArchiveExportText.backgroundTexts(progress)
        task.report(completed: progress?.done ?? 0, total: progress?.total ?? 0, title: title, subtitle: subtitle)
    }
}
