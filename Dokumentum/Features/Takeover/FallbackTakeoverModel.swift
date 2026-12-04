import DokumentumCore
import DokumentumKit
import Foundation
import Observation
import SwiftData
import Synchronization

/// A model whose import gate (P8) follows the repair's CloudKit import events: the backup import and the take-over of
/// the second fallback. `ArchiveImportWiring.follow` refreshes every one of them from the one closure the repair holds
/// (pklnx/dokumentum-legacy#54 item 11, N1).
@MainActor
protocol ImportGateFollowing: AnyObject {
    func refreshGate()
}

extension ArchiveImportModel: ImportGateFollowing {}

/// The take-over of the second fallback in the app (pklnx/dokumentum-legacy#54 item 11, part 2; plan §3): the bar at the top of the document
/// list that offers the documents of `Dokumentum-local.store` that are not in the main archive, takes them over with
/// its progress and Cancel, and ends with its result. The app holds at most one, created for the eligible launches
/// only (`FallbackTakeoverLaunch.kind`), so one take-over runs at a time and every window shows the same one.
///
/// - **Inspection.** `start()` inspects the fallback once per launch, off the main actor (`FallbackArchive.inspect`,
///   part 1). Nothing shows while it runs, for a fallback that is absent or cannot be read (Q1), with nothing to offer,
///   and while the take-over record cannot be read (plan rev 5, N3): the documents wait for a later launch.
/// - **Availability** of "Take Over" (B5, Q5): a local archive is always on. A syncing archive is off with its reason
///   while there is no iCloud account (`noAccount`) or iCloud is not available (`unavailable`: restricted, could not
///   be determined, temporarily unavailable, iCloud off), and then while the import gate is blocked
///   (`waitingForImport`). The account is read live, so a view follows the sync monitor and the button turns on when
///   iCloud is back; the gate is read when the offer appears, at every CloudKit import event (`refreshGate`) and on the
///   tap. Core reads the gate again before it writes (`FallbackArchive.takeOver`), through `availability`.
/// - **The run.** No confirmation: "Preparing to take over…" until the first document, then "Taking over 3 of 7" with
///   Cancel. Cancel stops between two documents; what was saved stays, and a later run continues. A run that Core
///   finds blocked writes nothing and goes back to the offer.
/// - **The end.** "OK" after a run that took over nothing (finished, cancelled or failed) hides the bar for the rest of
///   the session (N3, Q4); after a run that took over something it inspects again, so the bar shows what is left or
///   disappears. There is no "Not Now" and no dismiss (Q4).
/// - **Exclusion.** Nothing starts while the backup export or import runs (`isExcluded`); they start nothing while this
///   model runs (`ArchiveImportWiring.exclude`).
/// - **The release** (part 3; plan §2, B4): quietly, with no bar. A pass (`FallbackArchive.release`) runs after each
///   inspection and each run, and on a syncing archive after each successful export of its store that the record
///   owner observed (`CloudSyncEvents.observe`, on the posting thread). Passes never overlap each other, an inspection
///   or a run: those wait for a running pass, and a pass asked for meanwhile runs after them. The inspection is kept
///   for the release while something may still leave the fallback in this session. `allowsRelease` is `false` for the
///   UI-test fixture's launch, which never releases; the Core pass refuses too.
/// - **The Sync lab's fallback line** (Debug) reads `diagnostics`.
@MainActor @Observable
final class FallbackTakeoverModel: ImportGateFollowing {
    typealias Progress = @Sendable (ArchiveImportProgress) -> Void
    typealias CoreGate = @Sendable () async -> ArchiveImportGate

    /// What an inspection found: the documents to offer and the take-over of exactly that inspection.
    struct Found: Sendable {
        /// Pending and changed documents, the Trash included: the N of the notice.
        var offered: Int
        /// How many of them are in the Trash.
        var inTrash: Int
        /// The take-over record's state; an unavailable record shows nothing (rev 5, N3).
        var recordStatus: FallbackTakeoverRecord.Status
        /// Pending and changed apart, for the Sync lab's fallback line.
        var pending = 0
        var changed = 0
        /// The release of this inspection's taken-over documents (part 3); `nil` for an inspection that releases
        /// nothing (a stub, or a launch that may not release).
        var releaser: Releaser? = nil
        /// Takes over the inspected fallback; it does not throw, the report's `end` says how it ended.
        var run: @Sendable (_ gate: @escaping CoreGate, _ progress: @escaping Progress) async -> FallbackTakeoverReport
    }

    /// One release pass over an inspected fallback (part 3).
    struct Releaser: Sendable {
        var release: @Sendable () async -> FallbackArchive.ReleaseReport
    }

