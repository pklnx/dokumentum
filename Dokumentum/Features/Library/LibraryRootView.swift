import DokumentumCore
import DokumentumKit
import SwiftUI

/// The library window: sidebar, list and detail in one `NavigationSplitView`. The Mac shows three
/// columns; the iPhone collapses them into a navigation stack that opens on the Inbox list (PQ1).
/// No size-class branches.
///
/// This type is the window's stable root (`DokumentumApp`): later steps change what is inside it, not
/// the root's type, because the Mac's saved window state names the root's type (plan of pklnx/dokumentum-legacy#3, T5). On a refused launch
/// (pklnx/dokumentum-legacy#54, PR B) the window shows the refused-store screen in place of the library: the branch is inside this type, never
/// around it, and the library's modifiers (focused values, drop targets, tasks) stay on the library's branch.
struct LibraryRootView: View {
    @State private var model: LibraryModel
    /// The window's trash actions (plan of pklnx/dokumentum-legacy#3, part 4).
    @State private var trash: LibraryTrash
    /// The window's imports (pklnx/dokumentum-legacy#4, part 2), on the app's one importer.
    @State private var importController: ImportController
    /// The debug command's confirmation comes from it.
    let launchStore: LaunchStore
    /// The sidebar footer's sync line (pklnx/dokumentum-legacy#31).
    let syncStatus: SyncStatusSource?
    /// "Today" is read again when the window's scene becomes active (pklnx/dokumentum-legacy#12, review N4 of pklnx/dokumentum-legacy#219).
    @Environment(\.scenePhase) private var scenePhase
    /// The app's reminders (pklnx/dokumentum-legacy#12, part 3): the Deadlines count's lead time and the permission after a saved deadline.
    /// `nil` in unit tests that build a window alone.
    let reminders: Reminders?
    /// The app's router of documents opened from outside the library (pklnx/dokumentum-legacy#13, part 2): tapped reminders and Spotlight
    /// results. `nil` in unit tests that build a window alone.
    let router: DocumentRouter?
    /// This window, for the router.
    @State private var windowID = UUID()
    /// The refused-store screen's model: on a refused launch the window shows it in place of the library.
    let refused: StoreRefusedModel?

    /// Reads nothing: SwiftUI creates the view again whenever the app's body is evaluated, and keeps only
    /// the first model. The library is read when the window appears (`loadIfNeeded`).
    /// - Parameters:
    ///   - searcher: the app's one search index (pklnx/dokumentum-legacy#7, part 2); every window's model follows its updates.
    ///   - retrier: "Try again" for a failed document (pklnx/dokumentum-legacy#6, P2).
    ///   - syncStatus: the footer's sync line (pklnx/dokumentum-legacy#31); without one, the store's own (`SyncStatusSource.forLaunch`).
    ///   - reminders: the app's reminders (pklnx/dokumentum-legacy#12, part 3).
    ///   - router: the app's `DocumentRouter` (pklnx/dokumentum-legacy#13, part 2).
    ///   - spotlight: the app's Spotlight index (pklnx/dokumentum-legacy#13, part 2): a gone document's item is removed.
    ///   - retention: the Trash's rule of the launch (pklnx/dokumentum-legacy#16; Debug's `-TrashRetentionMinutes`).
    ///   - refused: the refused-store screen's model (pklnx/dokumentum-legacy#54); the window shows it in place of the library.
    init(
        source: any LibrarySource, launchStore: LaunchStore, importer: any DocumentImporting,
        searcher: (any DocumentSearching)? = nil, retrier: (any ProcessingRetrying)? = nil,
        syncStatus: SyncStatusSource? = nil, reminders: Reminders? = nil, router: DocumentRouter? = nil,
        spotlight: Spotlight? = nil, retention: TrashRetention = .standard, refused: StoreRefusedModel? = nil
    ) {
        // The Deadlines count follows this device's reminder lead time (Q7); a saved deadline may ask for permission.
        let model = LibraryModel(
            source: source, searcher: searcher, retrier: retrier, loadNow: false, retention: retention,
            deadlineLeadDays: { reminders?.settings.settings.leadDays ?? LibraryCounts.defaultDeadlineLeadDays },
            deadlineSaved: { reminders?.deadlineSaved() }, documentGone: { spotlight?.documentGone($0) })
        _model = State(initialValue: model)
        _trash = State(initialValue: LibraryTrash(model: model))
        _importController = State(initialValue: ImportController(importer: importer, library: model))
        self.launchStore = launchStore
        self.syncStatus = syncStatus ?? SyncStatusSource.forLaunch(launchStore, monitor: nil)
        self.reminders = reminders
        self.router = router
        self.refused = refused
    }

    var body: some View {
        Group {
            if let refused {
                StoreRefusedView(model: refused)
            } else {
                libraryBody
            }
        }
        // An open window prefers and allows every external event, a Spotlight result's activity included, which has no
        // target to match: so it takes the result and no second window opens (plan §4, B2, T13). On the outermost view,
        // so a refused window takes it too; it does nothing with it there (the router lives on the library's branch).
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
    }

