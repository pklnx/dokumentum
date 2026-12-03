import XCTest

/// The backup export (pklnx/dokumentum-legacy#17, part 2; plan §4): File › Export Archive… on the Mac, Settings › Export Archive on the
/// iPhone. `-UITestArchiveExport <mode>` (Debug builds, in-memory stores) exports into a folder of the app's own
/// temporary directory without the system's folder picker, which shows the device's own files: `folder` is the real
/// export, `missing` the real export into a folder that does not exist, `hold` the progress (2 of 9) until Cancel.
/// With the samples, the medical invoice has lost its text record and the scanned receipt is in the Trash before the
/// export, so the result lists the water bill (no file) without its PDF and the medical invoice without its text.
/// On the Mac a second window (⌘N) shows the running export's sheet too, and "Done" closes it in both (pklnx/dokumentum-legacy#280).
/// Without the argument, the Mac's command opens the folder panel, and ⌘O still opens the import's files panel.
///
/// Screenshots (`export-*`) are of the app's window, and of the Mac's open File menu and the panel's own button and
/// message alone, for the maintainer's string check; the result and the progress are measured for contrast on the Mac (its sheet
/// is not audited: an audit of a sheet covers the window it dims) and audited on the iPhone.
final class ArchiveExportSmokeTests: XCTestCase {
    // The identifiers and fixed IDs of the app (`AccessibilityID`, `FixtureCatalog`); a UI test cannot see the app's
    // code. Sample data, the same in every language.
    private static func sampleID(_ number: Int) -> String {
        String(format: "5EED0000-0000-4000-8000-%012d", number)
    }

    /// The water bill: no file, so no PDF.
    private static let waterBill = sampleID(3)
    /// The medical invoice: its text record is removed before the export.
    private static let medicalInvoice = sampleID(2)

    override func setUp() {
        continueAfterFailure = false
    }

    /// The real export of the samples: the result with the two lists, apart, and on the Mac "Show in Finder".
    @MainActor
    func testExportListsTheDocumentsWithoutPDFOrText() {
        let ui = launch(.samples, mode: "folder")
        defer { ui.app.terminate() }
        startExport(ui, menuScreenshot: true)

        let result = ui.element("archiveExport.result")
        XCTAssertTrue(result.waitForExistence(timeout: 60), "no result after the export")
        let text = [result.label, result.value as? String ?? ""].joined(separator: " ")
        XCTAssertTrue(text.contains("Dokumentum Archive "), "the result does not name the folder: \(text)")
        // 8 documents and the one in the Trash, in English or German.
        XCTAssertTrue(
            text.contains("9 documents exported") || text.contains("9 Dokumente exportiert"),
            "the result does not count 9 documents: \(text)")
        XCTAssertTrue(
            text.contains("Including 1 from") || text.contains("Davon 1 aus"),
            "the result does not count 1 from the Trash: \(text)")
        let withoutPDF = ui.element("archiveExport.withoutPDF.\(Self.waterBill)")
        let withoutText = ui.element("archiveExport.withoutText.\(Self.medicalInvoice)")
        #if os(iOS)
            reveal(withoutText, ui)
        #endif
        XCTAssertTrue(withoutPDF.waitForExistence(timeout: 10), "the water bill is not listed without its PDF")
        XCTAssertTrue(withoutText.exists, "the medical invoice is not listed without its text")
        XCTAssertTrue(ui.element("archiveExport.withoutPDF").exists, "no “Without PDF” heading")
        XCTAssertTrue(ui.element("archiveExport.withoutText").exists, "no “Without text” heading")
        XCTAssertFalse(
            ui.element("archiveExport.withoutText.\(Self.waterBill)").exists,
            "the water bill, which has its text, is listed without text")
        XCTAssertFalse(
            ui.element("archiveExport.withoutPDF.\(Self.medicalInvoice)").exists,
            "the medical invoice, which has its PDF, is listed without PDF")
        attach("export-2-result-lists", ui)
        #if os(macOS)
            XCTAssertTrue(ui.element("archiveExport.showInFinder").exists, "no “Show in Finder”")
            ui.assertTextContrast("archiveExport.result", in: self)
            ui.assertTextContrast(withoutPDF, name: "archiveExport.withoutPDF.row", in: self)
            closeSheet(ui)
        #else
            // Back to where the export started, "Export Archive" just below the navigation bar, so the lists stand as
            // high as they can: with the import's row and text in the section (pklnx/dokumentum-legacy#283) the last list's row, at the
            // screen's foot after `reveal`, was reported "Dynamic Type unsupported".
            scrollBackToStart(ui)
            ui.assertTextContrast("archiveExport.result", in: self)
            // At AccessibilityXXXL the long result pushes the list below the screen, and the form does not create
            // what is far from the visible part: the list is brought in for its measurements, then the button is
            // scrolled back to for the audit (pklnx/dokumentum-legacy#280).
            let listIsInView = withoutPDF.exists && withoutPDF.isHittable
            if !listIsInView {
                reveal(withoutPDF, ui)
                scroll(withoutPDF, toTop: ui.app.navigationBars.firstMatch.frame.maxY + 120, in: ui.element("settings"))
            }
            ui.assertTextContrast(withoutPDF, name: "archiveExport.withoutPDF.row", in: self)
            // The heading whose contrast is accepted in the audit (`UITestApp.acceptedAuditIssues`): the system's
            // section header, 3.29:1 in light, so its floor is 3:1.
            ui.assertTextContrast("archiveExport.withoutPDF", atLeast: 3.0, in: self)
            if !listIsInView { scrollBackToStart(ui) }
            audit("export-result-lists", ui)
        #endif
    }

