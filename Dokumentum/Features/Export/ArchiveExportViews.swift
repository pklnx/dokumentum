import DokumentumCore
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
    import AppKit
#endif

/// The progress line with its Cancel, while an export runs (both devices).
struct ArchiveExportProgressLine: View {
    let progress: ArchiveExportProgress?
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let progress, progress.total > 0 {
                    ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                        Text(ArchiveExportText.progress(progress))
                    }
                } else {
                    ProgressView {
                        Text(ArchiveExportText.progress(progress))
                    }
                }
            }
            .accessibilityIdentifier(AccessibilityID.archiveExportProgress)
            #if os(iOS)
                Button("Cancel", action: cancel)
                    .accessibilityIdentifier(AccessibilityID.archiveExportCancel)
            #endif
        }
        .font(.callout.weight(.medium))
    }
}

/// How an export ended, in sentences: the result, the cancellation or the failure. Primary text in callout medium, as
/// the settings' texts (the audit fails smaller and secondary text in light on the Mac, pklnx/dokumentum-legacy#139).
struct ArchiveExportEndLines: View {
    let phase: ArchiveExportModel.Phase

    var body: some View {
        switch phase {
        case .finished(let report):
            lines(ArchiveExportText.result(report), identifier: AccessibilityID.archiveExportResult)
        case .cancelled:
            lines([ArchiveExportText.cancelled], identifier: AccessibilityID.archiveExportCancelled)
        case .stoppedInBackground:
            lines([ArchiveExportText.stoppedInBackground], identifier: AccessibilityID.archiveExportCancelled)
        case .failed(let description):
            VStack(alignment: .leading, spacing: 4) {
                Text(ArchiveExportText.failed)
                Text(verbatim: description)
            }
            .modifier(
                EndLineStyle(
                    identifier: AccessibilityID.archiveExportFailed,
                    label: ArchiveExportText.spoken([String(localized: ArchiveExportText.failed), description])))
        case .idle, .running:
            EmptyView()
        }
    }

    private func lines(_ lines: [LocalizedStringResource], identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
            }
        }
        .modifier(
            EndLineStyle(identifier: identifier, label: ArchiveExportText.spoken(lines.map { String(localized: $0) })))
    }
}

/// One element to VoiceOver, primary callout medium text that wraps. Its label is given, the sentences joined with a
/// space: combining the texts of the children would join them with a comma, and VoiceOver would read "…werden., Die…"
/// (pklnx/dokumentum-legacy#280).
private struct EndLineStyle: ViewModifier {
    let identifier: String
    let label: String

    func body(content: Content) -> some View {
        content
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }
}

/// The result's two lists, kept apart (plan review N1 of Revision 2): the documents written without their PDF, each
/// with the reason, and those written without their text. Sections of the surrounding list; nothing when both are
/// empty.
struct ArchiveExportMissingSections: View {
    let report: ArchiveExportReport

    var body: some View {
        if !report.withoutPDF.isEmpty {
            Section {
                ForEach(report.withoutPDF, id: \.instanceID) { missing in
                    row(missing, reason: ArchiveExportText.reason(missing.reason))
                        .accessibilityIdentifier(AccessibilityID.archiveExportWithoutPDF(missing.instanceID))
                }
            } header: {
                Text(ArchiveExportText.withoutPDF(report.withoutPDF.count))
                    .accessibilityIdentifier(AccessibilityID.archiveExportWithoutPDF)
            }
        }
        if !report.withoutText.isEmpty {
            Section {
                ForEach(report.withoutText, id: \.instanceID) { missing in
                    row(missing, reason: nil)
                        .accessibilityIdentifier(AccessibilityID.archiveExportWithoutText(missing.instanceID))
                }
            } header: {
                Text(ArchiveExportText.withoutText(report.withoutText.count))
                    .accessibilityIdentifier(AccessibilityID.archiveExportWithoutText)
            }
        }
    }