    /// Where and whether the live model releases: the gate's archive and the launch's `allowsRelease`, which the Core
    /// pass checks again.
    struct Release: Sendable {
        var archive: FallbackReleaseGate.Archive
        var allowsRelease: Bool
        /// The current iCloud account (the CloudKit user's record name) as each pass starts, `nil` while it is not known
        /// or not available: a syncing archive's gate counts both exports under one account (the amendment for N2 of the
        /// review of pklnx/dokumentum-legacy#438).
        var account: @Sendable () async -> String? = { nil }
    }

    /// The account a release pass goes by: the CloudKit user of the monitor's latest applied answer while the account
    /// is available, else none; never an earlier answer's user (D2 of the delta review of pklnx/dokumentum-legacy#438).
    static func currentAccount(_ monitor: CloudSyncMonitor?) -> String? {
        guard let monitor, monitor.status.accountState == .available else { return nil }
        return monitor.currentUserRecordID
    }

    /// The Sync lab's fallback line (Debug; plan §3): the inspection's verdict and counts, the release's counts and the
    /// successful exports of the archive's store observed since this launch started. Written off and on the main
    /// actor, read by the lab once a second.
    final class Diagnostics: Sendable {
        struct Values: Equatable, Sendable {
            /// `inspecting`, `none` (no fallback file), `unavailable(<reason>)` (Q1) or `readable`.
            var verdict = "inspecting"
            var pending = 0
            var changed = 0
            var waitingForExport = 0
            var waitingForLaterLaunch = 0
            /// Released in this launch.
            var released = 0
            var record = "none"
            var exportsThisLaunch = 0
        }

        private let values = Mutex(Values())
        private let exports = Mutex<(@Sendable () -> Int)?>(nil)

        var current: Values {
            var current = values.withLock { $0 }
            current.exportsThisLaunch = exports.withLock { $0 }?() ?? 0
            return current
        }

        func countExports(_ count: @escaping @Sendable () -> Int) {
            exports.withLock { $0 = count }
        }

        func inspected(_ inspection: FallbackArchive.Inspection) {
            values.withLock { values in
                switch inspection {
                case .none:
                    values.verdict = "none"
                    (values.pending, values.changed, values.record) = (0, 0, "none")
                case .unavailable(let reason):
                    values.verdict = "unavailable(\(reason))"
                    (values.pending, values.changed, values.record) = (0, 0, "none")
                case .holds(let holding):
                    values.verdict = "readable"
                    let counts = holding.counts
                    (values.pending, values.changed) = (counts.pending, counts.changed)
                    values.record = holding.recordStatus.logText
                }
            }
        }

        func released(_ report: FallbackArchive.ReleaseReport) {
            values.withLock { values in
                values.released += report.released
                values.waitingForExport = report.waitingForExport
                values.waitingForLaterLaunch = report.waitingForLaterLaunch
                if report.recordStatus != .missing || values.record == "none" {
                    values.record = report.recordStatus.logText
                }
            }
        }
    }

    /// Inspects the launch's fallback: `nil` when it is absent or cannot be read.
    typealias Inspect = @Sendable () async -> Found?

    /// What "Take Over"'s availability is decided from (plan §3, B5).
    struct Inputs {
        /// Whether the archive syncs with iCloud (a CloudKit choice that opened on CloudKit).
        var syncs: Bool
        /// Why the archive does not sync now; read live, so a view body follows the sync monitor.
        var syncOff: @MainActor () -> SyncOffReason?
        /// The import gate (P8), as the backup import's.
        var gate: @MainActor () -> ArchiveImportGate
    }

    enum Availability: Equatable {
        case on
        /// The import gate is blocked: "Wait until iCloud has finished syncing."
        case waitingForImport
        /// No iCloud account: "Sign in to iCloud to take them over."
        case noAccount
        /// iCloud is restricted, off, or cannot be reached: "iCloud is not available."
        case unavailable
        /// A backup import or export is busy (`isExcluded`): "Close the archive import first." The same line for the
        /// export (maintainer decision of 2026-11-24 on pklnx/dokumentum-legacy#433).
        case busy
    }

    struct Offer: Equatable {
        var count: Int
        var inTrash: Int
    }

    /// A run's end as the bar shows it.
    struct Result: Equatable {
        enum End: Equatable {
            /// `noRoom`: a group's save had no room on the device (#61).
            case finished, cancelled, failed, noRoom
        }

        var end: End
        /// Plain inserts, forks excluded (`FallbackTakeoverReport.imported`).
        var imported = 0
        var inTrash = 0
        var forked = 0
        var notTakenOver = 0

