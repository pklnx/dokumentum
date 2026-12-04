import DokumentumCore
import DokumentumKit
import SwiftUI
import UniformTypeIdentifiers

/// The progress of the check or the import with its Cancel (both devices): one element that updates.
struct ArchiveImportProgressLine: View {
    let phase: ArchiveImportModel.Phase
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let progress, progress.total > 0 {
                    ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                        Text(text)
                    }
                } else {
                    ProgressView {
                        Text(text)
                    }
                }
            }
            .accessibilityIdentifier(AccessibilityID.archiveImportProgress)
            #if os(iOS)
                Button("Cancel", action: cancel)
                    .accessibilityIdentifier(AccessibilityID.archiveImportCancel)
            #endif
        }
        .font(.callout.weight(.medium))
    }

    private var progress: ArchiveImportProgress? {
        switch phase {
        case .checking(let progress), .importing(let progress): progress
        default: nil
        }
    }

    private var text: LocalizedStringResource {
        if case .importing(let progress) = phase { return ArchiveImportText.importing(progress) }
        return ArchiveImportText.checking
    }
}

/// One element to VoiceOver, primary callout medium text that wraps (as the export's lines, pklnx/dokumentum-legacy#139).
private struct ArchiveImportLineStyle: ViewModifier {
    let identifier: String

    func body(content: Content) -> some View {
        content
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(identifier)
    }
}

/// The summary the user confirms: what an import of the checked folder would do, one line per count; the warning for
/// a folder that is inconsistent in itself; on a store that syncs, what an import means for iCloud; and the gate's
/// text while the import is blocked.
struct ArchiveImportSummaryLines: View {
    let summary: ArchiveImportSummary
    let gate: ArchiveImportGate
    let syncs: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ArchiveImportText.summaryHeading)
                ForEach(Array(ArchiveImportText.summary(summary).enumerated()), id: \.offset) { _, line in
                    Text(line)
                }
            }
            .modifier(ArchiveImportLineStyle(identifier: AccessibilityID.archiveImportSummary))
            if summary.isInconsistent {
                Label {
                    Text(ArchiveImportText.inconsistent)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .modifier(ArchiveImportLineStyle(identifier: AccessibilityID.archiveImportWarning))
            }
            if !summary.unresolved.isEmpty {
                Text(ArchiveImportText.unresolved(summary.unresolved.count))
                    .modifier(ArchiveImportLineStyle(identifier: AccessibilityID.archiveImportUnresolved))
            }
            if syncs {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ArchiveImportText.usesICloud)
                    Text(ArchiveImportText.oneDeviceOnly)
                }
                .modifier(ArchiveImportLineStyle(identifier: AccessibilityID.archiveImportCloudNote))
            }
            if gate == .blocked {
                Text(ArchiveImportText.blocked)
                    .modifier(ArchiveImportLineStyle(identifier: AccessibilityID.archiveImportBlocked))
            }
        }
    }
}

extension ArchiveImportSummary {
    /// Whether the folder is an export but inconsistent in itself: wrong counts, or an identity twice.
    var isInconsistent: Bool { !countMismatches.isEmpty || !duplicateInstances.isEmpty }
}

/// How an import ended, in sentences: the result, the cancellation, a refusal or the failure.
struct ArchiveImportEndLines: View {
    let phase: ArchiveImportModel.Phase

    var body: some View {
        switch phase {
        case .finished(let report):
            lines(ArchiveImportText.result(report), identifier: AccessibilityID.archiveImportResult)
        case .cancelled(let report):
            lines(
                [ArchiveImportText.cancelled(imported: report?.imported ?? 0)],
                identifier: AccessibilityID.archiveImportCancelled)
        case .stoppedInBackground(let report):
            lines(
                [ArchiveImportText.stoppedInBackground(imported: report.imported)],
                identifier: AccessibilityID.archiveImportCancelled)
        case .refused(let refusal):
            lines(ArchiveImportText.refusal(refusal), identifier: AccessibilityID.archiveImportRefused)
        case .failed(let description, let report):
            VStack(alignment: .leading, spacing: 4) {
                Text(ArchiveImportText.failed)
                if let report, report.imported > 0 {
                    Text(ArchiveImportText.stays(imported: report.imported))
                }
                Text(verbatim: description)
            }
            .modifier(ArchiveImportLineStyle(identifier: AccessibilityID.archiveImportFailed))
        case .noRoom(let report):
            lines(
                [ArchiveImportText.noRoom(imported: report.imported)],
                identifier: AccessibilityID.archiveImportFailed)
        case .idle, .checking, .ready, .importing:
            EmptyView()
        }
    }

