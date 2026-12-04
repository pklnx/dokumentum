#if os(iOS)
    import DokumentumCore
    import DokumentumKit
    import Foundation
    import Observation
    import UniformTypeIdentifiers

    /// Imports what the share extension left in the app group's queue (plan of pklnx/dokumentum-legacy#4, part 4). iOS only: the Mac
    /// has no app group and no share extension.
    ///
    /// - **When:** at launch and on every `scenePhase == .active` (`DokumentumApp`). A launch produces `.active`
    ///   too, so **one run at a time**: a request during a run queues exactly one more run, however many arrive
    ///   (pklnx/dokumentum-legacy#56's `RepairScheduler`). No item is attempted twice by overlapping runs.
    /// - **How:** oldest item first, through the app's one `DocumentImporter` (so after any window's own imports),
    ///   with the item's type (a PDF as `.file`, an image always as `.image`) and its name as data
    ///   (`ShareQueue.fileName(fromShared:)`). Before it imports an item, the run counts an attempt in the item.
    /// - **Removal:** an item is removed only after its document was saved, or after the importer reported it as
    ///   a duplicate. A failure keeps it for the next run; its third failure moves it to `Failed/`, which nothing
    ///   empties (PQ6). A crash between the save and the removal imports the item again next time, which the
    ///   duplicate check turns into a duplicate, and then it is removed: no second document.
    /// - **No room** (#61, part 1; `data-model.md`, "Room before a save"): an item the importer refuses for room
    ///   (`.failed(.noRoom)`) stays, its attempt is given back (`ShareQueue.giveBackAttempt`), so a full disk never
    ///   moves it to `Failed/`, and the run stops before the next item, which would meet the same disk. The item is a
    ///   kept entry of the run's report (`ImportReport.addKept`) and the next run with room imports it. If the give-back
    ///   fails, the item keeps the usual limit: kept while attempts remain, moved to `Failed/` on its last one.
    /// - **What the user sees:** no selection, nothing opened (PQ12); the Inbox lists the new documents. A run
    ///   with duplicates, with items moved to `Failed/` or with kept items leaves a report, which the window shows as the
    ///   usual notice (PQ4). Other failures that are tried again are not reported yet, so a notice names each such item
    ///   once; a kept item is reported at every run that keeps it.
    /// - **Where:** the group container from `containerURL(forSecurityApplicationGroupIdentifier:)`. Without one
    ///   (no entitlement) the importer is off. A run that stays away from real data (`TestEnvironment.isIsolated`:
    ///   unit tests in the app host, UI tests' in-memory stores; and every `-UITestLocalStore` launch) refuses the
    ///   real group container
    ///   (`ArchiveStore.isLiveStorePath`), as the store does; tests pass a temporary folder.
    @MainActor @Observable
    final class ShareQueueImporter {
        /// The work of one run, off the main actor.
        let runner: ShareQueueRunner

        /// The reports to show, oldest first; `takeReports()` hands them to the window.
        private(set) var reports: [ImportReport] = []
        /// Whether a request arrived during the run that is going on, so one more run follows it.
        private(set) var isQueued = false
        /// How many runs ended. For tests.
        private(set) var completedRuns = 0
        /// Called after each run with its report. For tests, which wait for it instead of polling.
        @ObservationIgnored var didFinishRun: (@MainActor (ImportReport) -> Void)?

        @ObservationIgnored private var running: Task<Void, Never>?

        init(runner: ShareQueueRunner) {
            self.runner = runner
        }

        /// The app's importer on the app group's queue, or `nil` when there is no group container, the run must not
        /// touch it (`queue(groupContainer:isIsolated:allowsExternalWork:)`), or the launch was refused: the items
        /// stay in the queue until a launch that opens the archive imports them.
        static func forApp(importer: any DocumentImporting, launchStore: LaunchStore) -> ShareQueueImporter? {
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: ShareQueue.appGroupIdentifier)
            let isolated = isIsolatedLaunch(
                isIsolated: TestEnvironment.isIsolated, arguments: ProcessInfo.processInfo.arguments)
            guard
                let queue = queue(
                    groupContainer: container, isIsolated: isolated, allowsExternalWork: launchStore.allowsExternalWork)
            else {
                return nil
            }
            return ShareQueueImporter(runner: ShareQueueRunner(queue: queue, importer: importer))
        }

        /// The queue in `groupContainer`, or `nil`: on a launch that allows no external work (a refused one, pklnx/dokumentum-legacy#54), without
        /// a container (no app group entitlement), and in a run that stays away from real data when the folder is where
        /// real data lives (`isLiveStorePath`: the app group). Tests pass a temporary folder.
        nonisolated static func queue(groupContainer: URL?, isIsolated: Bool, allowsExternalWork: Bool) -> ShareQueue? {
            guard allowsExternalWork else {
                Log.importing.notice("The launch was refused; the share queue is left for the next launch")
                return nil
            }
            guard let groupContainer else {
                Log.importing.error("No app group container; the share queue is not imported")
                return nil
            }
            if isIsolated && ArchiveStore.isLiveStorePath(groupContainer) {
                Log.importing.notice("An isolated run leaves the app group's share queue alone")
                return nil
            }
            return ShareQueue(groupContainer: groupContainer)
        }

        /// Whether this launch must leave the real queue alone: a run that stays away from real data
        /// (`TestEnvironment.isIsolated`), and also a UI test's launch with a local store on disk
        /// (`-UITestLocalStore`, DEBUG), which is not isolated for the store but must not take the device's shared
        /// items into its throwaway store (review of pklnx/dokumentum-legacy#85, B-N1).
        nonisolated static func isIsolatedLaunch(isIsolated: Bool, arguments: [String]) -> Bool {
            #if DEBUG
                if arguments.contains(UITestLocalStore.argument) { return true }
            #endif
            return isIsolated
        }

        /// Runs now, or once more after the run that is going on.
        func requestRun() {
            guard running == nil else {
                isQueued = true
                return
            }
            running = Task { [weak self] in await self?.drain() }
        }

        /// The reports not shown yet, oldest first; they are handed over once.
        func takeReports() -> [ImportReport] {
            defer { reports = [] }
            return reports
        }

        private func drain() async {
            repeat {
                isQueued = false
                let report = await runner.run()
                completedRuns += 1
                if report.notice(.app) != nil { reports.append(report) }
                didFinishRun?(report)
            } while isQueued
            running = nil
        }
    }

    /// One pass over the queue (see `ShareQueueImporter`). Nonisolated: the payloads are read and the queue's
    /// files written off the main actor.
    struct ShareQueueRunner: Sendable {
        let queue: ShareQueue
        let importer: any DocumentImporting
        let now: @Sendable () -> Date
        /// Tests only: runs before the item's import, after its attempt was counted.
        let willImport: (@Sendable (ShareQueueItem) async -> Void)?
        /// Tests only: asked after a save or a duplicate, before the item is removed; `false` skips the removal,
        /// as a crash at that point would (the crash case).
        let shouldRemove: (@Sendable (ShareQueueItem) async -> Bool)?
        /// Gives an item refused for room its attempt back; `nil` is `ShareQueue.giveBackAttempt`. Tests make it throw.
        let giveBack: (@Sendable (ShareQueueItem) throws -> Void)?

        init(
            queue: ShareQueue, importer: any DocumentImporting, now: @escaping @Sendable () -> Date = { Date() },
            willImport: (@Sendable (ShareQueueItem) async -> Void)? = nil,
            shouldRemove: (@Sendable (ShareQueueItem) async -> Bool)? = nil,
            giveBack: (@Sendable (ShareQueueItem) throws -> Void)? = nil
        ) {
            self.queue = queue
            self.importer = importer
            self.now = now
            self.willImport = willImport
            self.shouldRemove = shouldRemove
            self.giveBack = giveBack
        }

        /// What one item adds to the run's report.
        private enum ItemResult {
            /// An entry: imported, a duplicate, or moved to `Failed/`.
            case entry(ImportReport.Entry)
            /// Refused for room and kept in the queue (#61): a kept entry, and the run stops.
            case kept
            /// Kept for another attempt, not reported yet.
            case none
        }

        /// Imports every item, oldest first, and returns the run's report: one entry per item imported, skipped
        /// as a duplicate, or moved to `Failed/`, and one kept entry for an item refused for room, after which the
        /// run stops (#61). Other items kept for another attempt are not in it.
        @concurrent
        func run() async -> ImportReport {
            var report = ImportReport()
            let stale = queue.removeStaleIncoming(now: now())
            let scan = queue.scan()
            if stale > 0 || !scan.movedToFailed.isEmpty || !scan.newerVersion.isEmpty {
                Log.importing.notice(
                    """
                    Share queue: \(stale, privacy: .public) unfinished items removed, \
                    \(scan.movedToFailed.count, privacy: .public) unreadable moved to Failed, \
                    \(scan.newerVersion.count, privacy: .public) of a newer version left
                    """)
            }
            for item in scan.items {
                let result = await importItem(item)
                switch result {
                case .entry(let entry):
                    report.add(fileName: entry.fileName, outcome: entry.outcome)
                case .kept:
                    report.addKept(fileName: item.fileName)
                case .none:
                    break
                }
                // No room: the next item would meet the same disk.
                if case .kept = result { break }
                if case .entry(let entry) = result, entry.outcome == .failed(.noRoom) { break }
            }
            Log.importing.notice(
                """
                Share queue run: \(scan.items.count, privacy: .public) items, \
                \(report.imported.count, privacy: .public) imported, \
                \(report.duplicates.count, privacy: .public) duplicates, \
                \(report.failures.count, privacy: .public) moved to Failed, \
                \(report.kept.count, privacy: .public) kept for room
                """)
            return report
        }

        /// One item: what it adds to the report.
        private func importItem(_ item: ShareQueueItem) async -> ItemResult {
            let fileName = item.fileName
            // A crash during an earlier attempt can leave an item with no attempt left.
            if item.hasNoAttemptsLeft {
                return moveToFailed(item, outcome: .failed(.couldNotRead))
            }
            let attempted: ShareQueueItem
            do {
                attempted = try queue.recordAttempt(item)
            } catch {
                Log.importing.error("Share queue: attempt not recorded: \(Log.code(of: error), privacy: .public)")
                return .none
            }
            if let willImport { await willImport(attempted) }
            let outcome: ImportOutcome
            do {
                // Only a regular file: a link is never followed out of the queue (review of pklnx/dokumentum-legacy#85). Mapped, not
                // copied (pklnx/dokumentum-legacy#98): the attempt above is counted first, so a payload that crashes the read is bounded.
                let data = try queue.payload(of: attempted)
                outcome = await importer.importFile(
                    data: data, fileName: fileName, contentType: UTType(attempted.info.typeIdentifier),
                    source: .file)
            } catch {
                Log.importing.error("Share queue: payload not read: \(Log.code(of: error), privacy: .public)")
                outcome = .failed(.couldNotRead)
            }
            switch outcome {
            case .imported, .duplicate:
                // Saved, or already in the archive: only now the item may go.
                if let shouldRemove, !(await shouldRemove(attempted)) { return .none }
                do {
                    try queue.remove(attempted.id)
                } catch {
                    Log.importing.error("Share queue: item not removed: \(Log.code(of: error), privacy: .public)")
                }
                return .entry(ImportReport.Entry(fileName: fileName, outcome: outcome))
            case .failed(.noRoom):
                // No room (#61): the item stays with its attempt given back, so a full disk never moves it to Failed.
                do {
                    if let giveBack { try giveBack(attempted) } else { _ = try queue.giveBackAttempt(attempted) }
                    return .kept
                } catch {
                    Log.importing.error(
                        "Share queue: attempt not given back: \(Log.code(of: error), privacy: .public)")
                }
                guard attempted.hasNoAttemptsLeft else { return .kept }
                return moveToFailed(attempted, outcome: outcome)
            case .failed:
                guard attempted.hasNoAttemptsLeft else { return .none }
                return moveToFailed(attempted, outcome: outcome)
            }
        }

        private func moveToFailed(_ item: ShareQueueItem, outcome: ImportOutcome) -> ItemResult {
            do {
                try queue.moveToFailed(item.id)
            } catch {
                Log.importing.error("Share queue: item not moved to Failed: \(Log.code(of: error), privacy: .public)")
                return .none
            }
            Log.importing.notice(
                "Share queue: an item moved to Failed after \(item.info.attempts, privacy: .public) attempts")
            return .entry(ImportReport.Entry(fileName: item.fileName, outcome: outcome))
        }
    }
#endif