    private var libraryBody: some View {
        NavigationSplitView {
            SidebarView(model: model, syncStatus: syncStatus)
        } content: {
            DocumentListView(model: model)
        } detail: {
            DocumentDetailView(model: model)
                .safeAreaInset(edge: .top, spacing: 0) { TrashedDocumentBar(trash: trash) }
        }
        #if os(macOS)
            // File › Import Archive… (pklnx/dokumentum-legacy#268, part 2): its folder panel and sheet, on a view of their own.
            .modifier(ArchiveImportWindow())
        #endif
        #if os(macOS)
            // The info panel, a trailing column of the whole window (plan of pklnx/dokumentum-legacy#3, part 3). Not on the detail
            // column: there the inspector's split view sometimes did not lay out the detail's next state, and
            // "Still downloading" stayed at a zero frame (measured in the German `UISmoke` runs of pklnx/dokumentum-legacy#57).
            .inspector(isPresented: $model.isInfoPresented) {
                DocumentInfoView(model: model)
            }
        #endif
        .onAppear { model.loadIfNeeded() }
        .task { await model.observeChanges() }
        .task { await model.observeSearchIndex() }
        // The deadlines' status and count follow the calendar day (pklnx/dokumentum-legacy#12, part 2a).
        .task { await model.observeDayChanges() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.dayMayHaveChanged() }
        }
        .onChange(of: reminders?.settings.settings.leadDays) { model.leadTimeMayHaveChanged() }
        .modifier(DocumentRouterWindow(router: router, model: model, windowID: windowID))
        .focusedSceneValue(\.libraryModel, model)
        .environment(trash)
        .focusedSceneValue(\.libraryTrash, trash)
        .modifier(EmptyTrashConfirmation(trash: trash))
        .modifier(ImportSupport(controller: importController, launchStore: launchStore))
        #if DEBUG
            .modifier(sampleDocumentsCommand)
            .modifier(SyncLabPresenter())
        #endif
        #if DEBUG || SEARCH_BENCHMARK
            .modifier(SearchBenchmarkPresenter())
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(DokumentumApp.rootIdentifier)
        #if os(macOS)
            // Whether the window shows a sheet, an alert or a panel of its own, for the File menu items that open a
            // panel (pklnx/dokumentum-legacy#368): it watches the window, not a view, so its place does not matter; it presents nothing.
            .modifier(WindowSheetTracking())
            // File › Export Archive… (pklnx/dokumentum-legacy#17, part 2): its folder panel and sheet, the outermost presentation of the window
            // (pklnx/dokumentum-legacy#280). The export starts in any window, so its sheet can come while this window shows a sheet, an
            // alert or a panel of its own (the import's sheet, the photo cleanup, Empty Trash, the notes editor, the
            // matching rule): a sheet on an outer view waits for those and appears when they close, but a sheet on an
            // inner view closes the sheet of an outer one (`ArchiveSheetClosingTests`). Keep this the last modifier.
            // `ImportSupport`'s photo cleanup sits inside it too, and a sheet there would take the export sheet's place:
            // it holds itself back while the export's sheet is on screen, by this modifier's environment (pklnx/dokumentum-legacy#350). While
            // any of these is up, the File menu's three panel items are off (`WindowSheetTracking` above, pklnx/dokumentum-legacy#368).
            .modifier(ArchiveExportWindow())
        #endif
    }
}

#if DEBUG
    extension LibraryRootView {
        /// The debug command of this window; it asks first for every store on disk (`LaunchStore`).
        var sampleDocumentsCommand: SampleDocumentsCommand {
            SampleDocumentsCommand(
                asksFirst: launchStore.asksBeforeAddingSampleDocuments,
                allowsExternalWork: launchStore.allowsExternalWork)
        }
    }
#endif

/// A library window's part in the router (pklnx/dokumentum-legacy#12, part 3; pklnx/dokumentum-legacy#13, part 2): it registers with the router, takes the request
/// that is its own (a tapped reminder, a Spotlight result), continues a Spotlight result's activity, and gives the router
/// a way to open a window.
private struct DocumentRouterWindow: ViewModifier {
    let router: DocumentRouter?
    let model: LibraryModel
    let windowID: UUID
    @Environment(\.openWindow) private var openWindow
    #if os(macOS)
        /// Whether this window is the active one: a request opens in the window that was active last.
        @Environment(\.appearsActive) private var appearsActive
    #endif

    func body(content: Content) -> some View {
        if let router {
            content
                .onAppear {
                    router.openWindow = { [openWindow] in openWindow(id: DokumentumApp.libraryWindowID) }
                    router.register(windowID)
                    takeRequest(router)
                }
                .onDisappear { router.unregister(windowID) }
                .onChange(of: router.request) { takeRequest(router) }
                // A tapped Spotlight result (plan §4): to the router, which gives it to the window active last.
                .onContinueUserActivity(SpotlightContinuation.activityType) { activity in
                    SpotlightContinuation.continueActivity(activity, router: router)
                }
                #if os(macOS)
                    .onChange(of: appearsActive, initial: true) { _, active in
                        if active { router.windowBecameActive(windowID) }
                    }
                #endif
        } else {
            content
        }
    }

    private func takeRequest(_ router: DocumentRouter) {
        if let request = router.take(for: windowID) {
            model.open(request.instanceID, for: request.reason)
        }
    }
}

extension FocusedValues {
    /// The library of the focused window, for the menu commands.
    @Entry var libraryModel: LibraryModel?
}