        /// Every document the run took over, forks included.
        var takenOver: Int { imported + forked }
    }

    enum Phase: Equatable {
        /// The launch's inspection, or the one after "OK", runs: nothing shows.
        case inspecting
        /// Nothing to offer, or hidden for the session.
        case hidden
        case offer(Offer)
        /// The export and the check, before the first document.
        case preparing
        case running(ArchiveImportProgress)
        case ended(Result)
    }

    private(set) var phase = Phase.inspecting
    /// The import gate as last read (`refreshGate`).
    private(set) var gate: ArchiveImportGate
    /// Set by "OK" after a run that took over nothing: no inspection shows the bar again in this session.
    private(set) var isHiddenForSession = false
    /// The running inspection's or take-over's task, for tests: they await its `value`.
    private(set) var task: Task<Void, Never>?
    /// Whether the archive syncs: the notice's second line and the availability depend on it.
    var syncs: Bool { inputs.syncs }
    /// Whether this launch may release taken-over documents from the fallback (part 3); `false` on the UI-test
    /// fixture's launch.
    let allowsRelease: Bool
    /// Whether the backup export or import is busy: nothing starts then. The app sets it.
    var isExcluded: @MainActor () -> Bool = { false }
    /// The running release pass, for tests: they await its `value` (a pass asked for meanwhile starts after it).
    private(set) var releaseTask: Task<Void, Never>?
    /// The Sync lab's fallback line.
    let diagnostics: Diagnostics
    /// The release of the inspection after a run (`FallbackTakeoverReport.inspection`); the live model sets it.
    @ObservationIgnored var releaserAfterRun: (@Sendable (FallbackTakeoverReport) -> Releaser?)?
    /// The observer that feeds the export events into the record owner (a syncing archive); kept for the session.
    @ObservationIgnored var exportObservation: NotificationObservation?

    @ObservationIgnored private let inspector: Inspect
    @ObservationIgnored private let inputs: Inputs
    /// The offered inspection, from the offer to the run's end.
    @ObservationIgnored private var found: Found?
    /// The inspection the release works on, while something may still leave the fallback in this session.
    @ObservationIgnored private var releaser: Releaser?
    /// A pass was asked for while another, an inspection or a run was going on.
    @ObservationIgnored private var releaseRequested = false

    init(inspect: @escaping Inspect, inputs: Inputs, allowsRelease: Bool, diagnostics: Diagnostics = Diagnostics()) {
        inspector = inspect
        self.inputs = inputs
        self.allowsRelease = allowsRelease
        self.diagnostics = diagnostics
        gate = inputs.gate()
    }

    /// Whether "Take Over" is on now, and why not.
    /// The account's reasons first, as they last; then a busy backup import or export; then the gate. Read in a view
    /// body, it follows the sync monitor and the export's and import's phases.
    var availability: Availability {
        guard inputs.syncs else { return isExcluded() ? .busy : .on }
        switch inputs.syncOff() {
        case .noAccount: return .noAccount
        case .restricted, .couldNotDetermine, .temporarilyUnavailable: return .unavailable
        case nil:
            if isExcluded() { return .busy }
            return gate == .open ? .on : .waitingForImport
        }
    }

    /// Whether a take-over runs: the export and import exclude it.
    var isRunning: Bool {
        switch phase {
        case .preparing, .running: true
        default: false
        }
    }

    /// The launch's inspection.
    func start() {
        inspect()
    }

    /// Reads the gate again: at each CloudKit import event, when the offer appears and on the tap.
    func refreshGate() {
        let now = inputs.gate()
        if now != gate { gate = now }
    }

    /// Takes over the offered documents; nothing unless the offer shows, while "Take Over" is off (the gate read again
    /// now) or while the backup export or import is busy.
    func takeOver() {
        guard case .offer = phase, let found else { return }
        refreshGate()
        guard availability == .on, !isExcluded() else { return }
        phase = .preparing
        // Core reads the gate before it writes and after the check, through the same rule as the button.
        let gate: CoreGate = { [weak self] in await self?.gateForRun() ?? .blocked }
        let releasing = releaseTask
        task = Task { [weak self] in
            // A release pass in progress ends first: the run exports the fallback the pass deletes from.
            await releasing?.value
            let (updates, continuation) = AsyncStream.makeStream(
                of: ArchiveImportProgress.self, bufferingPolicy: .bufferingNewest(1))
            let shown = Task { [weak self] in
                for await progress in updates {
                    guard let self, self.isRunning, progress.total > 0 else { continue }
                    self.phase = .running(progress)
                }
            }
            let report = await found.run(gate) { continuation.yield($0) }
            continuation.finish()
            await shown.value
            self?.ran(report)
        }
    }

