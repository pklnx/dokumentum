import XCTest

/// The Mac's menu commands on the sample documents (`-UITestSeed`, in memory; plan of pklnx/dokumentum-legacy#3, part 5, PQ15): Go
/// (⌘1-⌘3, ⌘4 for Deadlines, pklnx/dokumentum-legacy#12 part 2a, and ⌘5 for Favorites, pklnx/dokumentum-legacy#14 part 3), Document › Show Info (⌘I), Edit › Move to Trash (⌘⌫) and File › Empty Trash… (⌘⇧⌫), through the real
/// menu bar's key equivalents. It includes reviewer B's ⌘⌫ probe of pklnx/dokumentum-legacy#67 (#15): ⌘⌫ in the title field edits only
/// the text. The File menu's three items that open a panel are off while the window shows a sheet or an alert (pklnx/dokumentum-legacy#368).
final class MenuCommandsSmokeTests: XCTestCase {
    // The identifiers and fixed IDs of the app (`AccessibilityID`, `FixtureCatalog`); a UI test cannot see the
    // app's code. Sample data, the same in every language.
    private static func documentRow(_ number: Int) -> String {
        "documentList.row." + String(format: "5EED0000-0000-4000-8000-%012d", number)
    }

    /// Account statement: not in the Inbox, so only All Documents lists it.
    private static let accountStatement = 4
    /// Medical invoice: an overdue deadline, so Deadlines lists it; the electricity bill (1) has none.
    private static let medicalInvoice = 2
    /// The two favorites (pklnx/dokumentum-legacy#14, part 3).
    private static let electricityBill = 1
    private static let carInsurance = 7

    override func setUp() {
        continueAfterFailure = false
    }

