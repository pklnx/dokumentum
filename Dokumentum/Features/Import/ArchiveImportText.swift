import DokumentumCore
import DokumentumKit
import Foundation

/// The texts of the backup import (pklnx/dokumentum-legacy#268, part 2; plan P7): the Mac's File menu item, its folder panel and sheet, the
/// iPhone's row in the settings' "Backup" section, the summary the user confirms, the result with its lists, the
/// refusals, the gate's text, and the system's progress of the iPhone's continued processing.
enum ArchiveImportText {
    /// The Mac's File menu item.
    static let menuItem: LocalizedStringResource = "Import Archive…"
    /// The iPhone's settings button and the Mac sheet's title.
    static let title: LocalizedStringResource = "Import Archive"
    /// What the import does, below the iPhone's section, after the export's text.
    static let about: LocalizedStringResource =
        "“Import Archive” adds what is in an exported folder and not yet in your archive. Nothing in your archive is changed or deleted."
    /// The folder panel's message and its button (the Mac; the iPhone's picker shows neither).
    static let panelMessage: LocalizedStringResource = "Choose an archive folder that Dokumentum exported."
    static let panelConfirmation: LocalizedStringResource = "Import"
    /// The summary's button that starts the import.
    static let confirm: LocalizedStringResource = "Import"

    // MARK: - Progress

    /// While the folder is checked; the bar shows the documents checked of all.
    static let checking: LocalizedStringResource = "Checking archive…"
    /// Before the first document of the import (the tags, correspondents and document types are written then).
    static let preparing: LocalizedStringResource = "Preparing import…"

    /// The import's progress line: documents handled of all.
    static func importing(_ progress: ArchiveImportProgress?) -> LocalizedStringResource {
        guard let progress, progress.total > 0 else { return preparing }
        return "Importing \(progress.done) of \(progress.total)"
    }

    // MARK: - The summary

    /// The heading of the summary's counts.
    static let summaryHeading: LocalizedStringResource = "Documents in this folder"

    /// One line per count, a line with 0 left out (plan review 3 of Revision 2).
    static func summary(_ summary: ArchiveImportSummary) -> [LocalizedStringResource] {
        var lines: [LocalizedStringResource] = []
        if summary.new > 0 { lines.append("\(summary.new) new") }
        if !summary.present.isEmpty { lines.append("\(summary.present.count) already in your archive") }
        if !summary.presentInTrash.isEmpty { lines.append("\(summary.presentInTrash.count) in the Trash here") }
        if !summary.damaged.isEmpty { lines.append("\(summary.damaged.count) damaged") }
        if !summary.conflicts.isEmpty { lines.append("\(summary.conflicts.count) with a conflict") }
        if !summary.duplicates.isEmpty { lines.append("\(summary.duplicates.count) more than once in the folder") }
        if lines.isEmpty { lines.append(noDocuments) }
        return lines
    }

    /// The summary of a folder without a document.
    static let noDocuments: LocalizedStringResource = "No documents"

    /// A folder that is an export but inconsistent in itself (maintainer decision 1 of 2026-11-17): the manifest's
    /// counts do not match the folder, or an identity occurs twice. Shown before the user confirms.
    static let inconsistent: LocalizedStringResource =
        "This archive folder is not as Dokumentum exported it: something is missing or was added. Everything that passes the check is imported."

    /// References of the folder's records that the folder cannot resolve.
    static func unresolved(_ count: Int) -> LocalizedStringResource {
        "In \(count) places a tag, correspondent or document type is missing in this folder. The rest is imported all the same."
    }

    /// On a store that syncs: what an import means for iCloud, and the residual of the gate.
    static let usesICloud: LocalizedStringResource =
        "Imported documents sync to iCloud and use storage there."
    static let oneDeviceOnly: LocalizedStringResource =
        "Import this folder on only one of your devices. iCloud brings the documents to the others."
    /// The gate (P8): the import is blocked until a CloudKit import succeeded in this session.
    static let blocked: LocalizedStringResource =
        "Wait until iCloud has finished syncing. Then you can import."

    // MARK: - The result

    /// The result's sentences, from the import's report.
    static func result(_ report: ArchiveImportReport) -> [LocalizedStringResource] {
        var lines: [LocalizedStringResource] = ["\(report.imported) documents imported."]
        if report.droppedReferences > 0 {
            lines.append(
                "\(report.droppedReferences) assignments were left out because their tag, correspondent or document type was deleted during the import."
            )
        }
        return lines
    }

