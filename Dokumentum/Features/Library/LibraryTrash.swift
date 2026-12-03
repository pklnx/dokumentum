import DokumentumCore
import DokumentumKit
import Foundation
import Observation

/// A library source whose documents can go into the trash (plan of pklnx/dokumentum-legacy#3, part 4). Separate from `LibrarySource`
/// so the trash and the editing of part 3 stay out of each other's lines; `nil` for a source that cannot write.
protocol DocumentTrashSource {
    /// The trash, whose restore checks `retention` at `moment` (pklnx/dokumentum-legacy#16, part 1a): the library's own rule and moment.
    @MainActor func documentTrash(
        retention: TrashRetention, moment: @escaping @MainActor () -> TrashRetention.Moment
    ) -> DocumentTrash?
}

/// The trash works in the main context, which the library reads; its saves fire `changes`.
extension StoreLibrarySource: DocumentTrashSource {
    @MainActor func documentTrash(
        retention: TrashRetention, moment: @escaping @MainActor () -> TrashRetention.Moment
    ) -> DocumentTrash? {
        DocumentTrash(context: container.mainContext, retention: retention, moment: moment)
    }
}

/// The window's trash actions (plan of pklnx/dokumentum-legacy#3, part 4): move the open document to the trash, restore it, and empty
/// the trash after a confirmation that names how many documents it deletes (PQ8, PQ9).
///
/// Moving needs no confirmation: it can be undone with Restore. Emptying asks first, and deletes only the
/// documents the confirmation counted (`DocumentTrash.emptyTrash(confirmed:)`). After each change the library
/// is read again at once; a document that leaves the shown list is deselected by `LibraryModel`, so on the
/// iPhone the stack goes back to the list.
///
/// The restore reads the Trash's retention at the library's moment (`LibraryModel.retentionMoment()`, pklnx/dokumentum-legacy#16, part 1a),
/// so a document the library still lists after its expiry (the day changed while it was shown) is refused, and the
/// library is read again: the row leaves, with no alert (Q2).
///
/// **The undo notice** (pklnx/dokumentum-legacy#16, part 2; Q3, Q4; N5): every move through `moveToTrash` shows a notice for the latest move
/// (`undoNotice`), whose Undo restores that document through `DocumentTrash.restore`. It ends after its time (8 s), with
/// Undo, its close button, Esc, another sidebar selection, the next move or Empty Trash. Its timer is held while it has
/// the focus or the pointer is over it, and while VoiceOver or Switch Control runs (`TrashUndoNoticeHold`).
@MainActor @Observable
final class LibraryTrash {
    let model: LibraryModel
    @ObservationIgnored private let trash: DocumentTrash?

    /// The trashed documents the Empty Trash confirmation counts; `nil` while it is not shown.
    private(set) var pendingEmptyTrash: Set<UUID>?

    /// The latest move's notice, while it shows: `nil` once it ended. Another sidebar selection ends it
    /// (`LibraryModel.selectionDidChange`), so it never comes back when the list does.
    private(set) var undoNotice: TrashUndoNotice?
    /// What holds the notice's timer now.
    private(set) var undoNoticeHolds: Set<TrashUndoNoticeHold> = []
    @ObservationIgnored private let timing: TrashUndoNoticeTiming
    /// The running timer of the notice, `nil` while held or without a time; tests await its `value`.
    @ObservationIgnored private(set) var undoNoticeTimer: Task<Void, Never>?
    /// The notice's pending announcement; tests await its `value`.
    @ObservationIgnored private(set) var undoNoticeAnnouncement: Task<Void, Never>?

    /// Reports a failed move, restore or Empty Trash at error level; tests count the calls.
    @ObservationIgnored private let logError: @MainActor (Failure, any Error) -> Void

    /// What failed, for the error log.
    enum Failure: Equatable {
        case move
        case restore
        case emptyTrash
    }

    /// - Parameters:
    ///   - timing: the notice's time, sleep and announcement (`TrashUndoNoticeTiming.launch()`); tests inject their own.
    ///   - logError: logs a failure to `Log.store` at error level; tests inject their own.
    init(
        model: LibraryModel, timing: TrashUndoNoticeTiming = .launch(),
        logError: @escaping @MainActor (Failure, any Error) -> Void = LibraryTrash.logToStore
    ) {
        self.model = model
        self.timing = timing
        self.logError = logError
        trash = (model.source as? any DocumentTrashSource)?.documentTrash(
            retention: model.retention, moment: { model.retentionMoment() })
        // Another sidebar selection ends the notice here, whether or not the list view is on screen (review of pklnx/dokumentum-legacy#241).
        model.selectionDidChange = { [weak self] in self?.closeUndoNotice() }
    }

    /// The error log of a failure: the error's domain and code only.
    static func logToStore(_ failure: Failure, _ error: any Error) {
        switch failure {
        case .move:
            Log.store.error("Could not move a document to the trash: \(Log.code(of: error), privacy: .public)")
        case .restore:
            Log.store.error("Could not restore a document: \(Log.code(of: error), privacy: .public)")
        case .emptyTrash:
            Log.store.error("Could not empty the trash: \(Log.code(of: error), privacy: .public)")
        }
    }

    /// Whether the source can write: the store can; the fixtures of unit tests cannot.
    var isAvailable: Bool { trash != nil }

    /// The open document's row, while it is in the shown list.
    var openDocument: LibraryDocument? {
        model.selectedDocumentID.flatMap { id in model.documents.first { $0.instanceID == id } }
    }

    /// The number of documents in the trash.
    var trashCount: Int { model.counts.trash }

    // MARK: Move and restore