    /// An empty archive: the result without lists.
    @MainActor
    func testExportOfAnEmptyArchiveHasNoLists() {
        let ui = launch(.empty, mode: "folder")
        defer { ui.app.terminate() }
        startExport(ui)
        let result = ui.element("archiveExport.result")
        XCTAssertTrue(result.waitForExistence(timeout: 60), "no result after the export")
        XCTAssertFalse(ui.element("archiveExport.withoutPDF").exists, "a “Without PDF” list for an empty archive")
        XCTAssertFalse(ui.element("archiveExport.withoutText").exists, "a “Without text” list for an empty archive")
        attach("export-3-result", ui)
        #if os(macOS)
            XCTAssertTrue(ui.element("archiveExport.showInFinder").exists, "no “Show in Finder”")
            ui.assertTextContrast("archiveExport.result", in: self)
            closeSheet(ui)
        #else
            audit("export-result", ui)
        #endif
    }

    /// The progress with Cancel, then the cancellation's line.
    @MainActor
    func testExportProgressAndCancel() {
        let ui = launch(.samples, mode: "hold")
        defer { ui.app.terminate() }
        startExport(ui)
        let progress = ui.element("archiveExport.progress")
        XCTAssertTrue(progress.waitForExistence(timeout: 30), "no progress")
        let cancel = ui.element("archiveExport.cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "no Cancel")
        attach("export-4-progress", ui)
        // Measured, not audited, on both devices: on the iPhone the audit of the running progress could not finish in
        // two runs out of three ("Failed to get matching snapshot", pklnx/dokumentum-legacy#270); the Mac's sheet is not audited (above).
        ui.waitUntilProgressHasANumber(progress, name: "archiveExport.progress")
        ui.assertTextContrast("archiveExport.progress", excludingBottom: UITestApp.progressBarBand, in: self)
        ui.activate("archiveExport.cancel")
        XCTAssertTrue(ui.element("archiveExport.cancelled").waitForExistence(timeout: 30), "no line after Cancel")
        XCTAssertFalse(progress.exists, "the progress stayed after Cancel")
        attach("export-5-cancelled", ui)
        #if os(macOS)
            ui.assertTextContrast("archiveExport.cancelled", in: self)
            closeSheet(ui)
        #else
            audit("export-cancelled", ui)
        #endif
    }

    /// The real export into a folder that does not exist: the failure's lines.
    @MainActor
    func testExportFailure() {
        let ui = launch(.empty, mode: "missing")
        defer { ui.app.terminate() }
        startExport(ui)
        let failed = ui.element("archiveExport.failed")
        XCTAssertTrue(failed.waitForExistence(timeout: 60), "no failure line")
        XCTAssertFalse(ui.element("archiveExport.result").exists, "a result for a failed export")
        // The system's line names the folder that was chosen ("missing"), not the exporter's own `….partial` in it
        // (pklnx/dokumentum-legacy#280); the name is the same in every language.
        let text = [failed.label, failed.value as? String ?? ""].joined(separator: " ")
        XCTAssertTrue(text.contains("missing"), "the failure does not name the chosen folder: \(text)")
        XCTAssertFalse(text.contains(".partial"), "the failure names the exporter's internal folder: \(text)")
        // What VoiceOver reads: both sentences, joined with a space; the combined texts of the children would be joined
        // with a comma ("…werden., Die Datei…", pklnx/dokumentum-legacy#280). Counter-proof: `.accessibilityElement(children: .combine)` in
        // `EndLineStyle` instead of the label → the label holds ".," and the first assertion fails.
        let spoken = failed.label
        // The first sentence of the run's language; with no run language the app follows the Mac's, so either one
        // (pklnx/dokumentum-legacy#383: the test took an unset language for English and failed on a German Mac).
        let firsts = UITestApp.acceptedTexts([
            "de": "Das Archiv konnte nicht exportiert werden.", "en": "The archive could not be exported.",
        ])
        let first = firsts.first { spoken.hasPrefix($0 + " ") }
        XCTAssertFalse(spoken.contains(".,"), "the sentences are joined with a comma: \(spoken)")
        XCTAssertNotNil(first, "the first sentence is not \(firsts) followed by a space: \(spoken)")
        XCTAssertTrue(
            spoken.dropFirst((first?.count ?? 0) + 1).contains("missing"), "the second sentence is missing: \(spoken)")
        attach("export-6-failed", ui)
        #if os(macOS)
            XCTAssertFalse(ui.element("archiveExport.showInFinder").exists, "“Show in Finder” after a failure")
            ui.assertTextContrast("archiveExport.failed", in: self)
            closeSheet(ui)
        #else
            audit("export-failed", ui)
        #endif
    }

    #if os(iOS)
        /// Without the argument "Export Archive" opens the system's folder picker (it runs in another process, but its
        /// elements are in the app's tree); its Cancel closes it without a failure line. No screenshot: it shows the
        /// device's own files.
        @MainActor
        func testExportOpensTheFolderPickerOnIPhone() {
            let ui = UITestApp()
            ui.launch(.empty)
            defer { ui.app.terminate() }
            XCTAssertTrue(
                ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            startExport(ui)
            let cancel = ui.app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Abbrechen"]))
                .firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 30), "no folder picker with a Cancel button")
            cancel.tap()
            XCTAssertTrue(
                ui.element("archiveExport.start").waitForExistence(timeout: 20), "the settings did not come back")
            XCTAssertFalse(ui.element("archiveExport.failed").exists, "a failure line after the picker's Cancel")
            XCTAssertFalse(ui.element("archiveExport.progress").exists, "an export after the picker's Cancel")
        }
    #endif

