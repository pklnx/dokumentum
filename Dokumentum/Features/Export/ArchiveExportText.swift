import DokumentumCore
import DokumentumKit
import Foundation

/// The texts of the backup export (pklnx/dokumentum-legacy#17, part 2; plan §4): the Mac's File menu item, its folder panel and sheet, its
/// note for a second window, the iPhone's settings section, the result, the errors, and the system's progress of the
/// iPhone's continued processing.
enum ArchiveExportText {
    /// The Mac's File menu item.
    static let menuItem: LocalizedStringResource = "Export Archive…"
    /// The iPhone's settings button and the Mac sheet's title.
    static let title: LocalizedStringResource = "Export Archive"
    /// The iPhone's settings section.
    static let section: LocalizedStringResource = "Backup"
    /// What the export does, below the iPhone's section.
    static let about: LocalizedStringResource =
        "Exports every document with its PDF, details and text, the Trash, and the tags, correspondents, document types and saved views to a location you choose, for example iCloud Drive. The archive can be read without the app."
    /// The folder panel's message and its button (the Mac; the iPhone's picker shows neither).
    static let panelMessage: LocalizedStringResource =
        "Choose where to save the archive."
    static let panelConfirmation: LocalizedStringResource = "Export"
    /// The Mac's "Show in Finder" after an export.
    static let showInFinder: LocalizedStringResource = "Show in Finder"
    /// The note in the sheet of a Mac window that did not start the running export (pklnx/dokumentum-legacy#280).
    static let alreadyRunning: LocalizedStringResource = "An export is already running."

    /// The progress line: before the first document, then documents handled of all.
    static func progress(_ progress: ArchiveExportProgress?) -> LocalizedStringResource {
        guard let progress, progress.total > 0 else { return preparing }
        return "Exporting documents… \(progress.done) of \(progress.total)"
    }

    static let preparing: LocalizedStringResource = "Preparing export…"

    /// The result's sentences, from the export's report.
    static func result(_ report: ArchiveExportReport) -> [LocalizedStringResource] {
        var lines: [LocalizedStringResource] = [
            "Exported to “\(report.folder.lastPathComponent)”.",
            "\(report.documents + report.trashed) documents exported.",
        ]
        if report.trashed > 0 {
            lines.append("Including \(report.trashed) from the Trash.")
        }
        if report.gone > 0 {
            lines.append("\(report.gone) documents were deleted during the export and are not in it.")
        }
        return lines
    }

    /// The headings of the two lists of the result (plan review N1 of Revision 2: kept apart).
    static func withoutPDF(_ count: Int) -> LocalizedStringResource { "Without PDF (\(count))" }
    static func withoutText(_ count: Int) -> LocalizedStringResource { "Without text (\(count))" }

    /// Why a document is in the archive without its PDF.
    static func reason(_ reason: ArchiveExportReport.MissingReason) -> LocalizedStringResource {
        switch reason {
        case .noData: "Not downloaded to this device yet"
        case .noRecord: "No PDF stored"
        }
    }

    static let cancelled: LocalizedStringResource = "The export was cancelled."
    /// The system ended the iPhone's continued processing before the export was done.
    static let stoppedInBackground: LocalizedStringResource =
        "iOS stopped the export in the background. Export again and keep Dokumentum open until it is done."
    /// The first line of a failure; the system's description of the error follows it.
    static let failed: LocalizedStringResource = "The archive could not be exported."

    /// The sentences of an end line as one text for VoiceOver: joined with a space, as they stand on the screen (pklnx/dokumentum-legacy#280).
    static func spoken(_ sentences: [String]) -> String {
        sentences.joined(separator: " ")
    }

    /// The system's description of a failed export, for the failure's second line. When the folder the user chose does
    /// not exist, the exporter fails to create its own `<name>.partial` directly in it, and the system's text would name
    /// that internal folder; this names the chosen folder instead, in the system's wording and language (pklnx/dokumentum-legacy#280). Any
    /// other error keeps its own description, a `.partial` elsewhere included.
    static func failureDescription(of error: any Error, in folder: URL) -> String {
        guard let cocoa = error as? CocoaError, cocoa.code == .fileNoSuchFile || cocoa.code == .fileReadNoSuchFile,
            let url = cocoa.url ?? cocoa.filePath.map({ URL(filePath: $0) }),
            url.lastPathComponent.hasSuffix(ArchiveFormat.partialSuffix),
            components(of: url.deletingLastPathComponent()) == components(of: folder)
        else { return error.localizedDescription }
        return CocoaError(
            cocoa.code,
            userInfo: [NSURLErrorKey: folder, NSFilePathErrorKey: folder.path(percentEncoded: false)]
        ).localizedDescription
    }

    /// The path's components without the root: a URL with or without a trailing slash gives the same ones.
    private static func components(of url: URL) -> [String] {
        url.standardizedFileURL.pathComponents.filter { $0 != "/" }
    }

    /// The system's progress of the iPhone's continued processing: "Exporting archive", "3 of 12 documents".
    @MainActor static func backgroundTexts(_ progress: ArchiveExportProgress?) -> (title: String, subtitle: String) {
        let title = String(localized: "Exporting archive")
        guard let progress, progress.total > 0 else { return (title, String(localized: preparing)) }
        return (title, BackgroundProcessing.texts(completed: progress.done, total: progress.total).subtitle)
    }
}