    /// The document's folder in the archive (`documents/…` or `trash/…`, as it is named there) and the reason.
    private func row(_ missing: ArchiveExportReport.Missing, reason: LocalizedStringResource?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: missing.path)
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

extension ArchiveExportReport {
    /// Whether the result has a list to show.
    var hasMissing: Bool { !withoutPDF.isEmpty || !withoutText.isEmpty }
}

#if os(iOS)
    /// The iPhone's settings section "Backup" (pklnx/dokumentum-legacy#17, part 2; plan §4): "Export Archive" opens the folder picker (iCloud
    /// Drive or On My iPhone), then the progress with Cancel, and the result with its lists in sections of their own.
    /// What the export does is below it, in a row without a background, as the other sections' texts (pklnx/dokumentum-legacy#139).
    ///
    /// The backup import's rows follow the export's in the same section (pklnx/dokumentum-legacy#268, part 2), its lists and its text after
    /// the export's; each is off while the other's work goes on.
    struct ArchiveExportSettingsSection: View {
        @Bindable var model: ArchiveExportModel
        var importModel: ArchiveImportModel?
        @State private var isPicking = false
        @State private var isPickingImport = false

        var body: some View {
            Section {
                if case .running(let progress) = model.phase {
                    ArchiveExportProgressLine(progress: progress) { model.cancel() }
                } else {
                    Button {
                        if let folder = model.folderWithoutPicker {
                            model.start(into: folder)
                        } else {
                            isPicking = true
                        }
                    } label: {
                        Text(ArchiveExportText.title)
                    }
                    .disabled(importModel?.isBusy == true)
                    .accessibilityIdentifier(AccessibilityID.archiveExportStart)
                }
                ArchiveExportEndLines(phase: model.phase)
                if let importModel {
                    ArchiveImportSettingsRows(
                        model: importModel, isExportRunning: model.isRunning, isPicking: $isPickingImport)
                }
            } header: {
                Text(ArchiveExportText.section)
            }
            .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let folder): model.start(into: folder)
                case .failure(let error): model.pickerFailed(error)
                }
            }
            if case .finished(let report) = model.phase {
                ArchiveExportMissingSections(report: report)
            }
            if let importModel {
                ArchiveImportSettingsLists(model: importModel)
            }
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(ArchiveExportText.about)
                    if importModel != nil {
                        Text(ArchiveImportText.about)
                    }
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .listRowBackground(Color.clear)
            }
            // The import's folder picker on a section of its own, so each picker belongs to a view of its own.
            .modifier(ArchiveImportPicker(model: importModel, isPicking: $isPickingImport))
        }
    }
#endif

