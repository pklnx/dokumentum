import DokumentumCore
import DokumentumKit
import SwiftUI

/// One list row (PQ4): the title, or "Untitled document", with a filled star after it for a favorite (pklnx/dokumentum-legacy#14, part 3;
/// decorative); the document date, then the archive serial number ("ASN 42", Q4); correspondent and type;
/// the tag names; in the trash, since when and the days left (pklnx/dokumentum-legacy#16, part 2); the first page's thumbnail at the leading edge (pklnx/dokumentum-legacy#6, P1), decorative.
/// In the Deadlines list (pklnx/dokumentum-legacy#12, part 2a) also the deadline: its day, label and status, overdue with a warning symbol and
/// the word "Overdue", never by colour alone. VoiceOver reads it as one sentence, without the thumbnail.
struct DocumentRow: View {
    let document: LibraryDocument
    /// The display paths of the document's tags, sorted.
    let tagPaths: [String]
    /// The deadline's status today, for its line; `nil` shows no deadline line (every list but Deadlines).
    var deadlineStatus: DeadlineStatus?
    /// A trashed document's days until it leaves the Trash (`LibraryModel.daysLeft(of:)`), `nil` for every other row.
    var daysLeft: Int?

    private var title: String {
        displayTitle(document.title, fallback: String(localized: "Untitled document"))
    }

    private var metadata: String {
        [document.correspondent?.name, document.documentType?.name]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RowThumbnail(instanceID: document.instanceID)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: title)
                        .font(.headline)
                        .lineLimit(2)
                    if document.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    // Neither the date nor the number wraps; the names give way first (pklnx/dokumentum-legacy#14, part 3).
                    Text(document.documentDate, format: .dateTime.day().month().year())
                        .fixedSize()
                    if let serialNumber = document.serialNumber {
                        Text(verbatim: LibraryModel.serialNumberLabel(serialNumber))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if !metadata.isEmpty {
                        Text(verbatim: metadata)
                            .lineLimit(1)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                if let deadline = document.deadline, let deadlineStatus {
                    deadlineLine(deadline, status: deadlineStatus)
                }
                if !tagPaths.isEmpty {
                    Label {
                        Text(verbatim: tagPaths.joined(separator: ", "))
                            .lineLimit(1)
                    } icon: {
                        Image(systemName: "tag")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if let trashedSince {
                    Label {
                        trashLine(since: trashedSince)
                    } icon: {
                        Image(systemName: "trash")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }

    /// "Due 16 Nov 2026 · Pay · Overdue": the symbol is a warning triangle when overdue, red, and the line's text is
    /// primary then; the word says it either way.
    private func deadlineLine(_ deadline: DocumentDeadline, status: DeadlineStatus) -> some View {
        Label {
            Text(verbatim: DeadlineText.line(deadline, status: status))
        } icon: {
            Image(systemName: DeadlineText.symbol(status))
                .foregroundStyle(status.isOverdue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        }
        .font(.subheadline.weight(status.isOverdue ? .semibold : .regular))
        .foregroundStyle(status.isOverdue ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
    }

    private var accessibilityLabel: String {
        var label = document.accessibilityLabel(
            displayTitle: title, tagPaths: tagPaths, strings: Self.accessibilityStrings)
        if let deadline = document.deadline, let deadlineStatus {
            label += ", " + DeadlineText.spoken(deadline, status: deadlineStatus)
        }
        guard let trashedSince else { return label }
        label += ", \(String(localized: trashedSince))"
        return daysLeft.map { "\(label), \(Self.daysLeftText($0))" } ?? label
    }

    /// "In the Trash since 7 Nov 2026 · 12 days left".
    private func trashLine(since: LocalizedStringResource) -> Text {
        guard let daysLeft else { return Text(since) }
        return Text(verbatim: "\(String(localized: since)) · \(Self.daysLeftText(daysLeft))")
    }

    /// "12 days left", "1 day left" (a plural, pklnx/dokumentum-legacy#16, part 2).
    static func daysLeftText(_ days: Int) -> String {
        String(localized: "\(days) days left")
    }

    /// "In the Trash since 7 Nov 2026" for a trashed document (plan of pklnx/dokumentum-legacy#3, part 4).
    private var trashedSince: LocalizedStringResource? {
        document.deletedAt.map { "In the Trash since \($0.formatted(date: .abbreviated, time: .omitted))" }
    }

    /// The words of the VoiceOver label, localized here: Kit emits no strings.
    static var accessibilityStrings: LibraryDocument.AccessibilityStrings {
        LibraryDocument.AccessibilityStrings(
            date: { $0.formatted(date: .long, time: .omitted) },
            tags: { paths in
                let list = paths.formatted(.list(type: .and))
                return String(localized: "tags: \(list)")
            },
            inInbox: String(localized: "in inbox"), favorite: String(localized: "favorite"),
            serialNumber: { LibraryModel.serialNumberLabel($0) })
    }
}
