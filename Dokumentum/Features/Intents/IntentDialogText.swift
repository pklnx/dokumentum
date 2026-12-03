import DokumentumCore
import Foundation

/// The dialogs of the App Intents (pklnx/dokumentum-legacy#13, part 3; plan §6, review N6): a pure function from the outcome, the title and
/// the counts to the text. An `IntentDialog` has no public accessor for its text, so the words are tested here, and
/// `perform()` is tested by its value and the store.
enum IntentDialogText {
    /// What Add File did with the file.
    enum AddFile: Equatable {
        /// A new Inbox document with this title as stored (it can be empty).
        case added(title: String)
        /// The archive already has these bytes in a document that is not in the trash: that document is returned.
        case duplicate(title: String)
        /// The archive has these bytes in a document in the trash: no document is returned (N6).
        case duplicateInTrash(title: String)
    }

    /// Find Documents returns at most this many documents, in list order (Q3).
    static let findLimit = 50

    static func addFile(_ outcome: AddFile, locale: Locale = .current) -> String {
        switch outcome {
        case .added(let title):
            let title = shown(title, locale: locale)
            return text(
                LocalizedStringResource(
                    "Added “\(title)” to the Inbox.", comment: "Shortcuts, Add File: the file is a new document."),
                locale)
        case .duplicate(let title):
            let title = shown(title, locale: locale)
            return text(
                LocalizedStringResource(
                    "“\(title)” is already in the archive.",
                    comment:
                        "Shortcuts, Add File: the archive already has this file; the existing document is returned."),
                locale)
        case .duplicateInTrash(let title):
            let title = shown(title, locale: locale)
            return text(
                LocalizedStringResource(
                    "“\(title)” is already in the archive, in the Trash.",
                    comment:
                        "Shortcuts, Add File: the archive has this file in a document in the trash; nothing is returned."
                ),
                locale)
        }
    }

    /// "Found N documents." with N the count of **all** matches; over `findLimit` "Showing the first 50." follows,
    /// because only that many are returned (N6). None: "No documents found."
    static func found(_ total: Int, locale: Locale = .current) -> String {
        guard total > 0 else {
            return text(
                LocalizedStringResource(
                    "No documents found.", comment: "Shortcuts, Find Documents: nothing matches the search text."),
                locale)
        }
        let found = text(
            LocalizedStringResource(
                "Found \(total) documents.",
                comment: "Shortcuts, Find Documents: how many documents match, all of them."),
            locale)
        guard total > findLimit else { return found }
        let first = text(
            LocalizedStringResource(
                "Showing the first 50.",
                comment: "Shortcuts, Find Documents: after the count, when more documents match than are returned."),
            locale)
        return found + " " + first
    }

    /// The title as the rows show it: "Untitled document" for an empty one.
    private static func shown(_ title: String, locale: Locale) -> String {
        displayTitle(
            title,
            fallback: text(
                LocalizedStringResource("Untitled document", comment: "A document's title when it has none."), locale))
    }

    private static func text(_ resource: LocalizedStringResource, _ locale: Locale) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }
}