    private func lines(_ lines: [LocalizedStringResource], identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
            }
        }
        .modifier(ArchiveImportLineStyle(identifier: identifier))
    }
}

/// The store's tags, correspondents and document types that the archive's records of the same name use (P2), by
/// kind, and what was not taken over from the archive. Sections of the surrounding list; nothing without one.
struct ArchiveImportUsedSections: View {
    let used: (MetadataKind) -> [ArchiveImportPlan.UsedRecord]

    private struct Kind: Identifiable {
        let kind: MetadataKind
        let identifier: String
        var id: String { identifier }
    }

    private static let kinds = [
        Kind(kind: .tag, identifier: AccessibilityID.archiveImportUsedTags),
        Kind(kind: .correspondent, identifier: AccessibilityID.archiveImportUsedCorrespondents),
        Kind(kind: .documentType, identifier: AccessibilityID.archiveImportUsedDocumentTypes),
    ]

    var body: some View {
        let last = Self.kinds.last { !used($0.kind).isEmpty }?.kind
        ForEach(Self.kinds) { entry in
            let records = used(entry.kind)
            if !records.isEmpty {
                Section {
                    ForEach(records, id: \.store) { record in
                        Text(verbatim: record.name)
                            .foregroundStyle(.primary)
                            .accessibilityIdentifier(AccessibilityID.archiveImportRow(entry.identifier, record.store))
                    }
                    // In the last of these sections, as a row: a section's footer is cut to one line on the Mac.
                    if entry.kind == last {
                        Text(ArchiveImportText.usedNote)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(AccessibilityID.archiveImportUsedNote)
                    }
                } header: {
                    Text(ArchiveImportText.used(entry.kind, records.count))
                        .modifier(ArchiveImportHeading(identifier: entry.identifier))
                }
            }
        }
    }
}

/// A list's heading: in full, on as many lines as it needs (the Mac cuts a heading to one line otherwise).
private struct ArchiveImportHeading: ViewModifier {
    let identifier: String

    func body(content: Content) -> some View {
        content
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(identifier)
    }
}

/// The result's lists, each under its heading with its count: what was already present, in the Trash here, damaged
/// (with the reason), in conflict, in the folder more than once, imported without its PDF or without its text, the
/// existing records used, and the saved views that may not show what the user expects. Sections of the surrounding
/// list; nothing when all are empty.
struct ArchiveImportResultSections: View {
    let report: ArchiveImportReport

    var body: some View {
        items(report.present, AccessibilityID.archiveImportPresent, ArchiveImportText.present)
        items(report.presentInTrash, AccessibilityID.archiveImportPresentInTrash, ArchiveImportText.presentInTrash)
        if !report.damaged.isEmpty {
            Section {
                ForEach(report.damaged, id: \.item) { damage in
                    row(damage.item, reason: ArchiveImportText.reason(damage.reason))
                        .accessibilityIdentifier(
                            AccessibilityID.archiveImportRow(
                                AccessibilityID.archiveImportDamaged, damage.item.instanceID))
                }
            } header: {
                Text(ArchiveImportText.damaged(report.damaged.count))
                    .modifier(ArchiveImportHeading(identifier: AccessibilityID.archiveImportDamaged))
            }
        }
        items(report.conflicts, AccessibilityID.archiveImportConflicts, ArchiveImportText.conflicts)
        items(report.duplicates, AccessibilityID.archiveImportDuplicates, ArchiveImportText.duplicates)
        items(report.withoutPDF, AccessibilityID.archiveImportWithoutPDF, ArchiveImportText.withoutPDF)
        items(
            report.waitingWithoutText, AccessibilityID.archiveImportWithoutText, ArchiveImportText.waitingWithoutText)
        ArchiveImportUsedSections { report.usedRecords($0) }
        if !report.unrewrittenSavedViews.isEmpty {
            Section {
                ForEach(report.unrewrittenSavedViews, id: \.instanceID) { view in
                    Text(verbatim: view.name)
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier(
                            AccessibilityID.archiveImportRow(AccessibilityID.archiveImportViews, view.instanceID))
                }
            } header: {
                Text(ArchiveImportText.views(report.unrewrittenSavedViews.count))
                    .modifier(ArchiveImportHeading(identifier: AccessibilityID.archiveImportViews))
            }
        }
    }