    /// The headings of the lists, each with its count.
    static func present(_ count: Int) -> LocalizedStringResource { "Already in your archive (\(count))" }
    static func presentInTrash(_ count: Int) -> LocalizedStringResource {
        "In the Trash here, not imported (\(count))"
    }
    static func damaged(_ count: Int) -> LocalizedStringResource { "Damaged, not imported (\(count))" }
    static func conflicts(_ count: Int) -> LocalizedStringResource {
        "Not imported because of a conflict (\(count))"
    }
    static func duplicates(_ count: Int) -> LocalizedStringResource {
        "More than once in the folder, imported once (\(count))"
    }
    static func withoutPDF(_ count: Int) -> LocalizedStringResource { "Imported without PDF (\(count))" }
    static func waitingWithoutText(_ count: Int) -> LocalizedStringResource {
        "Imported without text; processing waits for it (\(count))"
    }
    static func used(_ kind: MetadataKind, _ count: Int) -> LocalizedStringResource {
        switch kind {
        case .tag: "Existing tags used (\(count))"
        case .correspondent: "Existing correspondents used (\(count))"
        case .documentType: "Existing document types used (\(count))"
        }
    }
    /// Below the used records: what was not taken over from the archive.
    static let usedNote: LocalizedStringResource =
        "They keep their colour and matching rules; those in the archive were not imported."
    /// Views whose filter this build cannot read, an empty filter among them (maintainer decision 2 of 2026-11-17).
    static func views(_ count: Int) -> LocalizedStringResource {
        "Saved views imported unchanged that may not show what you expect (\(count))"
    }

    /// Why a document of the archive is damaged.
    static func reason(_ damage: ArchiveIntegrity.Damage) -> LocalizedStringResource {
        switch damage {
        case .missingPDF: "The PDF is missing"
        case .undescribedPDF: "The PDF cannot be checked"
        case .unreadablePDF: "The PDF could not be read"
        case .byteCount: "The PDF has the wrong size"
        case .checksum: "The PDF was changed or is damaged"
        case .unreadableText: "The text could not be read"
        }
    }

    // MARK: - Other ends

    /// Cancelled by the user: what was imported stays.
    static func cancelled(imported: Int) -> LocalizedStringResource {
        guard imported > 0 else { return "The import was cancelled. No documents were imported." }
        return
            "The import was cancelled. \(imported) documents were imported and stay; import the folder again to continue."
    }

    /// The system ended the iPhone's continued processing before the import was done.
    static func stoppedInBackground(imported: Int) -> LocalizedStringResource {
        guard imported > 0 else {
            return
                "iOS stopped the import in the background. No documents were imported. Import the folder again and keep Dokumentum open until it is done."
        }
        return
            "iOS stopped the import in the background. \(imported) documents were imported and stay; import the folder again and keep Dokumentum open until it is done."
    }

    /// A group's save had no room on the device (#61, N3): what was imported stays.
    static func noRoom(imported: Int) -> LocalizedStringResource {
        guard imported > 0 else {
            return
                "The import stopped: there is not enough free storage on this device. No documents were imported. Free up storage, then import the folder again."
        }
        return
            "The import stopped: there is not enough free storage on this device. \(imported) documents were imported and stay; free up storage, then import the folder again to continue."
    }

    /// The first line of a failure; what stays and the system's description or the error's code follow it.
    static let failed: LocalizedStringResource = "The archive could not be imported."
    static func stays(imported: Int) -> LocalizedStringResource {
        "\(imported) documents were imported and stay; import the folder again to continue."
    }

    /// Why a folder is not imported at all, each with a text of its own.
    static func refusal(_ refusal: ArchiveIntegrity.Refusal) -> [LocalizedStringResource] {
        switch refusal {
        case .notAnArchive:
            [
                "This folder is not a Dokumentum archive.",
                "Choose the folder named “Dokumentum Archive …”, not a folder inside it.",
            ]
        case .incomplete:
            ["This export is incomplete. Export again and import that folder."]
        case .newerVersion:
            ["This archive was made by a newer version of Dokumentum. Update the app first."]
        case .unreadable(let path):
            ["This archive cannot be read: the file “\(path)” is damaged."]
        }
    }

    // MARK: - Continued processing

    /// The system's progress of the iPhone's continued processing: "Importing archive", "3 of 12 documents".
    @MainActor static func backgroundTexts(_ progress: ArchiveImportProgress?) -> (title: String, subtitle: String) {
        let title = String(localized: "Importing archive")
        guard let progress, progress.total > 0 else { return (title, String(localized: preparing)) }
        return (title, BackgroundProcessing.texts(completed: progress.done, total: progress.total).subtitle)
    }
}