    /// Moves the document to the trash and shows the undo notice for it, in place of an earlier one (Q4). Every entry
    /// comes here: the row's context menu, swipe and accessibility action, the iPhone's detail menu and the Mac's
    /// Edit › Move to Trash (⌘⌫).
    func moveToTrash(_ instanceID: UUID) {
        guard let trash else { return }
        let title = model.snapshot.documents.first { $0.instanceID == instanceID }
            .map { displayTitle($0.title, fallback: String(localized: "Untitled document")) }
        let wasOpen = model.selectedDocumentID == instanceID
        do {
            if try !trash.moveToTrash([instanceID]).isEmpty {
                model.reload()
                showUndoNotice(
                    TrashUndoNotice(
                        id: UUID(), instanceID: instanceID, title: title ?? String(localized: "Untitled document"),
                        closedDetail: wasOpen))
            }
        } catch {
            logError(.move, error)
        }
    }

    /// Restores the document. When nothing was restored (it expired while shown, or is gone or restored elsewhere),
    /// the library is read again too, so the stale row leaves; `DocumentTrash` logs a refusal as a count.
    func restore(_ instanceID: UUID) {
        guard let trash else { return }
        do {
            _ = try trash.restore([instanceID])
            model.reload()
        } catch {
            logError(.restore, error)
        }
    }

    // MARK: The undo notice (pklnx/dokumentum-legacy#16, part 2)

    /// Restores the notice's document and ends the notice; the selection stays. A document that is gone (Empty Trash
    /// on the other device, the purge), restored elsewhere or past its expiry is not restored: `restore` reads the
    /// library again and the notice just ends. Within the 8 seconds a document cannot expire; one moved again after a
    /// restore on the other device keeps its new `deletedAt`.
    func undo() {
        guard let notice = undoNotice else { return }
        closeUndoNotice()
        restore(notice.instanceID)
    }

    /// Ends the notice: its close button, Esc, another sidebar selection. The bar leaves the screen, so its focus and
    /// hover holds end with it.
    func closeUndoNotice() {
        guard undoNotice != nil else { return }
        undoNoticeHolds.subtract([.focus, .hover])
        endUndoNotice()
    }

    /// Ends the notice, its timer and its announcement; the holds stay.
    private func endUndoNotice() {
        undoNotice = nil
        undoNoticeTimer?.cancel()
        undoNoticeTimer = nil
        undoNoticeAnnouncement?.cancel()
        undoNoticeAnnouncement = nil
    }

    /// Starts or ends a hold of the notice's timer. When the last hold ends, the notice gets its full time again.
    func setUndoNoticeHold(_ hold: TrashUndoNoticeHold, _ isActive: Bool) {
        let before = undoNoticeHolds
        if isActive { undoNoticeHolds.insert(hold) } else { undoNoticeHolds.remove(hold) }
        guard before.isEmpty != undoNoticeHolds.isEmpty else { return }
        restartUndoNoticeTimer()
    }

    /// A new move replaces the notice. The bar stays on screen, so a focus or hover hold on it stays too (review of
    /// pklnx/dokumentum-legacy#241): its `.onHover` and focus change do not fire again for the new notice.
    /// Without a notice on screen there is no bar, so a focus or hover hold left from an earlier one is stale and ends
    /// (delta review of pklnx/dokumentum-legacy#241).
    private func showUndoNotice(_ notice: TrashUndoNotice) {
        if undoNotice == nil { undoNoticeHolds.subtract([.focus, .hover]) }
        endUndoNotice()
        undoNotice = notice
        restartUndoNoticeTimer()
        let timing = timing
        let afterPop = notice.closedDetail
        undoNoticeAnnouncement = Task { [weak self] in
            if afterPop {
                do { try await timing.afterPop() } catch { return }
            }
            guard let self, self.undoNotice?.id == notice.id else { return }
            timing.announce(notice.announcement)
        }
    }

    /// The timer runs while there is a notice with a time and nothing holds it; it ends that notice only.
    private func restartUndoNoticeTimer() {
        undoNoticeTimer?.cancel()
        undoNoticeTimer = nil
        guard let notice = undoNotice, let duration = timing.duration, undoNoticeHolds.isEmpty else { return }
        let sleep = timing.sleep
        undoNoticeTimer = Task { [weak self] in
            do { try await sleep(duration) } catch { return }
            // A hold that began after the sleep returned but before this job ran cancelled the task (review of pklnx/dokumentum-legacy#241).
            guard !Task.isCancelled, let self, self.undoNotice?.id == notice.id, self.undoNoticeHolds.isEmpty
            else { return }
            self.closeUndoNotice()
        }
    }

    // MARK: Empty Trash

    /// Shows the confirmation for the documents in the trash now. Nothing in the trash: nothing to ask.
    func requestEmptyTrash() {
        guard isAvailable else { return }
        let trashed = Set(model.snapshot.documents.filter(\.isTrashed).map(\.instanceID))
        pendingEmptyTrash = trashed.isEmpty ? nil : trashed
    }

    /// Whether the confirmation is shown; setting `false` cancels it.
    var isConfirmingEmptyTrash: Bool {
        get { pendingEmptyTrash != nil }
        set { if !newValue { pendingEmptyTrash = nil } }
    }

    /// Deletes the documents the confirmation counted, as far as they are still in the trash.
    func confirmEmptyTrash() {
        guard let confirmed = pendingEmptyTrash else { return }
        pendingEmptyTrash = nil
        // Empty Trash cannot be undone, and the notice's document may be gone with it.
        closeUndoNotice()
        guard let trash else { return }
        do {
            let deleted = try trash.emptyTrash(confirmed: confirmed)
            Log.store.notice("Emptied the trash: \(deleted.count, privacy: .public) documents deleted")
            if !deleted.isEmpty { model.reload() }
        } catch {
            logError(.emptyTrash, error)
        }
    }
}