    @ViewBuilder
    private func items(
        _ items: [ArchiveImportItem], _ identifier: String, _ heading: (Int) -> LocalizedStringResource
    ) -> some View {
        if !items.isEmpty {
            Section {
                // A document can stand in two lists (without PDF and without text): the row's identity names its list,
                // so no two rows of the surrounding list share one.
                ForEach(items.map { Row(id: "\(identifier)/\($0.path)", item: $0) }) { entry in
                    row(entry.item, reason: nil)
                        .accessibilityIdentifier(AccessibilityID.archiveImportRow(identifier, entry.item.instanceID))
                }
            } header: {
                Text(heading(items.count))
                    .modifier(ArchiveImportHeading(identifier: identifier))
            }
        }
    }

    private struct Row: Identifiable {
        let id: String
        let item: ArchiveImportItem
    }

    /// The document's title, its folder in the archive (`documents/…` or `trash/…`, as it is named there) and the
    /// reason.
    private func row(_ item: ArchiveImportItem, reason: LocalizedStringResource?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !item.title.isEmpty {
                Text(verbatim: item.title)
            }
            Text(verbatim: item.path)
                .font(.callout.weight(.medium))
            if let reason {
                Text(reason)
                    .font(.callout.weight(.medium))
            }
        }
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

extension ArchiveImportReport {
    /// Whether the result has a list to show.
    var hasLists: Bool {
        !present.isEmpty || !presentInTrash.isEmpty || !damaged.isEmpty || !conflicts.isEmpty || !duplicates.isEmpty
            || !withoutPDF.isEmpty || !waitingWithoutText.isEmpty || !used.isEmpty || !unrewrittenSavedViews.isEmpty
    }
}

#if os(iOS)
    /// The import's rows in the iPhone's settings section "Backup" (pklnx/dokumentum-legacy#268, part 2), below the export's: "Import
    /// Archive" opens the folder picker (`ArchiveImportPicker`), then the check's progress, the summary with "Import"
    /// and "Cancel", the import's progress with Cancel, and how it ended. Off while the export runs.
    struct ArchiveImportSettingsRows: View {
        @Bindable var model: ArchiveImportModel
        let isExportRunning: Bool
        @Binding var isPicking: Bool

        var body: some View {
            switch model.phase {
            case .checking, .importing:
                ArchiveImportProgressLine(phase: model.phase) { model.cancel() }
            case .ready(let summary):
                ArchiveImportSummaryLines(summary: summary, gate: model.gate, syncs: model.syncs)
                    .onAppear { model.refreshGate() }
                Button {
                    model.confirm()
                } label: {
                    Text(ArchiveImportText.confirm)
                }
                .disabled(model.gate != .open)
                .accessibilityIdentifier(AccessibilityID.archiveImportConfirm)
                Button("Cancel") { model.cancel() }
                    .accessibilityIdentifier(AccessibilityID.archiveImportCancel)
            case .idle, .finished, .cancelled, .stoppedInBackground, .refused, .failed, .noRoom:
                Button {
                    if let folder = model.folderWithoutPicker {
                        model.start(from: folder)
                    } else {
                        isPicking = true
                    }
                } label: {
                    Text(ArchiveImportText.title)
                }
                .disabled(isExportRunning)
                .accessibilityIdentifier(AccessibilityID.archiveImportStart)
                ArchiveImportEndLines(phase: model.phase)
            }
        }
    }

    /// The import's lists in the iPhone's settings, in sections of their own: the existing records the summary names,
    /// then the result's lists.
    struct ArchiveImportSettingsLists: View {
        let model: ArchiveImportModel

        var body: some View {
            switch model.phase {
            case .ready(let summary):
                ArchiveImportUsedSections { summary.usedRecords($0) }
            default:
                if let report = model.phase.resultReport {
                    ArchiveImportResultSections(report: report)
                }
            }
        }
    }

