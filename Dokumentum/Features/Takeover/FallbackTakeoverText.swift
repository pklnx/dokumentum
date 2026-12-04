import DokumentumCore
import Foundation

/// The texts of the take-over bar (pklnx/dokumentum-legacy#54 item 11, part 2; plan §3, "Strings"), in English and German with plural forms.
/// The maintainer checks them with the `takeover-*` screenshots before the merge.
enum FallbackTakeoverText {
    // MARK: - The offer

    /// The notice: the documents of the separate archive that are not in the main archive (pending and changed).
    static func notice(_ count: Int) -> LocalizedStringResource {
        "This device has a separate archive with \(count) documents that are not in your main archive."
    }

    /// The second line, for an archive that syncs with iCloud or a local one.
    static func about(syncs: Bool) -> LocalizedStringResource {
        syncs ? aboutSyncing : aboutLocal
    }

    static let aboutSyncing: LocalizedStringResource =
        "Documents you take over are added to your main archive, sync to iCloud and use storage there."
    static let aboutLocal: LocalizedStringResource = "Documents you take over are added to your main archive."

    /// Why "Take Over" is off; `nil` while it is on.
    static func availability(_ availability: FallbackTakeoverModel.Availability) -> LocalizedStringResource? {
        switch availability {
        case .on: nil
        case .waitingForImport: waitingForImport
        case .noAccount: noAccount
        case .unavailable: unavailable
        case .busy: importBusy
        }
    }

    static let waitingForImport: LocalizedStringResource =
        "Wait until iCloud has finished syncing. Then you can take them over."
    static let noAccount: LocalizedStringResource = "Sign in to iCloud to take them over."
    static let unavailable: LocalizedStringResource =
        "iCloud is not available. You can take them over once it is available."

    /// While a backup import or export is busy (maintainer decision of 2026-11-24 on pklnx/dokumentum-legacy#433: this line for both).
    static let importBusy: LocalizedStringResource = "Close the archive import first. Then you can take them over."

    static let takeOver: LocalizedStringResource = "Take Over"

    // MARK: - The run

    static let preparing: LocalizedStringResource = "Preparing to take over…"

    /// The progress line: documents handled of all; "Preparing…" before the first.
    static func progress(_ progress: ArchiveImportProgress?) -> LocalizedStringResource {
        guard let progress, progress.total > 0 else { return preparing }
        return "Taking over \(progress.done) of \(progress.total)"
    }

    static let cancel: LocalizedStringResource = "Cancel"
    static let ok: LocalizedStringResource = "OK"

    // MARK: - The result

    /// The result's sentences, in order: what was taken over (or why nothing was), the Trash, the forks, what stays.
    static func result(_ result: FallbackTakeoverModel.Result) -> [LocalizedStringResource] {
        var lines: [LocalizedStringResource] = []
        let count = result.takenOver
        switch result.end {
        case .finished:
            // A run that took over nothing but left documents says only what stays.
            if count > 0 || result.notTakenOver == 0 { lines.append(finished(count)) }
        case .cancelled:
            lines.append(count == 0 ? cancelledNone : cancelled(count))
        case .failed:
            lines.append(count == 0 ? failedNone : failed(count))
        case .noRoom:
            lines.append(count == 0 ? noRoomNone : noRoom(count))
        }
        if result.inTrash > 0 { lines.append(inTrash(result.inTrash)) }
        if result.forked > 0 { lines.append(forked(result.forked)) }
        if result.notTakenOver > 0 { lines.append(notTakenOver(result.notTakenOver)) }
        return lines
    }

    static func finished(_ count: Int) -> LocalizedStringResource {
        "\(count) documents taken over."
    }

    static func inTrash(_ count: Int) -> LocalizedStringResource {
        "\(count) of them are in the Trash."
    }

    static func forked(_ count: Int) -> LocalizedStringResource {
        "\(count) documents were changed in both archives. Both versions are now in your main archive."
    }

    static func notTakenOver(_ count: Int) -> LocalizedStringResource {
        "\(count) documents could not be taken over and stay in the separate archive."
    }

    static let cancelledNone: LocalizedStringResource = "The takeover was cancelled. No documents were taken over."

    static func cancelled(_ count: Int) -> LocalizedStringResource {
        "The takeover was cancelled. \(count) documents were taken over; the rest stay in the separate archive."
    }

    static let failedNone: LocalizedStringResource =
        "The documents could not be taken over. They stay in the separate archive."

    static func failed(_ count: Int) -> LocalizedStringResource {
        "The takeover stopped because of an error. \(count) documents were taken over; the rest stay in the separate archive."
    }

    /// A group's save had no room on the device (#61, N4).
    static let noRoomNone: LocalizedStringResource =
        "The documents could not be taken over: there is not enough free storage on this device. They stay in the separate archive. Free up storage, then take them over again."

    static func noRoom(_ count: Int) -> LocalizedStringResource {
        "The takeover stopped: there is not enough free storage on this device. \(count) documents were taken over; the rest stay in the separate archive. Free up storage, then take them over again."
    }
}