    /// Stops the take-over after its current document; what it saved stays.
    func cancel() {
        guard isRunning else { return }
        task?.cancel()
    }

    /// "OK" under a run's result: hides the bar for the session after a run that took over nothing (N3), inspects again
    /// otherwise.
    func acknowledge() {
        guard case .ended(let result) = phase else { return }
        if result.takenOver == 0 {
            isHiddenForSession = true
            found = nil
            phase = .hidden
        } else {
            inspect()
        }
    }

    private func inspect() {
        guard !isRunning else { return }
        // The previous inspection's open fallback is given up before the next one opens it.
        found = nil
        phase = .inspecting
        let inspector = inspector
        let releasing = releaseTask
        task = Task { [weak self] in
            // A release pass in progress ends first: the inspection reads the rows the pass deletes.
            await releasing?.value
            let found = await inspector()
            self?.inspected(found)
        }
    }

    private func inspected(_ found: Found?) {
        task = nil
        releaser = found?.releaser
        defer { requestRelease() }
        guard !isHiddenForSession, let found, found.offered > 0 else {
            phase = .hidden
            return
        }
        // An unreadable record: no take-over may run unrecorded, so the documents wait for a later launch (rev 5, N3).
        if case .unavailable = found.recordStatus {
            phase = .hidden
            return
        }
        self.found = found
        refreshGate()
        phase = .offer(Offer(count: found.offered, inTrash: found.inTrash))
    }

    // MARK: The release (part 3)

    /// A successful export of the archive's store was observed: the gate may have opened.
    func exportEnded() {
        requestRelease()
    }

    /// Runs a release pass now, or once the running pass, inspection or run has ended.
    func requestRelease() {
        guard allowsRelease, releaser != nil else { return }
        guard releaseTask == nil, !isRunning, phase != .inspecting else {
            releaseRequested = true
            return
        }
        guard let releaser else { return }
        releaseRequested = false
        releaseTask = Task { [weak self] in
            let report = await releaser.release()
            self?.released(report)
        }
    }

    private func released(_ report: FallbackArchive.ReleaseReport) {
        releaseTask = nil
        diagnostics.released(report)
        // Nothing more can leave the fallback in this session: give the inspection up (a run sets a new one).
        if report.failure == nil, report.kept == 0, report.waitingForExport == 0 { releaser = nil }
        if releaseRequested { requestRelease() }
    }

    private func gateForRun() -> ArchiveImportGate {
        refreshGate()
        return availability == .on ? .open : .blocked
    }

    private func ran(_ report: FallbackTakeoverReport) {
        task = nil
        if let next = releaserAfterRun?(report) { releaser = next }
        defer { requestRelease() }
        let result: Result.End
        switch report.end {
        case .blocked:
            // Nothing was written: back to the offer, whose availability now gives the reason.
            refreshGate()
            if let found {
                phase = .offer(Offer(count: found.offered, inTrash: found.inTrash))
            } else {
                phase = .hidden
            }
            return
        case .finished: result = .finished
        case .cancelled: result = .cancelled
        case .failed: result = .failed
        case .noRoom: result = .noRoom
        }
        found = nil
        phase = .ended(
            Result(
                end: result, imported: report.imported, inTrash: report.inTrash, forked: report.forked,
                notTakenOver: report.notTakenOver))
    }
}