    #if os(macOS)
        /// Without the argument the command opens the folder panel, with the export's own button and message; Esc
        /// closes it without a sheet. The import's ⌘O still opens its files panel (each panel belongs to a view of its
        /// own).
        @MainActor
        func testExportOpensTheFolderPanelOnMac() {
            let ui = UITestApp()
            ui.launch(.empty)
            defer { ui.app.terminate() }
            XCTAssertTrue(
                ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            clickExportMenuItem(ui, screenshot: false)
            let panel = ui.app.sheets.firstMatch
            XCTAssertTrue(panel.waitForExistence(timeout: 20), "no folder panel")
            // Only the panel's own button and message, never the panel: it shows the Mac's own files.
            let confirm = panel.buttons.matching(
                NSPredicate(format: "title IN %@ OR label IN %@", Self.exportTitles, Self.exportTitles)
            ).firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 10), "the panel's button is not “Export”")
            attachElement(confirm, "export-1b-panel-button")
            let message = panel.staticTexts.matching(
                NSPredicate(format: "value IN %@ OR label IN %@", Self.panelMessages, Self.panelMessages)
            ).firstMatch
            XCTAssertTrue(message.waitForExistence(timeout: 10), "the panel does not show the export's message")
            attachElement(message, "export-1c-panel-message")
            ui.app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(panel.waitForNonExistence(timeout: 10), "the folder panel stayed open")
            XCTAssertFalse(ui.element("archiveExport.sheet").exists, "a sheet after the panel was cancelled")

