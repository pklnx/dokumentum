#if os(macOS)
    import AppKit
    import DokumentumCore
    import DokumentumKit
    import DokumentumTestSupport
    import Foundation
    import SwiftUI
    import Testing

    @testable import Dokumentum

    /// Presses the alert's own button as a click would (`performClick`), the way the app's alerts are
    /// answered: the button's action ends the alert's window-modal session from a main-actor job,
    /// outside the display cycle. A dismissal through the binding would end it inside the layout pass
    /// that saw the flip, the path whose close animation re-entered the update cycle and crashed the
    /// test host under load (pklnx/dokumentum-legacy#410). The alert's buttons clear the presented flag themselves.
    /// - Returns: whether `title`'s button was found on `sheet`.
    @MainActor private func pressAlertButton(_ title: String, of sheet: NSWindow?) -> Bool {
        func find(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title { return button }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        guard let content = sheet?.contentView, let button = find(content) else { return false }
        button.performClick(nil)
        return true
    }

    /// A presentation of a window other than the export's: what the window shows when another window starts an export.
    private enum OtherPresentation: CaseIterable, CustomStringConvertible {
        /// A sheet on the view where `ArchiveImportWindow` sits (also `ImportSupport`'s photo cleanup).
        case sheet
        /// An alert (`EmptyTrashConfirmation`, `ImportSupport`'s notice).
        case alert
        /// A sheet in the inspector (the notes editor).
        case inspectorSheet

        var description: String {
            switch self {
            case .sheet: "sheet"
            case .alert: "alert"
            case .inspectorSheet: "inspector sheet"
            }
        }
    }

    @MainActor @Observable private final class OtherPresentationState {
        var shown = false
        var dismissals = 0
    }

    private struct OtherPresentationModifier: ViewModifier {
        let kind: OtherPresentation
        @Bindable var state: OtherPresentationState

        func body(content: Content) -> some View {
            switch kind {
            case .sheet:
                content.sheet(isPresented: $state.shown, onDismiss: { state.dismissals += 1 }, content: { sheet })
            case .alert:
                content.alert(Text(verbatim: "Other alert"), isPresented: $state.shown) {
                    Button(String("OK")) { state.dismissals += 1 }
                }
            case .inspectorSheet:
                content.inspector(isPresented: .constant(true)) {
                    Color.clear.sheet(
                        isPresented: $state.shown, onDismiss: { state.dismissals += 1 }, content: { sheet })
                }
            }
        }

        private var sheet: some View {
            Text(verbatim: "Other sheet").frame(width: 200, height: 100)
        }
    }

    /// The Mac's import and export sheets close themselves when their model is idle (pklnx/dokumentum-legacy#293, point 1): the phase is shared
    /// by every window, so a sheet whose result or summary another window dismissed (or whose start was refused) has
    /// nothing to show. Hosted in a window as `SerialNumberRowTests` hosts its view.
    ///
    /// The first four prove that `close` is called, not that a presented sheet goes away. The dismissal tests wait
    /// until the hosted view has appeared (its own `.onAppear`) before `dismiss()`, so `.onAppear` has already run on
    /// the summary or result and only `.onChange` can close the sheet afterwards; the idle tests cover `.onAppear`
    /// (docs/development/backup.md). The rest are about the window: a hosted `ArchiveExportWindow` shows a sheet
    /// while the app's export is not idle (pklnx/dokumentum-legacy#280), waits behind a presentation the window shows already, and holds back a
    /// photo cleanup that arrives under its sheet (pklnx/dokumentum-legacy#350); the
    /// running app's two windows are in `ArchiveExportSmokeTests`.
    ///
    /// Serialized for its own windows: `.serialized` orders this suite's tests only — other suites' tests
    /// still run at the same time in the one test host, and `SerialNumberRowTests`' window shares this
    /// suite's right edge — but serialized, this suite's tests do not host their windows (up to two
    /// each, at the screen's right edge) in front of each other, as `DocumentListViewTests` is serialized
    /// for the same reason at the left edge. Each test that dismisses ends on the *end* of its sheets
    /// (`HostedWindow.sheets`), before its teardown closes them, and an alert is answered through its own
    /// OK button, as the app's alerts are (pklnx/dokumentum-legacy#410: a binding's flip ends the alert's session inside the
    /// layout pass, and that close animation re-entered the update cycle and crashed the test host).
    @MainActor @Suite(.serialized)
    struct ArchiveSheetClosingTests {
        private static let folder = URL(filePath: "/tmp/Dokumentum Archive", directoryHint: .isDirectory)

        /// A window the test hosts, with its sheets counted (`WindowSheetTracking`, pklnx/dokumentum-legacy#368): a sheet that
        /// animates out still counts, so `!sheets.showsSheet` says its close animation is over, which
        /// `attachedSheet` alone does not (pklnx/dokumentum-legacy#410 — it reads `nil` around a sheet's transitions, measured in
        /// pklnx/dokumentum-legacy#368's plan review). A test that dismisses ends only once every sheet of its windows has ended,
        /// and its teardown closes them only then.
        @MainActor struct HostedWindow {
            let window: NSWindow
            let sheets: WindowSheetState

            var attachedSheet: NSWindow? { window.attachedSheet }
            func close() { window.close() }
        }

        /// Hosts `view` in a window at the screen's right edge, ordered front, with the window's sheets
        /// counted. The caller closes the window.
        private func host<Content: View>(_ view: Content) throws -> HostedWindow {
            let screen = try #require(NSScreen.screens.first, "the test host has a screen")
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let sheets = WindowSheetState()
            window.contentView = NSHostingView(rootView: view.modifier(WindowSheetTracking(state: sheets)))
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 620, y: screen.visibleFrame.minY + 40))
            window.orderFrontRegardless()
            return HostedWindow(window: window, sheets: sheets)
        }

        private func importModel() -> ArchiveImportModel {
            ArchiveImportModel(
                check: { _, _ in
                    ArchiveImportModel.Checked(summary: ArchiveImportSummary()) { _ in ArchiveImportReport() }
                }, access: ArchiveImportModelTests.Scope().access)
        }

        private func exportModel() -> ArchiveExportModel {
            ArchiveExportModel { folder, _ in ArchiveExportReport(folder: folder) }
        }

        /// A sheet that opens on an idle import closes itself. Counter-proof: remove `.onAppear` from
        /// `ArchiveImportSheet` → `close` is never called and the signal's net fails the test.
        @Test func theImportSheetClosesWhenItOpensIdle() async throws {
            let closed = TestSignal()
            let model = importModel()
            let window = try host(ArchiveImportSheet(model: model) { closed.fire() })
            defer { window.close() }
            #expect(await closed.wait(for: 1, "the idle import sheet did not close"))
        }

        /// A sheet that shows the summary does not close until another window dismisses it, and then closes. Waits for
        /// the view's own appearance before `dismiss()`. Counter-proofs: remove `.onChange` from `ArchiveImportSheet` →
        /// `close` is never called after `dismiss()` and the signal's net fails the test; make `.onAppear` close
        /// unconditionally → `close` has been called before `dismiss()` and "closed while it showed the summary" fails.
        @Test func theImportSheetClosesWhenAnotherWindowDismissesTheSummary() async throws {
            let closed = TestSignal()
            let model = importModel()
            model.start(from: Self.folder)
            await model.task?.value
            guard case .ready = model.phase else {
                Issue.record("no summary: \(model.phase)")
                return
            }
            let appeared = TestSignal()
            let window = try host(ArchiveImportSheet(model: model) { closed.fire() }.onAppear { appeared.fire() })
            defer { window.close() }
            // The sheet has appeared in `ready` before the other window dismisses it, so `.onAppear` is not what closes it.
            guard await appeared.wait(for: 1, "the summary's sheet did not appear") else { return }
            #expect(closed.count == 0, "the sheet closed while it showed the summary")

            model.dismiss()
            #expect(await closed.wait(for: 1, "the sheet did not close after the other window dismissed"))
        }

        /// As for the import. Counter-proof: remove `.onAppear` from `ArchiveExportSheet` → `close` is never called.
        @Test func theExportSheetClosesWhenItOpensIdle() async throws {
            let closed = TestSignal()
            let model = exportModel()
            let window = try host(ArchiveExportSheet(model: model) { closed.fire() })
            defer { window.close() }
            #expect(await closed.wait(for: 1, "the idle export sheet did not close"))
        }

        /// As for the import, with the export's result. Counter-proofs: remove `.onChange` from `ArchiveExportSheet` →
        /// `close` is never called after `dismiss()`; make `.onAppear` close unconditionally → "closed while it showed
        /// the result" fails.
        @Test func theExportSheetClosesWhenAnotherWindowDismissesTheResult() async throws {
            let closed = TestSignal()
            let model = exportModel()
            model.start(into: Self.folder)
            await model.task?.value
            guard case .finished = model.phase else {
                Issue.record("no result: \(model.phase)")
                return
            }
            let appeared = TestSignal()
            let window = try host(ArchiveExportSheet(model: model) { closed.fire() }.onAppear { appeared.fire() })
            defer { window.close() }
            guard await appeared.wait(for: 1, "the result's sheet did not appear") else { return }
            #expect(closed.count == 0, "the sheet closed while it showed the result")

            model.dismiss()
            #expect(await closed.wait(for: 1, "the sheet did not close after the other window dismissed"))
        }

        /// Every window shows the export's sheet while the app's export is not idle, and closes it when the model is
        /// idle again (pklnx/dokumentum-legacy#280: one export for the whole app). The model is started directly, as if a third place had
        /// started it. Counter-proof: remove `ArchiveExportPresenter` from `ArchiveExportWindow` → neither window gets a
        /// sheet and the first wait fails. This pins `initial: true` of the presenter's
        /// `onChange` only because the model starts before the windows' first render: the hosts are made, `start` runs,
        /// and the first render comes after, so no change is ever seen. (The same holds in the app for a window opened
        /// during an export.)
        @Test func theExportSheetOpensInEveryWindow() async throws {
            let reached = Checkpoint()
            defer { reached.release() }
            let model = ArchiveExportModel { _, _ in
                await reached.pass()
                await TestSupport.waitForCancellation()
                throw CancellationError()
            }
            let first = try host(Color.clear.modifier(ArchiveExportWindow()).environment(model))
            let second = try host(Color.clear.modifier(ArchiveExportWindow()).environment(model))
            defer {
                first.close()
                second.close()
            }
            model.start(into: Self.folder)
            await reached.reached()
            reached.release()
            try await TestSupport.waitUntil("not every window shows the sheet") {
                first.attachedSheet != nil && second.attachedSheet != nil
            }
            model.cancel()
            await model.task?.value
            model.dismiss()
            try await TestSupport.waitUntil("not every window closed its sheet") {
                first.attachedSheet == nil && !first.sheets.showsSheet
                    && second.attachedSheet == nil && !second.sheets.showsSheet
            }
        }

        /// An export that another window starts closes no sheet or alert that this window shows (pklnx/dokumentum-legacy#280): the export's
        /// sheet waits for it and appears when it is gone. A sheet on an outer view of `ArchiveExportWindow` was closed,
        /// with its `onDismiss`, when the export started (measured): the import's sheet and the photo cleanup are such
        /// sheets, and an import result shown in one window was cleared for the app. So `LibraryRootView` makes the
        /// export's modifier its last, and `showing` composes it so. Counter-proof: put `ArchiveExportWindow` below
        /// `OtherPresentationModifier` in `showing` → the sheet's row fails ("the export closed the other sheet", "the
        /// other sheet was dismissed"); the alert and the inspector's sheet are not closed in either order (measured),
        /// so their rows pin only that this stays so. Every kind is dismissed — the alert through its own OK button
        /// (pklnx/dokumentum-legacy#410), the others through their binding — so every kind pins the take-over too.
        ///
        /// No row for the folder panel: a unit test opens no system panel. That the panel still opens in the window, in
        /// the modifier's background, and reaches no other panel is covered by the UI test
        /// `testExportOpensTheFolderPanelOnMac`.
        @Test(arguments: OtherPresentation.allCases)
        fileprivate func anotherWindowsExportWaitsBehindThePresentationThisWindowShows(
            kind: OtherPresentation
        ) async throws {
            let reached = Checkpoint()
            defer { reached.release() }
            let model = ArchiveExportModel { _, _ in
                await reached.pass()
                await TestSupport.waitForCancellation()
                throw CancellationError()
            }
            let state = OtherPresentationState()
            let starting = try host(Color.clear.modifier(ArchiveExportWindow()).environment(model))
            let showing = try host(
                Color.clear.modifier(OtherPresentationModifier(kind: kind, state: state))
                    .modifier(ArchiveExportWindow()).environment(model))
            defer {
                // The alert's binding is never flipped: even a failing path closes its window with the
                // alert up instead (the sheet is ordered out, not ended — the count stays at 1, with no
                // window left to show it; measured, pklnx/dokumentum-legacy#410). The sheets dismiss through their binding.
                if kind != .alert { state.shown = false }
                starting.close()
                showing.close()
            }
            state.shown = true
            try await TestSupport.waitUntil("the window shows no \(kind)") { showing.attachedSheet != nil }
            let other = try #require(showing.attachedSheet)

            model.start(into: Self.folder)
            await reached.reached()
            reached.release()
            try await TestSupport.waitUntil("the starting window shows no export sheet") {
                starting.attachedSheet != nil
            }
            // A negative check: the export had its turn in both windows, and the other presentation is still there.
            await TestSupport.safetyNet(.seconds(2))
            #expect(showing.attachedSheet === other, "the export closed the other \(kind)")
            #expect(state.shown, "the export cleared the flag of the other \(kind)")
            #expect(state.dismissals == 0, "the other \(kind) was dismissed")

            // Every kind is dismissed, so every kind pins the take-over: the alert through its own OK
            // button — the binding's flip would end its session inside the layout pass, the path whose
            // close animation re-entered the update cycle and crashed the host (pklnx/dokumentum-legacy#410) — the sheets
            // through their binding.
            if kind == .alert {
                #expect(pressAlertButton("OK", of: other), "the alert shows no OK button")
                try await TestSupport.waitUntil("the alert's OK did not run") { state.dismissals == 1 }
            } else {
                state.shown = false
            }
            try await TestSupport.waitUntil("the window did not show the export after the \(kind)") {
                showing.attachedSheet != nil && showing.attachedSheet !== other
            }
            model.cancel()
            await model.task?.value
            model.dismiss()
            try await TestSupport.waitUntil("not every window closed its sheet") {
                starting.attachedSheet == nil && !starting.sheets.showsSheet
                    && showing.attachedSheet == nil && !showing.sheets.showsSheet
            }
        }

        /// A hosted window composed like `LibraryRootView`: `ImportSupport` inside `ArchiveExportWindow`, as the app has
        /// them, so the photo cleanup sits where it can take the export sheet's place (pklnx/dokumentum-legacy#350).
        private func libraryWindow(
            _ model: ArchiveExportModel, _ state: ArchiveExportWindowState
        ) throws -> (window: HostedWindow, controller: ImportController, importer: StubImporter, root: TestStagingRoot)
        {
            let importer = StubImporter()
            // A temporary staging root for the photos the tests pick (pklnx/dokumentum-legacy#73, item 2); each test removes it.
            let root = TestStagingRoot()
            let controller = ImportController(
                importer: importer, reader: StubReader(), library: LibraryModel(source: SnapshotSource([])),
                detector: StubPageDetector(), makeStaging: root.factory())
            let launchStore = LaunchStore(choice: .inMemory(seed: false), opened: .inMemory)
            let window = try host(
                Color.clear.modifier(ImportSupport(controller: controller, launchStore: launchStore))
                    .modifier(ArchiveExportWindow(state: state)).environment(model))
            return (window, controller, importer, root)
        }

        /// A photo cleanup that arrives while the window's export sheet is up waits for it (pklnx/dokumentum-legacy#350). Picked photos load
        /// asynchronously, so the export can start in any window meanwhile; the cleanup sits between the inspector and the
        /// export's modifier and took the sheet's place (measured): while the export ran, its `onDismiss` reset
        /// `startedHere`, and with the result shown it cleared the result for the whole app. Now `ImportSupport` gives
        /// the cleanup a binding that returns `nil` while `isSheetOnScreen` is set, so the export's sheet, the phase and
        /// `startedHere` stay, and the cleanup shows after "Done" (the flag is cleared in `sheetDismissed`) and Save
        /// imports the photos. A negative check with one safety net, as in the test above: the export has had its turn
        /// and the cleanup is still held. Counter-proofs: (a) the binding back to `$controller.cleanup` → both rows fail
        /// ("the cleanup took the export sheet's place", "the export's phase changed", "the window lost startedHere");
        /// (b) remove `isSheetOnScreen = false` from `sheetDismissed` → "the cleanup did not show after Done".
        @Test(arguments: [true, false])
        func aPhotoCleanupThatArrivesUnderTheExportsSheetWaitsForIt(running: Bool) async throws {
            let reached = Checkpoint()
            defer { reached.release() }
            let model = ArchiveExportModel { folder, _ in
                if running {
                    await reached.pass()
                    await TestSupport.waitForCancellation()
                    throw CancellationError()
                }
                return ArchiveExportReport(folder: folder)
            }
            model.folderWithoutPicker = Self.folder
            let state = ArchiveExportWindowState()
            let (window, controller, importer, root) = try libraryWindow(model, state)
            defer {
                controller.cancelCleanup()
                window.close()
                root.remove()
            }
            state.export(model)
            if running {
                await reached.reached()
                reached.release()
            } else {
                await model.task?.value
            }
            try await TestSupport.waitUntil("the window shows no export sheet") { window.attachedSheet != nil }
            let export = try #require(window.attachedSheet)
            try await TestSupport.waitUntil("the export's sheet is not flagged") { state.isSheetOnScreen }
            let phase = model.phase

            await controller.importPhotos([StubPhoto(data: CleanupPhotos.photo("eins"))])
            #expect(controller.cleanup != nil, "the photos did not reach the cleanup")
            await TestSupport.safetyNet(.seconds(2))
            #expect(window.attachedSheet === export, "the cleanup took the export sheet's place")
            #expect(model.phase == phase, "the export's phase changed")
            #expect(state.startedHere, "the window lost startedHere")
            #expect(controller.cleanup != nil, "the held cleanup was dropped")

            if model.isRunning {
                model.cancel()
                await model.task?.value
            }
            state.isShowingSheet = false  // "Done"
            try await TestSupport.waitUntil("the cleanup did not show after Done") {
                window.attachedSheet != nil && window.attachedSheet !== export
            }
            controller.closeCleanupForSave()
            try await TestSupport.waitUntil("Save imported nothing") { importer.editedImports.count == 1 }
        }

        /// A photo cleanup that is on screen stays when another window starts an export (pklnx/dokumentum-legacy#350): the flag is false
        /// while the export's sheet waits behind the cleanup, so the gate does not close it. `attachedSheet` is the
        /// cleanup's sheet still: `controller.cleanup` would stay set even if the sheet were replaced (N3 of the plan
        /// review). The export's sheet follows the cleanup's Cancel. Counter-proof: gate on `isShowingSheet` instead of
        /// `isSheetOnScreen` → "the export closed the cleanup's sheet".
        @Test func aShownPhotoCleanupStaysWhenAnotherWindowStartsAnExport() async throws {
            let reached = Checkpoint()
            defer { reached.release() }
            let model = ArchiveExportModel { _, _ in
                await reached.pass()
                await TestSupport.waitForCancellation()
                throw CancellationError()
            }
            let state = ArchiveExportWindowState()
            let (window, controller, _, root) = try libraryWindow(model, state)
            defer {
                controller.cancelCleanup()
                window.close()
                root.remove()
            }
            await controller.importPhotos([StubPhoto(data: CleanupPhotos.photo("eins"))])
            try await TestSupport.waitUntil("the window shows no cleanup") { window.attachedSheet != nil }
            let cleanup = try #require(window.attachedSheet)

            model.start(into: Self.folder)  // as another window would
            await reached.reached()
            reached.release()
            try await TestSupport.waitUntil("the window did not take up the export") { state.isShowingSheet }
            // A negative check: the export has had its turn, and the cleanup's sheet is still the window's.
            await TestSupport.safetyNet(.seconds(2))
            #expect(window.attachedSheet === cleanup, "the export closed the cleanup's sheet")
            #expect(controller.cleanup != nil, "the export dropped the cleanup")
            #expect(!state.isSheetOnScreen, "the export's sheet is flagged while it waits")

            controller.cancelCleanup()
            try await TestSupport.waitUntil("the export's sheet did not follow the cleanup") {
                window.attachedSheet != nil && window.attachedSheet !== cleanup
            }
            model.cancel()
            await model.task?.value
            model.dismiss()
            try await TestSupport.waitUntil("the window did not close its sheet") {
                window.attachedSheet == nil && !window.sheets.showsSheet
            }
        }

        /// A window that started an export does not count as the starter of the next one when another window starts it
        /// (pklnx/dokumentum-legacy#280, B2): the sheet's `onDismiss` resets the window's flag, so that the window carries the note for the next
        /// export. The windows are hosted with states of their own; `export` is what File › Export Archive… runs, and
        /// "Done" is the state's `isShowingSheet = false`, as the sheet's button does. The UI test
        /// `testSecondWindowShowsTheExportAndDoneClosesBoth` pins the same reset in the app, by the File menu of the
        /// key window (pklnx/dokumentum-legacy#353). Counter-proof: remove `startedHere = false` from `ArchiveExportWindowState.sheetDismissed`
        /// → the first window's flag stays set ("the first window still counts as the starter").
        @Test func aWindowThatStartedAnExportCarriesTheNoteForTheNextOneOfAnotherWindow() async throws {
            let model = ArchiveExportModel { _, _ in
                await TestSupport.waitForCancellation()
                throw CancellationError()
            }
            model.folderWithoutPicker = Self.folder
            let firstState = ArchiveExportWindowState()
            let secondState = ArchiveExportWindowState()
            let first = try host(Color.clear.modifier(ArchiveExportWindow(state: firstState)).environment(model))
            let second = try host(Color.clear.modifier(ArchiveExportWindow(state: secondState)).environment(model))
            defer {
                first.close()
                second.close()
            }

            firstState.export(model)
            #expect(firstState.startedHere && !secondState.startedHere, "the first window did not start the export")
            try await TestSupport.waitUntil("not every window shows the sheet") {
                first.attachedSheet != nil && second.attachedSheet != nil
            }
            model.cancel()
            await model.task?.value
            // "Done" in the first window: its sheet closes, and the model is dismissed, which closes the other one.
            firstState.isShowingSheet = false
            try await TestSupport.waitUntil("not every window closed its sheet") {
                first.attachedSheet == nil && !first.sheets.showsSheet
                    && second.attachedSheet == nil && !second.sheets.showsSheet && model.isIdle
            }
            try await TestSupport.waitUntil("the first window still counts as the starter") { !firstState.startedHere }

            secondState.export(model)
            #expect(model.isRunning, "the second window did not start the export")
            #expect(secondState.startedHere && !firstState.startedHere, "the second window is not the only starter")
            #expect(
                ArchiveExportSheet.showsRunningNote(
                    isRunning: model.isRunning, startedInThisWindow: firstState.startedHere),
                "the first window shows no note for the second window's export")
            model.cancel()
            await model.task?.value
            model.dismiss()
            try await TestSupport.waitUntil("not every window closed its sheet") {
                first.attachedSheet == nil && !first.sheets.showsSheet
                    && second.attachedSheet == nil && !second.sheets.showsSheet
            }
        }

        /// The actions the File menu reads are equal for one window and different for two (pklnx/dokumentum-legacy#353): SwiftUI keeps the
        /// menu's closure while the focused value is equal, so an `==` that is always `true` makes the menu act on the
        /// window that used it first. This pins the contract only; `ArchiveExportSmokeTests` pins the menu. A window's
        /// action stays equal to itself with a new closure. Counter-proof: `ArchiveExportAction.==` or
        /// `ArchiveImportAction.==` always `true` → "different windows compare equal".
        @Test func theMenuActionsOfTwoWindowsAreNotEqual() {
            let firstState = ArchiveExportWindowState()
            let secondState = ArchiveExportWindowState()
            let model = ArchiveExportModel { _, _ in throw CancellationError() }
            let first = ArchiveExportAction(window: firstState) { firstState.export(model) }
            let again = ArchiveExportAction(window: firstState) { secondState.export(model) }
            let second = ArchiveExportAction(window: secondState) { secondState.export(model) }
            #expect(first == again, "a window's action is not equal to itself")
            #expect(first != second, "different windows compare equal (export)")

            let firstToken = ArchiveImportWindow.Identity()
            let secondToken = ArchiveImportWindow.Identity()
            let importFirst = ArchiveImportAction(window: firstToken) {}
            let importAgain = ArchiveImportAction(window: firstToken) {}
            let importSecond = ArchiveImportAction(window: secondToken) {}
            #expect(importFirst == importAgain, "a window's import action is not equal to itself")
            #expect(importFirst != importSecond, "different windows compare equal (import)")
        }

        /// An action keeps its window's object alive (N1 of the review of pklnx/dokumentum-legacy#357): with only the object's address, a
        /// new window's object could reuse it once the window closed, and a stale action would compare equal to the
        /// new one. The object is made in an inner scope, so only the action can hold it. Counter-proof: back to
        /// `ObjectIdentifier(window)` in one action → "the export action does not keep its window" (or import,
        /// or "the files action").
        @Test func aMenuActionKeepsItsWindowObject() {
            weak var exportWindow: ArchiveExportWindowState?
            let export: ArchiveExportAction
            do {
                let state = ArchiveExportWindowState()
                exportWindow = state
                export = ArchiveExportAction(window: state) {}
            }
            #expect(exportWindow != nil, "the export action does not keep its window")
            withExtendedLifetime(export) {}

            weak var importWindow: ArchiveImportWindow.Identity?
            let importAction: ArchiveImportAction
            do {
                let identity = ArchiveImportWindow.Identity()
                importWindow = identity
                importAction = ArchiveImportAction(window: identity) {}
            }
            #expect(importWindow != nil, "the import action does not keep its window")
            withExtendedLifetime(importAction) {}

            weak var filesWindow: ImportController?
            let files: ImportActions
            do {
                let controller = ImportController(
                    importer: StubImporter(), reader: StubReader(),
                    library: LibraryModel(source: FixtureLibrarySource()))
                filesWindow = controller
                files = ImportActions(window: controller, pickFiles: {}, pickPhotos: {}, scan: nil)
            }
            #expect(filesWindow != nil, "the files action does not keep its window")
            withExtendedLifetime(files) {}
        }

        /// The note "An export is already running." shows only for a window that did not start the running export.
        /// Counter-proof: drop the `!` before `startedInThisWindow` → the first and the second row fail.
        @Test func theNoteShowsOnlyInAWindowThatDidNotStartTheExport() {
            let rows: [(running: Bool, here: Bool, note: Bool)] = [
                (true, false, true), (true, true, false), (false, false, false), (false, true, false),
            ]
            for row in rows {
                #expect(
                    ArchiveExportSheet.showsRunningNote(isRunning: row.running, startedInThisWindow: row.here)
                        == row.note,
                    "running \(row.running), started here \(row.here)")
            }
        }
    }
#endif