    /// The import's folder picker (iCloud Drive or On My iPhone), on a view that stays while the rows change.
    struct ArchiveImportPicker: ViewModifier {
        let model: ArchiveImportModel?
        @Binding var isPicking: Bool

        func body(content: Content) -> some View {
            content.fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let folder): model?.start(from: folder)
                case .failure(let error): model?.pickerFailed(error)
                }
            }
        }
    }
#endif

#if os(macOS)
    /// Starts File › Import Archive… in the focused window. Two actions are equal when they belong to the same window,
    /// as with `ArchiveExportAction` (pklnx/dokumentum-legacy#353): a window's action never changes, but each window's closure calls its own
    /// window, so the menu must not take one window's closure for another's. The action keeps the window's object
    /// itself, not its address: an address can be reused once the window closes.
    struct ArchiveImportAction: Equatable {
        /// The window's own `ArchiveImportWindow.Identity`, compared with `===`.
        let window: ArchiveImportWindow.Identity
        let start: @MainActor () -> Void

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.window === rhs.window }
    }

    /// What the app's export and import are doing, for the File menu items. Export Archive… is off while the export
    /// runs or the import is busy. Import Archive… and Import Documents… (⌘O) are off while the export is shown, that
    /// is while it runs or its end is shown (pklnx/dokumentum-legacy#350). This is the app's export, not "this window's sheet is on screen",
    /// which is the same thing: every window shows the sheet while the export is not idle. So ⌘O is also off while the
    /// window's export sheet waits behind its cleanup or import sheet. Apart from this, all three are off while the
    /// focused window shows any sheet, alert or panel of its own (`windowShowsSheet`, pklnx/dokumentum-legacy#368).
    struct ArchiveTransferState: Equatable {
        var isExportRunning = false
        /// The app's export is not idle: it runs, or its result, cancellation or failure is shown.
        var isExportShown = false
        var isImportBusy = false
    }

    extension FocusedValues {
        /// The focused window's import, for File › Import Archive….
        @Entry var archiveImport: ArchiveImportAction?
        /// What the app's export and import are doing, as the focused window sees it.
        @Entry var archiveTransfer: ArchiveTransferState?
    }

    /// File › Import Archive… (pklnx/dokumentum-legacy#268, part 2), beside "Export Archive…" in its group of the File menu
    /// (`ArchiveExportCommands`), for the focused window. Disabled without one, while the export runs or its end is
    /// shown (pklnx/dokumentum-legacy#350): the import's sheet would be held behind the export's, and the import would start unseen; and while
    /// the window shows any sheet, alert or panel of its own, the import's own sheet included (pklnx/dokumentum-legacy#368,
    /// `WindowSheetTracking`): its folder panel would be lost and leave the window's panel stuck.
    struct ArchiveImportMenuItem: View {
        @FocusedValue(\.archiveImport) private var action
        @FocusedValue(\.archiveTransfer) private var transfer
        @FocusedValue(\.windowShowsSheet) private var showsSheet

        var body: some View {
            Button {
                action?.start()
            } label: {
                Text(ArchiveImportText.menuItem)
            }
            .disabled(action == nil || transfer?.isExportShown == true || showsSheet == true)
        }
    }

    /// A library window's part in the import: the folder panel, then the sheet with the check, the summary, the
    /// progress with Cancel and the result. While an import is under way or its end is still shown (also one another
    /// window started), the command shows its sheet instead of a panel. Nothing without the app's model (unit tests
    /// that build a window alone).
    ///
    /// Applied on the split view, inside the window's import modifier (`ImportSupport`), so each folder or files panel
    /// belongs to a view of its own. The export's modifier is not next to it: it is the window's last modifier, outside
    /// this one (`LibraryRootView`, pklnx/dokumentum-legacy#280).
    struct ArchiveImportWindow: ViewModifier {
        @Environment(ArchiveImportModel.self) private var model: ArchiveImportModel?
        @Environment(ArchiveExportModel.self) private var export: ArchiveExportModel?
        @State private var isPicking = false
        @State private var isShowingSheet = false
        @State private var identity = Identity()

        /// What tells this window's action from another's: made once with the window's state, like the export's
        /// `ArchiveExportWindowState` and the import's `ImportController`.
        final class Identity {}

        func body(content: Content) -> some View {
            if let model {
                content
                    .focusedSceneValue(\.archiveImport, action(model))
                    .focusedSceneValue(
                        \.archiveTransfer,
                        ArchiveTransferState(
                            isExportRunning: export?.isRunning ?? false, isExportShown: !(export?.isIdle ?? true),
                            isImportBusy: model.isBusy)
                    )
                    .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
                        switch result {
                        case .success(let folder): model.start(from: folder)
                        case .failure(let error): model.pickerFailed(error)
                        }
                        // A refused start leaves the model idle: nothing to show.
                        isShowingSheet = model.phase != .idle
                    }
                    .fileDialogMessage(Text(ArchiveImportText.panelMessage))
                    .fileDialogConfirmationLabel(Text(ArchiveImportText.panelConfirmation))
                    .sheet(
                        isPresented: $isShowingSheet, onDismiss: { model.dismiss() },
                        content: {
                            ArchiveImportSheet(model: model) { isShowingSheet = false }
                                .interactiveDismissDisabled(model.isRunning)
                        })
            } else {
                content
            }
        }

        private func action(_ model: ArchiveImportModel) -> ArchiveImportAction {
            let isPicking = $isPicking
            let isShowingSheet = $isShowingSheet
            return ArchiveImportAction(window: identity) {
                if model.phase != .idle {
                    isShowingSheet.wrappedValue = true
                } else if let folder = model.folderWithoutPicker {
                    model.start(from: folder)
                    isShowingSheet.wrappedValue = model.phase != .idle
                } else {
                    isPicking.wrappedValue = true
                }
            }
        }
    }

    /// The Mac's import sheet: the check's progress with Cancel, the summary with "Cancel" and "Import", the import's
    /// progress with Cancel, then the result with its lists and "Done", or a refusal, the cancellation or the failure
    /// with "Done".
    struct ArchiveImportSheet: View {
        @Bindable var model: ArchiveImportModel
        let close: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text(ArchiveImportText.title)
                    .font(.headline)
                switch model.phase {
                case .checking, .importing:
                    ArchiveImportProgressLine(phase: model.phase) { model.cancel() }
                case .ready(let summary):
                    ArchiveImportSummaryLines(summary: summary, gate: model.gate, syncs: model.syncs)
                        .onAppear { model.refreshGate() }
                    if !summary.used.isEmpty {
                        List {
                            ArchiveImportUsedSections { summary.usedRecords($0) }
                        }
                        .frame(height: 180)
                    }
                default:
                    ArchiveImportEndLines(phase: model.phase)
                }
                if let report = model.phase.resultReport, report.hasLists {
                    List {
                        ArchiveImportResultSections(report: report)
                    }
                    .frame(height: 300)
                }
                HStack {
                    Spacer()
                    buttons
                }
            }
            .padding(20)
            .frame(width: 560)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.archiveImportSheet)
            // The phase is shared by every window: a sheet whose model is idle (another window dismissed the
            // result, or the start was refused) has nothing to show and closes itself.
            .onAppear { if model.phase == .idle { close() } }
            .onChange(of: model.phase == .idle) { _, idle in if idle { close() } }
        }

        @ViewBuilder
        private var buttons: some View {
            switch model.phase {
            case .checking, .importing:
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(AccessibilityID.archiveImportCancel)
            case .ready:
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(AccessibilityID.archiveImportCancel)
                Button {
                    model.confirm()
                } label: {
                    Text(ArchiveImportText.confirm)
                }
                .keyboardShortcut(.defaultAction)
                // The Mac's default button is the system accent otherwise, white on it 4.02:1 (blue); the fill whatever the accent (pklnx/dokumentum-legacy#458).
                .tint(Color(.accentFill))
                .disabled(model.gate != .open)
                .accessibilityIdentifier(AccessibilityID.archiveImportConfirm)
            default:
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
                    // The Mac's default button is the system accent otherwise, white on it 4.02:1 (blue); the fill whatever the accent (pklnx/dokumentum-legacy#458).
                    .tint(Color(.accentFill))
                    .accessibilityIdentifier(AccessibilityID.archiveImportDone)
            }
        }
    }
#endif