    #if os(macOS)
        @MainActor
        func testMenuCommandsOnMac() {
            let ui = UITestApp()
            ui.launch()
            defer { ui.app.terminate() }
            XCTAssertTrue(
                ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            let row = ui.element(Self.documentRow(Self.accountStatement))
            XCTAssertFalse(row.exists, "the start list is not the Inbox")

            // ⌘2: All Documents.
            ui.app.typeKey("2", modifierFlags: .command)
            XCTAssertTrue(row.waitForExistence(timeout: 10), "⌘2 did not list all documents")
            ui.activate(Self.documentRow(Self.accountStatement))
            XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
            ui.attachWindowScreenshot("1-all-documents", to: self)

            // ⌘I: the info panel. ⌘⌫ in its title field deletes the text before the cursor, and nothing else.
            ui.app.typeKey("i", modifierFlags: .command)
            let title = ui.element("documentInfo.title")
            XCTAssertTrue(title.waitForExistence(timeout: 20), "⌘I opened no info panel")
            let storedTitle = title.value as? String ?? ""
            XCTAssertFalse(storedTitle.isEmpty, "the title field is empty")
            title.click()
            title.typeKey(.rightArrow, modifierFlags: .command)
            title.typeKey(.delete, modifierFlags: .command)
            let emptied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == ''"), object: title)
            XCTAssertEqual(
                XCTWaiter.wait(for: [emptied], timeout: 10), .completed,
                "⌘⌫ did not edit the title: \(String(describing: title.value))")
            XCTAssertTrue(row.exists, "⌘⌫ in the title field trashed the document")
            XCTAssertTrue(ui.element("documentDetail.pdf").exists, "⌘⌫ in the title field closed the document")
            ui.attachWindowScreenshot("2-title-field-command-delete", to: self)
            // The stored title again, saved with Return: the field's edit leaves the data as it was.
            title.typeText(storedTitle + "\r")
            XCTAssertEqual(title.value as? String, storedTitle)

            // ⌘⌫ with the focus in the list: the open document goes to the trash, and the info panel closes.
            ui.activate(Self.documentRow(Self.accountStatement))
            ui.app.typeKey(.delete, modifierFlags: .command)
            XCTAssertTrue(row.waitForNonExistence(timeout: 20), "⌘⌫ did not trash the document")
            XCTAssertTrue(title.waitForNonExistence(timeout: 10), "the info panel stayed open")

            // ⌘3: the Trash, which lists it.
            ui.app.typeKey("3", modifierFlags: .command)
            XCTAssertTrue(row.waitForExistence(timeout: 10), "⌘3 did not show the document in the trash")
            XCTAssertTrue(ui.element("trash.empty").exists, "⌘3 did not open the trash")
            ui.attachWindowScreenshot("3-trash", to: self)

            // ⌘⇧⌫ asks first; Cancel keeps the document.
            ui.app.typeKey(.delete, modifierFlags: [.command, .shift])
            XCTAssertTrue(ui.element("trash.empty.confirm").waitForExistence(timeout: 10), "⌘⇧⌫ did not ask")
            ui.attachWindowScreenshot("4-empty-trash-asks", to: self)
            ui.activate("trash.empty.cancel")
            XCTAssertTrue(
                ui.element("trash.empty.confirm").waitForNonExistence(timeout: 10), "the confirmation stayed open")
            XCTAssertTrue(row.exists, "Cancel deleted the document")

            // ⌘1: back to the Inbox, without it.
            ui.app.typeKey("1", modifierFlags: .command)
            XCTAssertTrue(
                ui.element(Self.documentRow(1)).waitForExistence(timeout: 10), "⌘1 did not show the Inbox")
            XCTAssertFalse(row.exists)

            // ⌘4: Deadlines, with the medical invoice and without the electricity bill; the trashed account statement
            // is not there either.
            ui.app.typeKey("4", modifierFlags: .command)
            XCTAssertTrue(
                ui.element(Self.documentRow(1)).waitForNonExistence(timeout: 10), "⌘4 did not leave the Inbox")
            XCTAssertTrue(
                ui.element(Self.documentRow(Self.medicalInvoice)).waitForExistence(timeout: 10),
                "⌘4 did not show Deadlines")
            XCTAssertFalse(row.exists, "a trashed document in Deadlines")
            ui.attachWindowScreenshot("5-deadlines", to: self)

            // ⌘5: Favorites, the electricity bill and the car insurance, without the medical invoice.
            ui.app.typeKey("5", modifierFlags: .command)
            XCTAssertTrue(
                ui.element(Self.documentRow(Self.medicalInvoice)).waitForNonExistence(timeout: 10),
                "⌘5 did not leave Deadlines")
            XCTAssertTrue(
                ui.element(Self.documentRow(Self.electricityBill)).waitForExistence(timeout: 10),
                "⌘5 did not show Favorites")
            XCTAssertTrue(ui.element(Self.documentRow(Self.carInsurance)).exists, "the car insurance is not a favorite")
            ui.attachWindowScreenshot("6-favorites", to: self)
        }

        /// File › Import Documents… (⌘O), Import Archive… and Export Archive… are off while the window shows a sheet or
        /// an alert, or a panel (pklnx/dokumentum-legacy#368, pklnx/dokumentum-legacy#383): the photo cleanup ("+" › Photos…, `-UITestCleanupSynthetic`), the archive
        /// import's result (`-UITestArchiveImport lists`, which also moves the scanned receipt to the Trash), the Empty
        /// Trash… confirmation (an alert) and the files panel ⌘O opens (the last row; the export's folder panel is the
        /// same sheet, which this test does not open, and the import's is not reachable with `lists`). Each of the
        /// first three rows presses ⌘O under the sheet first: a files panel asked for there was lost and left the
        /// window's files panel stuck (measured in the plan of pklnx/dokumentum-legacy#368). After the sheet closes the three items are on
        /// again, and ⌘O opens the files panel; Esc closes it. The import's result is the second row because under its
        /// summary Export Archive… is off anyway (`isImportBusy`). Rows 2 and 3 also fail on their own, with
        /// `continueAfterFailure = true`, and so does the files panel's. Counter-proofs: `ImportCommands`,
        /// `ArchiveImportMenuItem` or `ArchiveExportCommands` without `|| showsSheet == true` → "“Import Documents…” is
        /// on while the window shows the photo cleanup" (and the same line for the other two, and
        /// "“Import Documents…” is on while the files panel is up" for the last row, which holds when that row runs
        /// on its own; in the full test the lost panel fails first); without the menu checks and
        /// `ImportCommands`' condition → "⌘O opened no files panel after the photo cleanup closed".
        @MainActor
        func testPanelItemsAreOffWhileTheWindowShowsASheet() {
            let ui = UITestApp()
            ui.launch(extraArguments: ["-UITestCleanupSynthetic", "YES", "-UITestArchiveImport", "lists"])
            defer { ui.app.terminate() }
            XCTAssertTrue(
                ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")

            ui.activate("import.menu")
            ui.activate("import.photos")
            XCTAssertTrue(ui.element("cleanup.page").waitForExistence(timeout: 30), "the cleanup did not open")
            assertPanelItemsAreOff(ui, while: "the photo cleanup") {
                ui.activate("cleanup.cancel")
                XCTAssertTrue(
                    ui.element("cleanup.page").waitForNonExistence(timeout: 10), "the cleanup stayed after Cancel")
            }

            ui.clickFileMenuItem(FileMenu.importArchive)
            XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary")
            ui.activate("archiveImport.confirm")
            XCTAssertTrue(
                ui.element("archiveImport.result").waitForExistence(timeout: 60), "no result after the import")
            assertPanelItemsAreOff(ui, while: "the import's result") {
                ui.activate("archiveImport.done")
                XCTAssertTrue(
                    ui.element("archiveImport.sheet").waitForNonExistence(timeout: 10),
                    "the import's sheet stayed after Done")
            }

            ui.app.typeKey(.delete, modifierFlags: [.command, .shift])
            XCTAssertTrue(ui.element("trash.empty.confirm").waitForExistence(timeout: 10), "⌘⇧⌫ did not ask")
            assertPanelItemsAreOff(ui, while: "the Empty Trash… confirmation") {
                ui.activate("trash.empty.cancel")
                XCTAssertTrue(
                    ui.element("trash.empty.confirm").waitForNonExistence(timeout: 10),
                    "the confirmation stayed after Cancel")
            }

            // No sheet now: the files panel itself. The window shows none, so only the panel turns the items off.
            ui.app.typeKey("o", modifierFlags: .command)
            let filesPanel = ui.app.sheets.firstMatch
            XCTAssertTrue(filesPanel.waitForExistence(timeout: 20), "⌘O opened no files panel")
            ui.assertFileMenuItems(FileMenu.panelItems, areOn: false, "while the files panel is up")
            ui.app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(filesPanel.waitForNonExistence(timeout: 10), "the files panel stayed open")
            ui.assertFileMenuItems(FileMenu.panelItems, areOn: true, "after the files panel closed")
        }

        /// With `name` on screen: ⌘O, then the three panel items are off. `close` closes it; then they are on, and ⌘O
        /// opens the files panel, which Esc closes.
        @MainActor
        private func assertPanelItemsAreOff(
            _ ui: UITestApp, while name: String, close: () -> Void, file: StaticString = #filePath, line: UInt = #line
        ) {
            ui.app.typeKey("o", modifierFlags: .command)
            ui.assertFileMenuItems(
                FileMenu.panelItems, areOn: false, "while the window shows \(name)", file: file, line: line)
            close()
            XCTAssertTrue(
                ui.app.sheets.firstMatch.waitForNonExistence(timeout: 10), "a sheet is left after \(name) closed",
                file: file, line: line)
            ui.assertFileMenuItems(FileMenu.panelItems, areOn: true, "after \(name) closed", file: file, line: line)
            ui.app.typeKey("o", modifierFlags: .command)
            let filesPanel = ui.app.sheets.firstMatch
            XCTAssertTrue(
                filesPanel.waitForExistence(timeout: 20), "⌘O opened no files panel after \(name) closed", file: file,
                line: line)
            ui.app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(
                filesPanel.waitForNonExistence(timeout: 10), "the files panel stayed open", file: file, line: line)
        }
    #endif
}