            ui.app.typeKey("o", modifierFlags: .command)
            let filesPanel = ui.app.sheets.firstMatch
            XCTAssertTrue(filesPanel.waitForExistence(timeout: 20), "⌘O opened no files panel")
            XCTAssertFalse(
                filesPanel.buttons.matching(NSPredicate(format: "title IN %@", Self.exportTitles)).firstMatch.exists,
                "the import's files panel has the export's button")
            ui.app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(filesPanel.waitForNonExistence(timeout: 10), "the files panel stayed open")
        }

        /// One export for the whole app (pklnx/dokumentum-legacy#280): a second window shows the running export's sheet too, with the note that
        /// it did not start it, the File menu item is off, and "Done" in one window closes the result in both. The
        /// first window starts the export (`hold` needs no panel); `⌘N` opens the second window, which is in front and
        /// whose sheet and buttons need no click to raise it, whatever place macOS gives it. Counter-proofs: remove
        /// `ArchiveExportPresenter` → one sheet, the first count fails; always pass `startedInThisWindow: true` → no
        /// note; always `false` → two notes; `!startedHere` → the note is in the window that started the export, and
        /// "the window that started the export has the note" fails; remove `.onChange` in `ArchiveExportSheet` → one
        /// sheet stays after "Done".
        ///
        /// Then the File menu acts on the key window (pklnx/dokumentum-legacy#353): round 2 starts the next export from the second window,
        /// which is key, and its note is in the first; round 3 raises the first window and starts the next one there,
        /// and its note is in the second. Counter-proofs: `ArchiveExportAction.==` always `true` → the menu keeps the
        /// first window's closure, and round 2 fails ("the window that did not start the export has no note"); remove
        /// `startedHere = false` from `ArchiveExportWindowState.sheetDismissed` → both windows think they started the
        /// export, and round 2 fails ("the note is not in one window only"). Cancel and Done in these rounds are
        /// clicked app-wide (`ui.activate`): a window can come to the front when its sheet appears, so the other
        /// window can lie over the key window's button, and a click in the key window then finds the other window.
        @MainActor
        func testSecondWindowShowsTheExportAndDoneClosesBoth() {
            let ui = launch(.empty, mode: "hold")
            defer { ui.app.terminate() }
            let startingWindow = ui.app.windows["library-AppWindow-1"]
            XCTAssertTrue(startingWindow.exists, "no first window")
            clickExportMenuItem(ui, screenshot: false)
            waitForCount(ui, "archiveExport.sheet", is: 1, "the export's sheet is not in the first window")

            // The new window is the second one, `library-AppWindow-2`, and in front. By identifier, not by position:
            // the windows' order in the query changes while they show sheets.
            ui.app.typeKey("n", modifierFlags: .command)
            waitForCount(of: ui.app.windows.matching(NSPredicate(value: true)), is: 2, "no second window")
            let otherWindow = ui.app.windows["library-AppWindow-2"]
            XCTAssertTrue(otherWindow.exists, "the new window is not the second one")
            waitForCount(ui, "archiveExport.sheet", is: 2, "the export's sheet is not in both windows")
            waitForCount(ui, "archiveExport.progress", is: 2, "the progress is not in both windows")
            waitForCount(ui, "archiveExport.running", is: 1, "the note is not in the other window only")
            XCTAssertEqual(
                startingWindow.descendants(matching: .any).matching(identifier: "archiveExport.running").count, 0,
                "the window that started the export has the note")
            // The second window is the one in front, so its note is not covered by a window.
            ui.assertTextContrast("archiveExport.running", in: self)
            attachElement(otherWindow, "export-7-second-window")
            assertExportMenuItemIsOff(ui)

            activate("archiveExport.cancel", in: otherWindow)
            waitForCount(ui, "archiveExport.cancelled", is: 2, "the cancellation is not in both windows")
            XCTAssertEqual(count(ui, "archiveExport.running"), 0, "the note stayed after the export ended")
            activate("archiveExport.done", in: otherWindow)
            waitForCount(ui, "archiveExport.sheet", is: 0, "“Done” did not close the sheet in both windows")

            // Round 2: the second window is key and starts the next export; the first shows the note.
            clickExportMenuItem(ui, screenshot: false)
            waitForCount(ui, "archiveExport.sheet", is: 2, "round 2: the export's sheet is not in both windows")
            waitForCount(ui, "archiveExport.running", is: 1, "round 2: the note is not in one window only")
            XCTAssertEqual(
                notes(in: startingWindow), 1, "round 2: the window that did not start the export has no note")
            XCTAssertEqual(notes(in: otherWindow), 0, "round 2: the key window, which started the export, has the note")
            ui.activate("archiveExport.cancel")
            waitForCount(ui, "archiveExport.cancelled", is: 2, "round 2: the cancellation is not in both windows")
            ui.activate("archiveExport.done")
            waitForCount(ui, "archiveExport.sheet", is: 0, "round 2: “Done” did not close the sheet in both windows")

            // Round 3: the first window is raised and starts the next export; the second shows the note.
            raise(startingWindow, over: otherWindow, ui)
            clickExportMenuItem(ui, screenshot: false)
            waitForCount(ui, "archiveExport.sheet", is: 2, "round 3: the export's sheet is not in both windows")
            waitForCount(ui, "archiveExport.running", is: 1, "round 3: the note is not in one window only")
            XCTAssertEqual(
                notes(in: startingWindow), 0, "round 3: the key window, which started the export, has the note")
            XCTAssertEqual(notes(in: otherWindow), 1, "round 3: the window that did not start the export has no note")
            ui.activate("archiveExport.cancel")
            waitForCount(ui, "archiveExport.cancelled", is: 2, "round 3: the cancellation is not in both windows")
            ui.activate("archiveExport.done")
            waitForCount(ui, "archiveExport.sheet", is: 0, "round 3: “Done” did not close the sheet in both windows")
        }

        /// ⌘O and File › Import Archive… act on the key window (pklnx/dokumentum-legacy#353), not on the first window that used them. A
        /// second window (⌘N) is key: ⌘O opens the files panel in it, and in the first window nothing. Then the second
        /// window imports an archive and "Done" closes it; the first window is raised and the next Import Archive…
        /// shows its sheet there, not in the second. Counter-proofs: `ImportActions.==` always `true` → "the files
        /// panel is not in the key window"; `ArchiveImportAction.==` always `true` (with the ⌘O step in front) →
        /// "the import's sheet is not in the key window (first)". No screenshot: the panel shows the Mac's files.
        @MainActor
        func testImportShortcutAndImportArchiveActOnTheKeyWindow() {
            let ui = UITestApp()
            ui.launch(.empty, extraArguments: ["-UITestArchiveExport", "hold", "-UITestArchiveImport", "plain"])
            defer { ui.app.terminate() }
            XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            let firstWindow = ui.app.windows["library-AppWindow-1"]
            XCTAssertTrue(firstWindow.exists, "no first window")
            ui.app.typeKey("n", modifierFlags: .command)
            waitForCount(of: ui.app.windows.matching(NSPredicate(value: true)), is: 2, "no second window")
            let secondWindow = ui.app.windows["library-AppWindow-2"]
            XCTAssertTrue(secondWindow.exists, "the new window is not the second one")

            // ⌘O: the files panel is a sheet of the key window.
            ui.app.typeKey("o", modifierFlags: .command)
            XCTAssertTrue(ui.app.sheets.firstMatch.waitForExistence(timeout: 20), "⌘O opened no files panel")
            XCTAssertEqual(secondWindow.sheets.count, 1, "the files panel is not in the key window")
            XCTAssertEqual(firstWindow.sheets.count, 0, "the files panel is in the other window")
            ui.app.typeKey(.escape, modifierFlags: [])
            waitForCount(of: ui.app.sheets, is: 0, "Esc did not close the files panel")

            // Import Archive… in the second window, to the end.
            ui.clickFileMenuItem(FileMenu.importArchive)
            XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary")
            XCTAssertEqual(archiveImportSheets(in: secondWindow), 1, "the import's sheet is not in the key window")
            XCTAssertEqual(archiveImportSheets(in: firstWindow), 0, "the import's sheet is in the other window")
            ui.activate("archiveImport.confirm")
            XCTAssertTrue(
                ui.element("archiveImport.result").waitForExistence(timeout: 60), "no result after the import")
            ui.activate("archiveImport.done")
            waitForCount(ui, "archiveImport.sheet", is: 0, "“Done” did not close the import's sheet")

            // The next one from the first window, raised.
            raise(firstWindow, over: secondWindow, ui)
            ui.clickFileMenuItem(FileMenu.importArchive)
            XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no second summary")
            XCTAssertEqual(
                archiveImportSheets(in: firstWindow), 1, "the import's sheet is not in the key window (first)")
            XCTAssertEqual(archiveImportSheets(in: secondWindow), 0, "the import's sheet is in the other window")
        }

        /// File › Import Documents… (⌘O) and File › Import Archive… are off while the export's sheet is up (pklnx/dokumentum-legacy#350): while
        /// the export runs and while its end is shown, and on again after "Done". Under the sheet ⌘O's panel was lost
        /// and left the window's files panel stuck, and an archive import started unseen behind the sheet. After "Done"
        /// ⌘O opens the files panel; Esc closes it. Counter-proofs: `ImportCommands` without
        /// `|| transfer?.isExportShown == true` → "Import Documents… is on while the export runs";
        /// `ArchiveImportMenuItem` back to `isExportRunning` → "Import Archive… is on with the export's end shown".
        @MainActor
        func testImportItemsAreOffWhileTheExportsSheetIsUp() {
            let ui = UITestApp()
            ui.launch(.empty, extraArguments: ["-UITestArchiveExport", "hold", "-UITestArchiveImport", "plain"])
            defer { ui.app.terminate() }
            XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            ui.clickFileMenuItem(FileMenu.exportArchive)
            XCTAssertTrue(ui.element("archiveExport.progress").waitForExistence(timeout: 30), "no progress")
            ui.assertFileMenuItems(Self.importItems, areOn: false, "while the export runs")

            ui.activate("archiveExport.cancel")
            XCTAssertTrue(ui.element("archiveExport.cancelled").waitForExistence(timeout: 30), "no line after Cancel")
            ui.assertFileMenuItems(Self.importItems, areOn: false, "with the export's end shown")

            // The sheet's default button is the accent's fill under a white label, whatever the system accent (pklnx/dokumentum-legacy#458).
            ui.assertFilledButton("archiveExport.done", in: self)
            ui.activate("archiveExport.done")
            XCTAssertTrue(
                ui.element("archiveExport.sheet").waitForNonExistence(timeout: 10), "the export sheet stayed open")
            ui.assertFileMenuItems(Self.importItems, areOn: true, "after Done")
            ui.app.typeKey("o", modifierFlags: .command)
            let filesPanel = ui.app.sheets.firstMatch
            XCTAssertTrue(filesPanel.waitForExistence(timeout: 20), "⌘O opened no files panel after Done")
            ui.app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(filesPanel.waitForNonExistence(timeout: 10), "the files panel stayed open")
        }

        /// How many notes "An export is already running." `window` shows.
        @MainActor
        private func notes(in window: XCUIElement) -> Int {
            window.descendants(matching: .any).matching(identifier: "archiveExport.running").count
        }

        /// How many import sheets `window` shows.
        @MainActor
        private func archiveImportSheets(in window: XCUIElement) -> Int {
            window.descendants(matching: .any).matching(identifier: "archiveImport.sheet").count
        }

        /// The export's sheet is the outermost presentation of a window (pklnx/dokumentum-legacy#280, D-B1): a window that shows the import's
        /// result keeps it when another window starts an export, and shows the export's sheet after the import's "Done".
        /// With `ArchiveExportWindow` above `ArchiveImportWindow` in `LibraryRootView` SwiftUI closes the import's sheet
        /// when the export starts, and its `onDismiss` clears the result for the app. Counter-proof: that order → the
        /// import's sheet is gone ("the import's sheet was closed by the export in the other window").
        @MainActor
        func testExportInAnotherWindowWaitsBehindTheImportsResult() {
            let ui = UITestApp()
            ui.launch(.empty, extraArguments: ["-UITestArchiveExport", "hold", "-UITestArchiveImport", "plain"])
            defer { ui.app.terminate() }
            XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            // Window 1 imports and keeps the result on screen.
            ui.clickFileMenuItem(FileMenu.importArchive)
            XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary")
            ui.activate("archiveImport.confirm")
            XCTAssertTrue(
                ui.element("archiveImport.result").waitForExistence(timeout: 60), "no result after the import")
            let firstWindow = ui.app.windows["library-AppWindow-1"]
            XCTAssertTrue(
                firstWindow.descendants(matching: .any).matching(identifier: "archiveImport.sheet").firstMatch.exists,
                "the first window does not show the import")

            // Window 2 starts the export.
            ui.app.typeKey("n", modifierFlags: .command)
            waitForCount(of: ui.app.windows.matching(NSPredicate(value: true)), is: 2, "no second window")
            let startingWindow = ui.app.windows["library-AppWindow-2"]
            XCTAssertTrue(startingWindow.exists, "the new window is not the second one")
            ui.clickFileMenuItem(FileMenu.exportArchive)
            XCTAssertTrue(
                startingWindow.descendants(matching: .any).matching(identifier: "archiveExport.progress").firstMatch
                    .waitForExistence(timeout: 30),
                "the export's sheet is not in the second window")
            // allow-wait: a sheet that SwiftUI closes has no signal to wait for; the import's sheet stays, the export waits.
            Thread.sleep(forTimeInterval: 2)
            XCTAssertEqual(
                count(ui, "archiveImport.sheet"), 1, "the import's sheet was closed by the export in the other window")
            XCTAssertEqual(count(ui, "archiveExport.sheet"), 1, "the export's sheet came over the import's sheet")

            // "Done" in window 1, raised first: the export's sheet appears there.
            raise(firstWindow, over: startingWindow, ui)
            activate("archiveImport.done", in: firstWindow)
            waitForCount(ui, "archiveImport.sheet", is: 0, "“Done” did not close the import's sheet")
            waitForCount(ui, "archiveExport.sheet", is: 2, "the export's sheet did not appear after the import's")

            raise(startingWindow, over: firstWindow, ui)
            activate("archiveExport.cancel", in: startingWindow)
            waitForCount(ui, "archiveExport.cancelled", is: 2, "the cancellation is not in both windows")
            activate("archiveExport.done", in: startingWindow)
            waitForCount(ui, "archiveExport.sheet", is: 0, "“Done” did not close the sheet in both windows")
        }

        /// Raises `window` above `other` without relying on where macOS put the windows or on the saved frame: clicks
        /// a place of its title bar that `other` does not cover, by the two frames. If `other` covers the whole title
        /// bar, ⌘` moves the focus to the next window.
        @MainActor
        private func raise(
            _ window: XCUIElement, over other: XCUIElement, _ ui: UITestApp, file: StaticString = #filePath,
            line: UInt = #line
        ) {
            XCTAssertTrue(
                window.waitForExistence(timeout: 20), "the window to raise does not exist", file: file, line: line)
            let frame = window.frame
            for step in 1...9 {
                let fraction = CGFloat(step) / 10
                if !other.frame.contains(CGPoint(x: frame.minX + frame.width * fraction, y: frame.minY + 10)) {
                    window.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0))
                        .withOffset(CGVector(dx: 0, dy: 10)).click()
                    return
                }
            }
            ui.app.typeKey("`", modifierFlags: .command)
        }

        /// Clicks the element with `identifier` inside `window`, not the first one of the app.
        @MainActor
        private func activate(
            _ identifier: String, in window: XCUIElement, file: StaticString = #filePath, line: UInt = #line
        ) {
            let element = window.descendants(matching: .any).matching(identifier: identifier).firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: 20), "\(identifier) did not appear", file: file, line: line)
            element.click()
        }

        /// The two import items of the File menu, off while the export's sheet is up (pklnx/dokumentum-legacy#350).
        private static let importItems = [FileMenu.importDocuments, FileMenu.importArchive]

        /// The panel's button and message as the catalog has them, in English and German.
        private static let exportTitles = ["Export", "Exportieren"]
        private static let panelMessages = [
            "Choose where to save the archive.",
            "Wähle den Speicherort für das Archiv.",
        ]
    #endif

    // MARK: - Steps

    @MainActor
    private func launch(_ store: UITestApp.Store, mode: String) -> UITestApp {
        let ui = UITestApp()
        ui.launch(store, extraArguments: ["-UITestArchiveExport", mode])
        XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
        return ui
    }

    /// Mac: File › Export Archive…; iPhone: Settings › Export Archive, scrolled into view.
    @MainActor
    private func startExport(_ ui: UITestApp, menuScreenshot: Bool = false) {
        #if os(macOS)
            clickExportMenuItem(ui, screenshot: menuScreenshot)
            XCTAssertTrue(ui.element("archiveExport.sheet").waitForExistence(timeout: 20), "no export sheet")
        #else
            let back = ui.app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(back.waitForExistence(timeout: 10), "no back button")
            back.tap()
            ui.activate("settings.open")
            XCTAssertTrue(ui.element("settings").waitForExistence(timeout: 20), "the settings did not open")
            let start = ui.element("archiveExport.start")
            for _ in 0..<16 where !(start.exists && start.isHittable) {
                ui.element("settings").swipeUp(velocity: .slow)
            }
            XCTAssertTrue(start.waitForExistence(timeout: 10), "no “Export Archive” in the settings")
            // Just below the navigation bar, as `LibrarySmokeTests` does with the "Reminders" section (pklnx/dokumentum-legacy#224): no row
            // of the section above lies under the translucent bar, which the audit fails ("Contrast failed"), and the
            // section stands high enough for the audit's larger text sizes (at the sheet's foot it reported the button
            // "Text clipped" and its Dynamic Type "unsupported").
            scroll(start, toTop: ui.app.navigationBars.firstMatch.frame.maxY + 60, in: ui.element("settings"))
            if menuScreenshot { ui.attachWindowScreenshot("export-1-settings", to: self) }
            start.tap()
        #endif
    }

    #if os(macOS)
        /// Opens the File menu and clicks Export Archive…; with `screenshot`, the open menu's own pixels.
        @MainActor
        private func clickExportMenuItem(_ ui: UITestApp, screenshot: Bool) {
            ui.clickFileMenuItem(FileMenu.exportArchive) { fileMenu in
                if screenshot { self.attachElement(fileMenu.menus.firstMatch, "export-1-menu") }
            }
        }

        @MainActor
        private func count(_ ui: UITestApp, _ identifier: String) -> Int {
            ui.app.descendants(matching: .any).matching(identifier: identifier).count
        }

        /// Waits for the number of elements with this identifier.
        @MainActor
        private func waitForCount(
            _ ui: UITestApp, _ identifier: String, is expected: Int, _ message: String,
            file: StaticString = #filePath, line: UInt = #line
        ) {
            waitForCount(
                of: ui.app.descendants(matching: .any).matching(identifier: identifier), is: expected,
                "\(message) (\(count(ui, identifier)) of \(expected))", file: file, line: line)
        }

        @MainActor
        private func waitForCount(
            of query: XCUIElementQuery, is expected: Int, _ message: String, file: StaticString = #filePath,
            line: UInt = #line
        ) {
            let reached = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in MainActor.assumeIsolated { query.count == expected } }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 30), .completed, message, file: file, line: line)
        }

        /// File › Export Archive… is disabled while the export runs.
        @MainActor
        private func assertExportMenuItemIsOff(_ ui: UITestApp) {
            ui.assertFileMenuItems([FileMenu.exportArchive], areOn: false, "while the export runs")
        }

        @MainActor
        private func closeSheet(_ ui: UITestApp) {
            ui.activate("archiveExport.done")
            XCTAssertTrue(
                ui.element("archiveExport.sheet").waitForNonExistence(timeout: 10), "the export sheet stayed open")
        }
    #endif

    #if os(iOS)
        /// Drags the list so `element`'s top lies at `top` (`LibrarySmokeTests.scroll`).
        @MainActor
        private func scroll(_ element: XCUIElement, toTop top: CGFloat, in list: XCUIElement) {
            let delta = element.frame.minY - top
            guard abs(delta) > 8 else { return }
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: delta > 0 ? 0.8 : 0.3))
            start.press(
                forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -delta)), withVelocity: .slow,
                thenHoldForDuration: 0.5)
        }

        /// "Export Archive" just below the navigation bar, brought back first if the form has dropped it (pklnx/dokumentum-legacy#280).
        @MainActor
        private func scrollBackToStart(_ ui: UITestApp) {
            revealStart(ui)
            for _ in 0..<3 {
                scroll(
                    ui.element("archiveExport.start"), toTop: ui.app.navigationBars.firstMatch.frame.maxY + 60,
                    in: ui.element("settings"))
            }
        }

        /// Scrolls the settings up until "Export Archive" exists again (pklnx/dokumentum-legacy#280). After `reveal` of a list's row the form
        /// has dropped the button from its tree: at AccessibilityXXXL the long result lies between them, and a lazy
        /// form creates only the rows near the visible part. At that size a swipe in the middle starts on the compact
        /// time picker of the reminders and does not scroll, so the drag runs along the left margin (pklnx/dokumentum-legacy#306,
        /// `ArchiveImportSmokeTests.reveal`).
        @MainActor
        private func revealStart(_ ui: UITestApp) {
            let start = ui.element("archiveExport.start")
            let large = UITestApp.contentSize?.hasPrefix("Accessibility") == true
            for _ in 0..<(large ? 30 : 16) where !start.exists {
                if large {
                    let window = ui.app.windows.firstMatch
                    let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.2))
                    from.press(
                        forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 0, dy: window.frame.height * 0.66)),
                        withVelocity: .slow, thenHoldForDuration: 0.4)
                } else {
                    ui.element("settings").swipeDown(velocity: .slow)
                }
            }
            XCTAssertTrue(start.exists, "“Export Archive” did not come back into the settings")
        }

        /// Scrolls the settings until `element` is in view.
        @MainActor
        private func reveal(_ element: XCUIElement, _ ui: UITestApp) {
            for _ in 0..<16 where !(element.exists && element.isHittable) {
                ui.element("settings").swipeUp(velocity: .slow)
            }
        }
    #endif

    /// The iPhone's audit of the export's own elements (`archiveExport.*`; the settings' other sections are audited by
    /// `LibrarySmokeTests` in their own positions), going on after a failing issue so its `audit-<name>` attachment
    /// lists every issue by identifier (a failure still fails the test).
    ///
    /// "Export Archive" is measured first: its contrast is accepted in the audit (`UITestApp.acceptedAuditIssues`).
    @MainActor
    private func audit(_ name: String, _ ui: UITestApp) {
        // At rest first: with the import's row below it (pklnx/dokumentum-legacy#283), "Export Archive" was reported "Contrast nearly
        // passed" in an audit that ran while the rows still changed after Cancel.
        XCTAssertTrue(ui.waitUntilWindowSettles(), "the settings did not come to rest before the audit")
        ui.assertTextContrast("archiveExport.start", in: self)
        continueAfterFailure = true
        defer { continueAfterFailure = false }
        ui.auditAccessibility(name, in: self, scope: ["archiveExport."])
    }

    /// The app's window (on the Mac with the export sheet over it).
    @MainActor
    private func attach(_ name: String, _ ui: UITestApp) {
        ui.attachWindowScreenshot(name, to: self)
    }

    @MainActor
    private func attachElement(_ element: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = UITestApp.attachmentName(name)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