#if os(macOS)
    /// Starts File › Export Archive… in the focused window. Two actions are equal when they belong to the same window:
    /// a window's action never changes, so a new closure does not invalidate anything, but each window's closure
    /// calls its own window. If every action were equal, the menu would keep the closure it got first and act on that
    /// window, not on the key one (pklnx/dokumentum-legacy#353). The action keeps the window's object itself, not its address: an address can
    /// be reused once the window closes.
    struct ArchiveExportAction: Equatable {
        /// The window's own `ArchiveExportWindowState`, compared with `===`.
        let window: ArchiveExportWindowState
        let export: @MainActor () -> Void

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.window === rhs.window }
    }

    extension FocusedValues {
        /// The focused window's export, for File › Export Archive….
        @Entry var archiveExport: ArchiveExportAction?
    }

    extension EnvironmentValues {
        /// The window's own export state, for what must wait while the export's sheet is on screen (the photo
        /// cleanup, `ImportSupport`, pklnx/dokumentum-legacy#350). `nil` outside a window with an export.
        @Entry var archiveExportWindow: ArchiveExportWindowState?
    }

    /// File › Export Archive… (pklnx/dokumentum-legacy#17, part 2; plan §4), after the import and export group of the File menu, for the
    /// focused window. Disabled without one, while an export runs (one export for the whole app, pklnx/dokumentum-legacy#280), while the
    /// backup import is under way, and while the window shows any sheet, alert or panel of its own (pklnx/dokumentum-legacy#368,
    /// `WindowSheetTracking`): its folder panel would be lost and leave the window's panel stuck. "Import Archive…"
    /// (pklnx/dokumentum-legacy#268, part 2) follows it in the same group; it is off while the export runs or its end is shown (pklnx/dokumentum-legacy#350), and so
    /// is File › Import Documents… (`ImportCommands`); both are off under a sheet of the window too.
    struct ArchiveExportCommands: Commands {
        @FocusedValue(\.archiveExport) private var action
        @FocusedValue(\.archiveTransfer) private var transfer
        @FocusedValue(\.windowShowsSheet) private var showsSheet

        var body: some Commands {
            CommandGroup(after: .importExport) {
                Button {
                    action?.export()
                } label: {
                    Text(ArchiveExportText.menuItem)
                }
                .disabled(
                    action == nil || transfer?.isImportBusy == true || transfer?.isExportRunning == true
                        || showsSheet == true)
                ArchiveImportMenuItem()
            }
        }
    }

    /// A library window's part in the export: the folder panel, then the sheet with the progress and Cancel, and at the
    /// end the result with "Show in Finder". There is one export for the whole app (pklnx/dokumentum-legacy#280): while its phase is not idle
    /// every window shows its sheet (`ArchiveExportPresenter`), also a window opened meanwhile, and "Done" in one
    /// window closes them all. A window that did not start the running export shows "An export is already running.".
    /// Nothing without the app's model (unit tests that build a window alone).
    ///
    /// Applied as the window's last modifier (`LibraryRootView`), outside every other presentation, so that the sheet
    /// waits for a sheet, an alert or a panel the window shows when another window starts an export: on an inner view
    /// it would close the sheet of an outer one (pklnx/dokumentum-legacy#280). Each folder or files panel belongs to a view of its own.
    ///
    /// A presentation that arrives while the sheet is up must not take its place (pklnx/dokumentum-legacy#350). A sheet inside the
    /// `.inspector` modifier (`ArchiveImportWindow`) and an alert are held by SwiftUI until the sheet is gone. A sheet
    /// between the inspector and this modifier replaces the export's sheet, whose `onDismiss` then clears a shown
    /// result for the whole app and resets `startedHere`: the photo cleanup of `ImportSupport` is such a sheet, and it
    /// holds itself back by reading `ArchiveExportWindowState.isSheetOnScreen` from this modifier's environment. The
    /// two import items of the File menu are off while the sheet is up, so they start nothing under it. Apart from that,
    /// the three panel items of the File menu are off while any sheet, alert or panel of the window is up, this one
    /// included (`WindowSheetTracking`, pklnx/dokumentum-legacy#368).
    struct ArchiveExportWindow: ViewModifier {
        @Environment(ArchiveExportModel.self) private var model: ArchiveExportModel?
        @State private var state: ArchiveExportWindowState

        /// `state` is the window's own; a hosted test passes one to start an export as this window would.
        init(state: ArchiveExportWindowState = ArchiveExportWindowState()) {
            _state = State(initialValue: state)
        }

        func body(content: Content) -> some View {
            // Read here, not only in the sheet's closure: a change of it must re-evaluate the sheet's content.
            let startedHere = state.startedHere
            @Bindable var state = state
            if let model {
                content
                    .environment(\.archiveExportWindow, state)
                    .focusedSceneValue(
                        \.archiveExport,
                        ArchiveExportAction(window: state) { [state] in state.export(model) }
                    )
                    .background(ArchiveExportPresenter(model: model, isShowingSheet: $state.isShowingSheet))
                    // The panel on a view of its own, in the background: its message and button belong to it. On the
                    // window's content they would reach the panels of every presentation inside, `ImportSupport`'s
                    // files panel among them, now that this modifier is the outermost.
                    .background {
                        Color.clear
                            .accessibilityHidden(true)
                            .fileImporter(isPresented: $state.isPicking, allowedContentTypes: [.folder]) { result in
                                state.panelAnswered(result, model: model)
                            }
                            .fileDialogMessage(Text(ArchiveExportText.panelMessage))
                            .fileDialogConfirmationLabel(Text(ArchiveExportText.panelConfirmation))
                    }
                    .sheet(
                        isPresented: $state.isShowingSheet,
                        onDismiss: { [state] in state.sheetDismissed(model) },
                        content: {
                            ArchiveExportSheet(model: model, startedInThisWindow: startedHere) {
                                state.isShowingSheet = false
                            }
                            .interactiveDismissDisabled(model.isRunning)
                            .onAppear { [state] in state.isSheetOnScreen = true }
                        })
            } else {
                content
            }
        }
    }

    /// What one Mac window knows about the app's export: whether its folder panel and its sheet are up, and whether it
    /// started the export that is shown (the other windows carry the note). Its own type so that a hosted test can
    /// start an export from one window and look at the other's flag.
    @MainActor @Observable final class ArchiveExportWindowState {
        var isPicking = false
        var isShowingSheet = false
        /// Whether this window started the export that is shown; the other windows carry the note.
        var startedHere = false
        /// Whether this window's export sheet is on screen. Set when the sheet's content appears and cleared in
        /// `sheetDismissed`, after the dismissal, not at "Done". It stays false while the sheet waits behind another
        /// sheet of the window, so a cleanup that is shown is never closed by an export (pklnx/dokumentum-legacy#350).
        var isSheetOnScreen = false

        /// File › Export Archive…
        func export(_ model: ArchiveExportModel) {
            if !model.isIdle {
                // An export runs or its result is shown: this window shows it too, instead of a panel.
                isShowingSheet = true
            } else if let folder = model.folderWithoutPicker {
                startedHere = model.start(into: folder)
                isShowingSheet = !model.isIdle
            } else {
                isPicking = true
            }
        }

        /// The answer of the folder panel.
        func panelAnswered(_ result: Result<URL, any Error>, model: ArchiveExportModel) {
            startedHere = model.panelAnswered(result)
            // A refused answer (another window's export runs or its result is shown, or the import is busy) leaves the
            // phase as it is: this window shows it, with the note while it runs; an idle model shows nothing.
            isShowingSheet = !model.isIdle
        }

        /// The sheet is gone: this window no longer counts as the starter (the next export may be another window's, and
        /// this one then carries the note), and the app's export is dismissed.
        func sheetDismissed(_ model: ArchiveExportModel) {
            startedHere = false
            isSheetOnScreen = false
            model.dismiss()
        }
    }

    /// Shows the window's sheet as soon as the app's export leaves idle (pklnx/dokumentum-legacy#280). Its own view, so that reading the model
    /// re-renders this one only, not the library window at every progress step.
    private struct ArchiveExportPresenter: View {
        let model: ArchiveExportModel
        @Binding var isShowingSheet: Bool

        var body: some View {
            Color.clear
                .accessibilityHidden(true)
                .onChange(of: model.isIdle, initial: true) { _, idle in
                    if !idle { isShowingSheet = true }
                }
        }
    }

    /// The Mac's export sheet: the progress with Cancel, then the result with its lists, "Show in Finder" and "Done",
    /// or the cancellation or the failure with "Done".
    struct ArchiveExportSheet: View {
        @Bindable var model: ArchiveExportModel
        /// Whether this window started the export; the default is for tests of the sheet alone.
        var startedInThisWindow = true
        let close: () -> Void

        /// The note "An export is already running." shows in the sheet of a window that did not start the export.
        static func showsRunningNote(isRunning: Bool, startedInThisWindow: Bool) -> Bool {
            isRunning && !startedInThisWindow
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text(ArchiveExportText.title)
                    .font(.headline)
                if case .running(let progress) = model.phase {
                    ArchiveExportProgressLine(progress: progress) { model.cancel() }
                } else {
                    ArchiveExportEndLines(phase: model.phase)
                }
                if Self.showsRunningNote(isRunning: model.isRunning, startedInThisWindow: startedInThisWindow) {
                    Text(ArchiveExportText.alreadyRunning)
                        .modifier(
                            EndLineStyle(
                                identifier: AccessibilityID.archiveExportRunning,
                                label: String(localized: ArchiveExportText.alreadyRunning)))
                }
                if case .finished(let report) = model.phase, report.hasMissing {
                    List {
                        ArchiveExportMissingSections(report: report)
                    }
                    .frame(height: 220)
                }
                HStack {
                    Spacer()
                    buttons
                }
            }
            .padding(20)
            .frame(width: 520)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.archiveExportSheet)
            // The phase is shared by every window: a sheet whose model is idle (another window dismissed the
            // result, or the start was refused) has nothing to show and closes itself.
            .onAppear { if model.isIdle { close() } }
            .onChange(of: model.isIdle) { _, idle in if idle { close() } }
        }

        @ViewBuilder
        private var buttons: some View {
            if model.isRunning {
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(AccessibilityID.archiveExportCancel)
            } else {
                if case .finished(let report) = model.phase {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([report.folder])
                    } label: {
                        Text(ArchiveExportText.showInFinder)
                    }
                    .accessibilityIdentifier(AccessibilityID.archiveExportShowInFinder)
                }
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
                    // The Mac's default button is the system accent otherwise, white on it 4.02:1 (blue); the fill whatever the accent (pklnx/dokumentum-legacy#458).
                    .tint(Color(.accentFill))
                    .accessibilityIdentifier(AccessibilityID.archiveExportDone)
            }
        }
    }
#endif