extension FallbackTakeoverModel {
    /// The app's model: the real inspection and take-over of the launch's fallback file, with one record owner for the
    /// session (plan rev 4, N4): `FallbackArchive.makeRecordStore` is called here, once, and the owner goes to every
    /// inspection and take-over of this model.
    ///
    /// The release (part 3): `archive` is the gate's archive (local, or the syncing archive with its store identifier);
    /// on a syncing archive the model observes the export events for the record owner from now on. With
    /// `allowsRelease` `false` (the UI-test fixture's launch) the model asks for no pass, and Core's pass refuses.
    static func live(
        fallbackURL: URL, primary: ModelContainer, deviceID: String, inputs: Inputs, allowsRelease: Bool,
        archive: FallbackReleaseGate.Archive = .local, account: @escaping @Sendable () async -> String? = { nil },
        hooks: FallbackArchive.Hooks = FallbackArchive.Hooks(), center: NotificationCenter = .default
    ) -> FallbackTakeoverModel {
        let record = FallbackArchive.makeRecordStore(fallbackURL: fallbackURL)
        let diagnostics = Diagnostics()
        let release = Release(archive: archive, allowsRelease: allowsRelease, account: account)
        let inspect: Inspect = {
            let inspection = await FallbackArchive.inspect(fallbackURL: fallbackURL, primary: primary, record: record)
            diagnostics.inspected(inspection)
            return found(inspection, primary: primary, deviceID: deviceID, hooks: hooks, release: release)
        }
        let model = FallbackTakeoverModel(
            inspect: inspect, inputs: inputs, allowsRelease: allowsRelease, diagnostics: diagnostics)
        model.releaserAfterRun = { report in
            guard let inspection = report.inspection else { return nil }
            diagnostics.inspected(inspection)
            guard let holding = inspection.holding else { return nil }
            return releaser(holding, primary: primary, release: release)
        }
        if case .cloudKit(let store) = archive {
            let exports = record.exports
            diagnostics.countExports { exports.succeededExports(of: store) }
            // On the posting thread, so the order of the log is the order of the notifications (plan §2, B4).
            model.exportObservation = CloudSyncEvents.observe(center: center) { [weak model] event in
                exports.observe(event)
                guard event.kind == .exporting, event.ended != nil, event.succeeded, event.storeIdentifier == store
                else { return }
                Task { @MainActor in model?.exportEnded() }
            }
        }
        return model
    }

    /// What the bar offers for `inspection`: `nil` for no fallback and for one that cannot be read (Q1). With
    /// `release`, the inspection also releases (part 3).
    nonisolated static func found(
        _ inspection: FallbackArchive.Inspection, primary: ModelContainer, deviceID: String,
        hooks: FallbackArchive.Hooks, release: Release? = nil
    ) -> Found? {
        guard let holding = inspection.holding else { return nil }
        let counts = holding.counts
        return Found(
            offered: counts.offered, inTrash: counts.inTrash, recordStatus: holding.recordStatus,
            pending: counts.pending, changed: counts.changed,
            releaser: release.map { releaser(holding, primary: primary, release: $0) }
        ) { gate, progress in
            await FallbackArchive.takeOver(
                holding, into: primary, deviceID: deviceID, gate: gate, progress: progress, hooks: hooks)
        }
    }

    /// One release pass over `holding`.
    nonisolated static func releaser(
        _ holding: FallbackArchive.Holding, primary: ModelContainer, release: Release
    ) -> Releaser {
        Releaser {
            await FallbackArchive.release(
                holding, from: primary, archive: release.archive, allowsRelease: release.allowsRelease,
                account: await release.account())
        }
    }
}

/// Which launches get a take-over model (plan §1, B3): the one rule, kept out of `DokumentumApp.init` so tests reach it.
enum FallbackTakeoverLaunch {
    enum Kind: Equatable {
        /// A normal launch: the real fallback, and (part 3) its release.
        case live
        /// `-UITestLocalStore <name>` with `-UITestFallbackArchive <mode>` (Debug builds): the fixture's fallback in
        /// that launch's temporary folder; never released.
        case uiTestFixture

        var allowsRelease: Bool { self == .live }
    }

    /// The kind of take-over model for this launch, or `nil` for none. A model exists only when all hold:
    /// - the launch was not refused and its choice is on disk, with the launch's own fallback file;
    /// - the store that opened is `.cloudKit` for the choice `.cloudKit`, or `.local` for the choice `.local`: not the
    ///   fallback itself, not a CloudKit choice that opened locally, not in memory;
    /// - the fallback file is not the store's own file (compared standardized, with symbolic links resolved);
    /// - not a test run, and no `-UITest*` argument, in any build, except the Debug fixture's pair of arguments.
    static func kind(
        launchStore: LaunchStore, fallbackURL: URL?, storeURL: URL?, arguments: [String], isRunningTests: Bool
    ) -> Kind? {
        guard !isRunningTests, launchStore.allowsExternalWork, launchStore.choice.isOnDisk,
            let fallbackURL
        else { return nil }
        switch (launchStore.choice, launchStore.opened) {
        case (.cloudKit, .cloudKit), (.local, .local): break
        default: return nil
        }
        if let storeURL, sameFile(storeURL, fallbackURL) { return nil }
        if arguments.contains(where: { $0.hasPrefix(TrashPurgeMode.uiTestArgumentPrefix) }) {
            #if DEBUG
                return UITestFallbackArchive.mode(arguments: arguments) != nil ? .uiTestFixture : nil
            #else
                return nil
            #endif
        }
        return .live
    }

    static func sameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.resolvingSymlinksInPath() == rhs.standardizedFileURL.resolvingSymlinksInPath()
    }
}
