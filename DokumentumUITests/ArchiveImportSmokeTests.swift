import XCTest

/// The backup import (pklnx/dokumentum-legacy#268, part 2): File › Import Archive… on the Mac, Settings › Import Archive on the iPhone.
/// `-UITestArchiveImport <mode>` (Debug builds, in-memory stores) imports an archive folder the app itself exported
/// into its own temporary directory, without the system's folder picker, which shows the device's own files: `plain`
/// is the samples' archive, `lists` one that fills every list of the result and makes the summary warn, `blocked`
/// the gate before iCloud has synced, `hold` the import's progress (2 of 9) until Cancel, `checking` the check's
/// progress until Cancel, `unresolved` a folder that lacks a tag its documents carry, `failed` and `cancelledLists`
/// the real import of `lists` whose report ends failed or cancelled, and `empty`, `partial`, `newer` and
/// `unreadable` the four folders the check refuses. The check and the import are the real ones except in `hold`
/// (the import) and `checking` (the check). Without the argument, the Mac's command opens the folder panel and
/// the iPhone's row the folder picker.
///
/// Screenshots (`import-*`) are of the app's window, and of the Mac's open File menu and the panel's own button and
/// message alone, for the maintainer's string check; the texts are measured for contrast on both devices (the Mac's
/// sheet is not audited: an audit of a sheet covers the window it dims), and the iPhone's summary and result with
/// their lists are audited (`audit`).
final class ArchiveImportSmokeTests: XCTestCase {
    // The identifiers and fixed IDs of the app (`AccessibilityID`, `FixtureCatalog`, `UITestArchiveImport`); a UI
    // test cannot see the app's code. Sample data, the same in every language.
    private static func sampleID(_ number: Int) -> String {
        String(format: "5EED0000-0000-4000-8000-%012d", number)
    }

    /// What `lists` adds: `5EED0007-…`.
    private static func extraID(_ number: Int) -> String {
        String(format: "5EED0007-0000-4000-8000-%012d", number)
    }

    #if os(iOS)
        /// The floor for a list's heading on the iPhone. The headings are the system's own section headers (the app
        /// sets no colour on them), which measure 3.29:1 in light (#85858b on #f2f2f7, iOS 27.0, 2026-11-17): below
        /// the 4.5:1 of the app's own texts, so the floor only catches a heading that gets fainter than the system's.
        private static let headingMinimum = 3.0
        /// The existing correspondent "Stadtwerke Musterstadt" among the records an import of `lists` uses.
        private static let stadtwerkeRow = "archiveImport.usedCorrespondents.5EED0002-0000-4000-8000-000000000001"
    #endif
    /// The existing document type "Invoice" among them (`lists` names it again under `extraID(21)`); on the Mac its
    /// existence is checked, on the iPhone its contrast too.
    private static let invoiceRow = "archiveImport.usedDocumentTypes.5EED0003-0000-4000-8000-000000000001"

    override func setUp() {
        continueAfterFailure = false
    }

    /// The real import of an archive that fills every list, into the samples: the summary with its warning and the
    /// existing records it would use, then the result with each list under its heading.
    @MainActor
    func testImportListsWhatItDid() {
        let ui = launch(.samples, mode: "lists")
        defer { ui.app.terminate() }
        startImport(ui)

        let summary = ui.element("archiveImport.summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 60), "no summary after the check")
        let counts = text(of: summary)
        // Three new (the rental contract, the warranty, the certificate once), the eight samples that are present,
        // the receipt in the Trash here, the damaged statement, the tax assessment's conflict, the copied folder.
        for expected in [
            ["3 new", "3 neu"], ["8 already in your archive", "8 bereits vorhanden"],
            ["1 in the Trash here", "1 hier im Papierkorb"], ["1 damaged", "1 beschädigt"],
            ["1 with a conflict", "1 mit einem Konflikt"],
            ["1 more than once in the folder", "1 mehrfach im Ordner"],
        ] {
            XCTAssertTrue(expected.contains { counts.contains($0) }, "the summary lacks “\(expected[0])”: \(counts)")
        }
        XCTAssertTrue(
            ui.element("archiveImport.warning").exists, "no warning for a folder that is inconsistent in itself")
        XCTAssertFalse(ui.element("archiveImport.blocked").exists, "a local store shows the gate's text")
        XCTAssertFalse(ui.element("archiveImport.cloudNote").exists, "a local store shows the iCloud note")
        attach("import-3-summary-warning", ui)
        ui.assertTextContrast("archiveImport.summary", in: self)
        #if os(iOS)
            // As the summary appeared, before any scrolling: with the summary scrolled, the audit reported the
            // Dynamic Type of "Import" and "Cancel" "partially unsupported" (two runs of 2026-11-17, pklnx/dokumentum-legacy#283).
            audit("import-summary-warning", ui)
        #endif
        // In full view first: a text the screen's foot cuts has nothing clear of its edge to measure.
        reveal("archiveImport.warning", ui)
        ui.assertTextContrast("archiveImport.warning", in: self)
        reveal("archiveImport.usedTags", ui)
        XCTAssertTrue(ui.element("archiveImport.usedTags").exists, "the summary does not name the existing tag")
        reveal("archiveImport.usedNote", ui)
        XCTAssertTrue(ui.element("archiveImport.usedNote").exists, "no note below the existing records")
        attach("import-3b-summary-used", ui)

        confirm(ui)
        let result = ui.element("archiveImport.result")
        #if os(iOS)
            // The section changes its rows when the import ends, and the form creates only the rows near its visible
            // part: the result is looked for.
            _ = result.waitForExistence(timeout: 20)
            reveal("archiveImport.result", ui)
        #endif
        XCTAssertTrue(result.waitForExistence(timeout: 60), "no result after the import")
        let sentence = text(of: result)
        XCTAssertTrue(
            sentence.contains("3 documents imported") || sentence.contains("3 Dokumente importiert"),
            "the result does not count 3 documents: \(sentence)")
        attach("import-6-result-lists", ui)
        ui.assertTextContrast("archiveImport.result", in: self)
        #if os(macOS)
            ui.assertFilledButton("archiveImport.done", in: self)
        #endif
        // Each list under its heading, with the record the fixture put there.
        let rows: [(list: String, id: String)] = [
            ("present", Self.sampleID(1)), ("presentInTrash", Self.sampleID(9)), ("damaged", Self.extraID(2)),
            ("conflicts", Self.extraID(4)), ("duplicates", Self.extraID(5)), ("withoutPDF", Self.extraID(3)),
            ("withoutText", Self.extraID(3)), ("views", Self.extraID(50)),
        ]
        for (index, row) in rows.enumerated() {
            let identifier = "archiveImport.\(row.list).\(row.id)"
            #if os(iOS)
                // The form creates a heading only near its visible part; the Mac's list keeps it.
                reveal("archiveImport.\(row.list)", ui)
                ui.assertTextContrast("archiveImport.\(row.list)", atLeast: Self.headingMinimum, in: self)
            #endif
            XCTAssertTrue(ui.element("archiveImport.\(row.list)").exists, "no heading for \(row.list)")
            reveal(identifier, ui)
            XCTAssertTrue(ui.element(identifier).exists, "\(row.list) does not list \(row.id)")
            if row.list == "damaged" {
                let reason = text(of: ui.element(identifier))
                XCTAssertTrue(
                    reason.contains("wrong size") || reason.contains("falsche Größe"),
                    "the damaged document has no reason: \(reason)")
                ui.assertTextContrast(ui.element(identifier), name: "archiveImport.damaged.row", in: self)
            }
            if let part = [2: "b", 4: "c", 7: "d"][index] { attach("import-6\(part)-result-lists", ui) }
        }
        for heading in ["usedTags", "usedCorrespondents", "usedDocumentTypes", "usedNote"] {
            reveal("archiveImport.\(heading)", ui)
            XCTAssertTrue(ui.element("archiveImport.\(heading)").exists, "the result lacks \(heading)")
            #if os(iOS)
                ui.assertTextContrast(
                    "archiveImport.\(heading)", atLeast: heading == "usedNote" ? 4.5 : Self.headingMinimum, in: self)
                if heading == "usedTags" {
                    // A used record's row: the existing tag, whose identifier ends in the store's own ID.
                    let row = ui.app.descendants(matching: .any).matching(
                        NSPredicate(format: "identifier BEGINSWITH %@", "archiveImport.usedTags.")
                    ).firstMatch
                    ui.assertTextContrast(row, name: "archiveImport.usedTags.row", in: self)
                }
                if heading == "usedCorrespondents" {
                    // A plain row the audit's contrast check reported in one run and not in the next.
                    reveal(Self.stadtwerkeRow, ui)
                    ui.assertTextContrast(Self.stadtwerkeRow, in: self)
                }
            #endif
            if heading == "usedDocumentTypes" {
                reveal(Self.invoiceRow, ui)
                XCTAssertTrue(ui.element(Self.invoiceRow).exists, "the result does not list the existing type")
                #if os(iOS)
                    // The row's frame includes the separator below it, which counts as faint content at the edge in
                    // dark (pklnx/dokumentum-legacy#65): the band cuts it.
                    ui.assertTextContrast(Self.invoiceRow, excludingBottom: UITestApp.rowSeparatorBand, in: self)
                #endif
            }
        }
        XCTAssertFalse(
            ui.element("archiveImport.damaged.\(Self.extraID(1))").exists,
            "the rental contract, which was imported, is listed as damaged")
        attach("import-6e-result-lists", ui)
        #if os(macOS)
            closeSheet(ui)
        #else
            // From the result's line down.
            reveal("archiveImport.result", ui)
            audit("import-result-lists", ui)
        #endif
    }

    /// The real import of the samples' archive into an empty archive: the summary without a warning, then the result
    /// without the lists of what was skipped.
    @MainActor
    func testImportOfAnExportedArchive() {
        let ui = launch(.empty, mode: "plain")
        defer { ui.app.terminate() }
        startImport(ui, menuScreenshot: true)
        let summary = ui.element("archiveImport.summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 60), "no summary after the check")
        let counts = text(of: summary)
        XCTAssertTrue(counts.contains("9 new") || counts.contains("9 neu"), "the summary does not count 9: \(counts)")
        XCTAssertFalse(ui.element("archiveImport.warning").exists, "a warning for a folder as exported")
        XCTAssertFalse(ui.element("archiveImport.blocked").exists, "a local store shows the gate's text")
        attach("import-2-summary", ui)
        reveal("archiveImport.confirm", ui)
        XCTAssertTrue(ui.element("archiveImport.confirm").isEnabled, "“Import” is off on a local store")
        #if os(iOS)
            // The settings' plain buttons in the accent.
            ui.assertTextContrast("archiveImport.confirm", in: self)
            reveal("archiveImport.cancel", ui)
            ui.assertTextContrast("archiveImport.cancel", in: self)
        #else
            // The Mac sheet's default button is the accent's fill under a white label, whatever the system accent (pklnx/dokumentum-legacy#458).
            ui.assertFilledButton("archiveImport.confirm", in: self)
        #endif
        reveal("archiveImport.summary", ui)
        ui.assertTextContrast("archiveImport.summary", in: self)

        confirm(ui)
        let result = ui.element("archiveImport.result")
        #if os(iOS)
            // The section changes its rows when the import ends, and the form creates only the rows near its visible
            // part: the result is looked for.
            _ = result.waitForExistence(timeout: 20)
            reveal("archiveImport.result", ui)
        #endif
        XCTAssertTrue(result.waitForExistence(timeout: 60), "no result after the import")
        let sentence = text(of: result)
        XCTAssertTrue(
            sentence.contains("9 documents imported") || sentence.contains("9 Dokumente importiert"),
            "the result does not count 9 documents: \(sentence)")
        XCTAssertFalse(ui.element("archiveImport.present").exists, "an empty archive had documents already")
        XCTAssertFalse(ui.element("archiveImport.damaged").exists, "a damaged document in an archive as exported")
        attach("import-5-result", ui)
        // Measured on both devices; the iPhone's audit of a result is the one with the lists below it (`audit`).
        ui.assertTextContrast("archiveImport.result", in: self)
        #if os(macOS)
            closeSheet(ui)
        #endif
    }

    /// On a store that syncs and whose gate is blocked, the summary says why, "Import" is off, and nothing is imported.
    @MainActor
    func testImportIsBlockedUntilICloudHasSynced() {
        let ui = launch(.empty, mode: "blocked")
        defer { ui.app.terminate() }
        startImport(ui)
        XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary after the check")
        reveal("archiveImport.blocked", ui)
        XCTAssertTrue(ui.element("archiveImport.blocked").exists, "the summary does not say why the import is off")
        XCTAssertTrue(ui.element("archiveImport.cloudNote").exists, "no note on iCloud for a store that syncs")
        let confirm = ui.element("archiveImport.confirm")
        reveal("archiveImport.confirm", ui)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "no “Import”")
        XCTAssertFalse(confirm.isEnabled, "“Import” is on while the gate is blocked")
        attach("import-4-blocked", ui)
        ui.assertTextContrast("archiveImport.blocked", in: self)
        ui.assertTextContrast("archiveImport.cloudNote", in: self)
        #if os(macOS)
            confirm.click()
        #else
            confirm.tap()
        #endif
        XCTAssertFalse(ui.element("archiveImport.progress").exists, "an import started on a blocked gate")
        XCTAssertFalse(ui.element("archiveImport.result").exists, "a result on a blocked gate")
        XCTAssertTrue(ui.element("archiveImport.summary").exists, "the summary went away")
        reveal("archiveImport.cancel", ui)
        ui.activate("archiveImport.cancel")
        XCTAssertTrue(
            ui.element("archiveImport.summary").waitForNonExistence(timeout: 10), "the summary stayed after Cancel")
        XCTAssertFalse(ui.element("archiveImport.cancelled").exists, "a cancellation line for a summary left alone")
    }

    /// The import's progress with Cancel, then the cancellation's line with what was imported.
    @MainActor
    func testImportProgressAndCancel() {
        let ui = launch(.empty, mode: "hold")
        defer { ui.app.terminate() }
        startImport(ui)
        XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary after the check")
        confirm(ui)
        let progress = ui.element("archiveImport.progress")
        XCTAssertTrue(progress.waitForExistence(timeout: 30), "no progress")
        XCTAssertTrue(ui.element("archiveImport.cancel").waitForExistence(timeout: 10), "no Cancel")
        attach("import-5a-progress", ui)
        // Measured, not audited, on both devices, as the export's running progress (pklnx/dokumentum-legacy#270).
        ui.waitUntilProgressHasANumber(progress, name: "archiveImport.progress")
        ui.assertTextContrast("archiveImport.progress", excludingBottom: UITestApp.progressBarBand, in: self)
        #if os(iOS)
            // The settings' plain button in the accent; the Mac's is the sheet's own push button.
            ui.assertTextContrast("archiveImport.cancel", in: self)
        #endif
        ui.activate("archiveImport.cancel")
        let cancelled = ui.element("archiveImport.cancelled")
        XCTAssertTrue(cancelled.waitForExistence(timeout: 30), "no line after Cancel")
        XCTAssertFalse(progress.exists, "the progress stayed after Cancel")
        let line = text(of: cancelled)
        XCTAssertTrue(
            line.contains("2 documents were imported and stay") || line.contains("2 Dokumente wurden importiert"),
            "the cancellation does not say what was imported: \(line)")
        attach("import-7-cancelled", ui)
        ui.assertTextContrast("archiveImport.cancelled", in: self)
        #if os(macOS)
            closeSheet(ui)
        #endif
    }

    /// The check's progress with Cancel: nothing was imported.
    @MainActor
    func testCheckProgressAndCancel() {
        let ui = launch(.empty, mode: "checking")
        defer { ui.app.terminate() }
        startImport(ui)
        let progress = ui.element("archiveImport.progress")
        XCTAssertTrue(progress.waitForExistence(timeout: 30), "no progress of the check")
        attach("import-1d-checking", ui)
        ui.waitUntilProgressHasANumber(progress, name: "archiveImport.progress")
        ui.assertTextContrast("archiveImport.progress", excludingBottom: UITestApp.progressBarBand, in: self)
        ui.activate("archiveImport.cancel")
        let cancelled = ui.element("archiveImport.cancelled")
        XCTAssertTrue(cancelled.waitForExistence(timeout: 30), "no line after Cancel")
        let line = text(of: cancelled)
        XCTAssertTrue(
            line.contains("No documents were imported") || line.contains("keine Dokumente importiert"),
            "the cancelled check does not say that nothing was imported: \(line)")
        XCTAssertFalse(ui.element("archiveImport.summary").exists, "a summary after a cancelled check")
        attach("import-7b-cancelled-check", ui)
        #if os(macOS)
            closeSheet(ui)
        #endif
    }

    /// A folder that lacks a tag its documents carry: the summary names the places, and as the manifest's count is
    /// right, no warning for a folder that is inconsistent in itself.
    @MainActor
    func testASummaryNamesWhatTheFolderLacks() {
        let ui = launch(.empty, mode: "unresolved")
        defer { ui.app.terminate() }
        startImport(ui)
        XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary after the check")
        reveal("archiveImport.unresolved", ui)
        let unresolved = ui.element("archiveImport.unresolved")
        XCTAssertTrue(unresolved.waitForExistence(timeout: 10), "the summary does not name what the folder lacks")
        let line = text(of: unresolved)
        XCTAssertTrue(
            line.contains("a tag, correspondent or document type is missing")
                || line.contains("fehlt in diesem Ordner ein Tag"),
            "the line does not say what is missing: \(line)")
        // The samples' documents carry the tag in three places (the count the real check reports).
        XCTAssertTrue(line.contains("3"), "the line does not count 3 places: \(line)")
        XCTAssertFalse(ui.element("archiveImport.warning").exists, "a warning although the folder's counts are right")
        attach("import-3c-summary-unresolved", ui)
        ui.assertTextContrast("archiveImport.unresolved", in: self)
        #if os(macOS)
            ui.activate("archiveImport.cancel")
        #endif
    }

    /// An import that fails after it saved documents: the failure line with what stays and the description, then the
    /// lists of what it did until then.
    @MainActor
    func testAFailedImportShowsItsLists() {
        let ui = launch(.samples, mode: "failed")
        defer { ui.app.terminate() }
        startImport(ui)
        XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary after the check")
        confirm(ui)
        let failed = ui.element("archiveImport.failed")
        #if os(iOS)
            _ = failed.waitForExistence(timeout: 20)
            reveal("archiveImport.failed", ui)
        #endif
        XCTAssertTrue(failed.waitForExistence(timeout: 60), "no failure line after the import")
        let line = text(of: failed)
        XCTAssertTrue(
            line.contains("3 documents were imported and stay") || line.contains("3 Dokumente wurden importiert"),
            "the failure does not say what stays: \(line)")
        XCTAssertTrue(line.contains("UITest"), "the failure does not give the description: \(line)")
        attach("import-9-failed", ui)
        ui.assertTextContrast("archiveImport.failed", in: self)
        assertLists(ui)
        #if os(macOS)
            closeSheet(ui)
        #endif
    }

    /// An import cancelled after it saved documents: the cancellation line, then the same lists.
    @MainActor
    func testACancelledImportShowsItsLists() {
        let ui = launch(.samples, mode: "cancelledLists")
        defer { ui.app.terminate() }
        startImport(ui)
        XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary after the check")
        confirm(ui)
        let cancelled = ui.element("archiveImport.cancelled")
        #if os(iOS)
            _ = cancelled.waitForExistence(timeout: 20)
            reveal("archiveImport.cancelled", ui)
        #endif
        XCTAssertTrue(cancelled.waitForExistence(timeout: 60), "no cancellation line after the import")
        let line = text(of: cancelled)
        XCTAssertTrue(
            line.contains("3 documents were imported and stay") || line.contains("3 Dokumente wurden importiert"),
            "the cancellation does not say what was imported: \(line)")
        attach("import-9b-cancelled-lists", ui)
        assertLists(ui)
        #if os(macOS)
            closeSheet(ui)
        #endif
    }

    /// The lists of an ended import that did not finish: the headings the real import of `lists` fills, and a row of
    /// the damaged list.
    @MainActor
    private func assertLists(_ ui: UITestApp) {
        for heading in ["damaged", "conflicts", "withoutPDF"] {
            #if os(iOS)
                reveal("archiveImport.\(heading)", ui)
            #endif
            XCTAssertTrue(ui.element("archiveImport.\(heading)").exists, "no heading for \(heading) after the end")
            #if os(iOS)
                ui.assertTextContrast("archiveImport.\(heading)", atLeast: Self.headingMinimum, in: self)
            #endif
        }
        let row = "archiveImport.damaged.\(Self.extraID(2))"
        reveal(row, ui)
        XCTAssertTrue(ui.element(row).exists, "the damaged list does not name the document")
        #if os(iOS)
            ui.assertTextContrast(row, in: self)
        #endif
    }

    /// The four folders the real check refuses, each with a text of its own and no summary: an empty folder, a
    /// `….partial` folder, a newer format, records that do not decode.
    @MainActor
    func testRefusedFoldersEachHaveTheirOwnText() {
        var texts: [String] = []
        for mode in ["empty", "partial", "newer", "unreadable"] {
            let ui = launch(.empty, mode: mode)
            startImport(ui)
            let refused = ui.element("archiveImport.refused")
            XCTAssertTrue(refused.waitForExistence(timeout: 60), "no refusal for \(mode)")
            XCTAssertFalse(ui.element("archiveImport.summary").exists, "a summary for a refused folder (\(mode))")
            XCTAssertFalse(ui.element("archiveImport.confirm").exists, "“Import” for a refused folder (\(mode))")
            texts.append(text(of: refused))
            attach("import-8-refused-\(mode)", ui)
            ui.assertTextContrast("archiveImport.refused", in: self)
            #if os(macOS)
                closeSheet(ui)
            #endif
            ui.app.terminate()
        }
        XCTAssertEqual(Set(texts).count, 4, "two refusals share a text: \(texts)")
        XCTAssertTrue(texts[3].contains("tags.json"), "the unreadable file is not named: \(texts[3])")
    }

    /// Export and import exclude each other: while the export runs "Import Archive" is off, and while an import's
    /// summary waits "Export Archive" is off; each comes back when the other ended.
    @MainActor
    func testImportAndExportExcludeEachOther() {
        let ui = UITestApp()
        ui.launch(.empty, extraArguments: ["-UITestArchiveExport", "hold", "-UITestArchiveImport", "plain"])
        defer { ui.app.terminate() }
        XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
        #if os(macOS)
            clickMenuItem(Self.exportMenuTitles, ui)
            XCTAssertTrue(ui.element("archiveExport.progress").waitForExistence(timeout: 30), "no export running")
            XCTAssertFalse(isMenuItemEnabled(Self.menuTitles, ui), "“Import Archive…” is on while the export runs")
            ui.activate("archiveExport.cancel")
            ui.activate("archiveExport.done")
            XCTAssertTrue(
                ui.element("archiveExport.sheet").waitForNonExistence(timeout: 10), "the export sheet stayed open")

            clickMenuItem(Self.menuTitles, ui)
            XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary")
            XCTAssertFalse(
                isMenuItemEnabled(Self.exportMenuTitles, ui), "“Export Archive…” is on while an import is under way")
            ui.activate("archiveImport.cancel")
            XCTAssertTrue(
                ui.element("archiveImport.sheet").waitForNonExistence(timeout: 10), "the import sheet stayed open")
            XCTAssertTrue(isMenuItemEnabled(Self.exportMenuTitles, ui), "“Export Archive…” stayed off")
        #else
            openSettings(ui)
            let export = ui.element("archiveExport.start")
            let start = ui.element("archiveImport.start")
            reveal("archiveImport.start", ui)
            XCTAssertTrue(start.isEnabled, "“Import Archive” is off although nothing runs")
            export.tap()
            XCTAssertTrue(ui.element("archiveExport.progress").waitForExistence(timeout: 30), "no export running")
            XCTAssertFalse(start.isEnabled, "“Import Archive” is on while the export runs")
            ui.activate("archiveExport.cancel")
            XCTAssertTrue(ui.element("archiveExport.cancelled").waitForExistence(timeout: 30), "the export went on")
            XCTAssertTrue(start.isEnabled, "“Import Archive” stayed off after the export")

            start.tap()
            XCTAssertTrue(ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary")
            // The form creates the export's row only near its visible part (at AccessibilityXXXL the summary has
            // scrolled it away): it is looked for before its state is read.
            reveal("archiveExport.start", ui)
            XCTAssertFalse(export.isEnabled, "“Export Archive” is on while an import is under way")
            reveal("archiveImport.cancel", ui)
            ui.activate("archiveImport.cancel")
            XCTAssertTrue(start.waitForExistence(timeout: 10), "“Import Archive” did not come back")
            reveal("archiveExport.start", ui)
            XCTAssertTrue(export.isEnabled, "“Export Archive” stayed off")
        #endif
    }

    #if os(iOS)
        /// Closing the settings with the summary waiting lets it go (pklnx/dokumentum-legacy#293, point 2): the folder's scope is given back, so
        /// the import's row is the start again, no summary stays, and "Export Archive" is enabled.
        @MainActor
        func testClosingTheSettingsLetsAWaitingSummaryGo() {
            let ui = launch(.empty, mode: "plain")
            defer { ui.app.terminate() }
            startImport(ui)
            XCTAssertTrue(
                ui.element("archiveImport.summary").waitForExistence(timeout: 60), "no summary after the check")
            closeAndReopenSettings(ui)
            reveal("archiveImport.start", ui)
            XCTAssertTrue(
                ui.element("archiveImport.start").waitForExistence(timeout: 10), "no start row after reopening")
            XCTAssertFalse(ui.element("archiveImport.summary").exists, "the summary stayed after the settings closed")
            reveal("archiveExport.start", ui)
            XCTAssertTrue(ui.element("archiveExport.start").isEnabled, "“Export Archive” stayed off")
        }

        /// Closing the settings during the check cancels it (pklnx/dokumentum-legacy#293, point 2, with point 4): reopened, the cancelled
        /// check's line shows, no progress stays, and "Export Archive" is enabled.
        @MainActor
        func testClosingTheSettingsCancelsARunningCheck() {
            let ui = launch(.empty, mode: "checking")
            defer { ui.app.terminate() }
            startImport(ui)
            XCTAssertTrue(
                ui.element("archiveImport.progress").waitForExistence(timeout: 30), "no progress of the check")
            closeAndReopenSettings(ui)
            let cancelled = ui.element("archiveImport.cancelled")
            reveal("archiveImport.cancelled", ui)
            XCTAssertTrue(cancelled.waitForExistence(timeout: 30), "no cancellation line after reopening")
            let line = text(of: cancelled)
            XCTAssertTrue(
                line.contains("No documents were imported") || line.contains("keine Dokumente importiert"),
                "the cancelled check does not say that nothing was imported: \(line)")
            XCTAssertFalse(ui.element("archiveImport.progress").exists, "the check's progress stayed")
            reveal("archiveExport.start", ui)
            XCTAssertTrue(ui.element("archiveExport.start").isEnabled, "“Export Archive” stayed off")
        }

        /// "Done" of the settings, then the settings again.
        @MainActor
        private func closeAndReopenSettings(_ ui: UITestApp) {
            ui.activate("settings.done")
            XCTAssertTrue(ui.element("settings").waitForNonExistence(timeout: 20), "the settings did not close")
            ui.activate("settings.open")
            XCTAssertTrue(ui.element("settings").waitForExistence(timeout: 20), "the settings did not open again")
        }

        /// Without the argument "Import Archive" opens the system's folder picker; its Cancel closes it without a
        /// line. No screenshot: it shows the device's own files.
        @MainActor
        func testImportOpensTheFolderPickerOnIPhone() {
            let ui = UITestApp()
            ui.launch(.empty)
            defer { ui.app.terminate() }
            XCTAssertTrue(
                ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            startImport(ui)
            let cancel = ui.app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Abbrechen"]))
                .firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 30), "no folder picker with a Cancel button")
            cancel.tap()
            XCTAssertTrue(
                ui.element("archiveImport.start").waitForExistence(timeout: 20), "the settings did not come back")
            XCTAssertFalse(ui.element("archiveImport.failed").exists, "a failure line after the picker's Cancel")
            XCTAssertFalse(ui.element("archiveImport.progress").exists, "a check after the picker's Cancel")
            XCTAssertFalse(ui.element("archiveExport.progress").exists, "the import's row started an export")
        }
    #endif

    #if os(macOS)
        /// Without the argument the command opens the folder panel, with the import's own button and message; Esc
        /// closes it without a sheet. The export's command still opens its own panel (each panel belongs to a view of
        /// its own).
        @MainActor
        func testImportOpensTheFolderPanelOnMac() {
            let ui = UITestApp()
            ui.launch(.empty)
            defer { ui.app.terminate() }
            XCTAssertTrue(
                ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            clickMenuItem(Self.menuTitles, ui)
            let panel = ui.app.sheets.firstMatch
            XCTAssertTrue(panel.waitForExistence(timeout: 20), "no folder panel")
            // Only the panel's own button and message, never the panel: it shows the Mac's own files.
            let confirm = panel.buttons.matching(
                NSPredicate(format: "title IN %@ OR label IN %@", Self.importTitles, Self.importTitles)
            ).firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 10), "the panel's button is not “Import”")
            attachElement(confirm, "import-1b-panel-button")
            let message = panel.staticTexts.matching(
                NSPredicate(format: "value IN %@ OR label IN %@", Self.panelMessages, Self.panelMessages)
            ).firstMatch
            XCTAssertTrue(message.waitForExistence(timeout: 10), "the panel does not show the import's message")
            attachElement(message, "import-1c-panel-message")
            ui.app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(panel.waitForNonExistence(timeout: 10), "the folder panel stayed open")
            XCTAssertFalse(ui.element("archiveImport.sheet").exists, "a sheet after the panel was cancelled")

            clickMenuItem(Self.exportMenuTitles, ui)
            let exportPanel = ui.app.sheets.firstMatch
            XCTAssertTrue(exportPanel.waitForExistence(timeout: 20), "“Export Archive…” opened no panel")
            XCTAssertTrue(
                exportPanel.buttons.matching(NSPredicate(format: "title IN %@", Self.exportTitles)).firstMatch
                    .waitForExistence(timeout: 10), "the export's panel lost its own button")
            XCTAssertFalse(
                exportPanel.staticTexts.matching(
                    NSPredicate(format: "value IN %@ OR label IN %@", Self.panelMessages, Self.panelMessages)
                ).firstMatch.exists, "the export's panel shows the import's message")
            ui.app.typeKey(.escape, modifierFlags: [])
            XCTAssertTrue(exportPanel.waitForNonExistence(timeout: 10), "the export's panel stayed open")
        }

        /// The texts as the catalog has them, in English and German.
        private static let importTitles = ["Import", "Importieren"]
        private static let exportTitles = ["Export", "Exportieren"]
        private static let panelMessages = [
            "Choose an archive folder that Dokumentum exported.",
            "Wähle einen Archivordner, den Dokumentum exportiert hat.",
        ]
        private static let menuTitles = ["Import Archive…", "Archiv importieren …"]
        private static let exportMenuTitles = ["Export Archive…", "Archiv exportieren …"]
        private static let fileMenuTitles = ["File", "Ablage"]
    #endif

    // MARK: - Steps

    @MainActor
    private func launch(_ store: UITestApp.Store, mode: String) -> UITestApp {
        let ui = UITestApp()
        ui.launch(store, extraArguments: ["-UITestArchiveImport", mode])
        XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
        return ui
    }

    /// Mac: File › Import Archive…; iPhone: Settings › Import Archive, scrolled into view.
    @MainActor
    private func startImport(_ ui: UITestApp, menuScreenshot: Bool = false) {
        #if os(macOS)
            clickMenuItem(Self.menuTitles, ui, screenshot: menuScreenshot)
            XCTAssertTrue(ui.element("archiveImport.sheet").waitForExistence(timeout: 20), "no import sheet")
        #else
            openSettings(ui)
            let start = ui.element("archiveImport.start")
            reveal("archiveImport.start", ui)
            XCTAssertTrue(start.waitForExistence(timeout: 10), "no “Import Archive” in the settings")
            if menuScreenshot { ui.attachWindowScreenshot("import-1-settings", to: self) }
            ui.assertTextContrast("archiveImport.start", in: self)
            start.tap()
        #endif
    }

    /// "Import" of the summary.
    @MainActor
    private func confirm(_ ui: UITestApp) {
        reveal("archiveImport.confirm", ui)
        ui.activate("archiveImport.confirm")
    }

    /// What a combined element reads: its label and its value.
    @MainActor
    private func text(of element: XCUIElement) -> String {
        [element.label, element.value as? String ?? ""].joined(separator: " ")
    }

    /// Scrolls until the element with `identifier` is in view: the iPhone's settings, or the list of the Mac's sheet
    /// (a list creates its rows only near the visible part).
    @MainActor
    private func reveal(_ identifier: String, _ ui: UITestApp) {
        let element = ui.element(identifier)
        #if os(iOS)
            // In full between the navigation bar and the lower edge, with room to spare: a row that only touches the
            // screen's edge counts as hittable, but a tap on it there does not reach it. A row the form has not
            // created is looked for further down first, then further up.
            let settings = ui.element("settings")
            let top = ui.app.navigationBars.firstMatch.frame.maxY + 16
            let bottom = ui.app.windows.firstMatch.frame.maxY - 120
            // At an accessibility size the settings are several screens long (the Spotlight switch row alone is 341 pt
            // high), so a slow swipe's step does not reach the "Backup" section in 14 tries: a row that does not exist
            // yet is looked for with a drag of two thirds of the window's height along the left margin (a drag in the
            // middle starts on the compact time picker, which keeps the form from scrolling), and with more tries
            // (pklnx/dokumentum-legacy#306). There the "Export Archive" row lies above every import row, so it is looked for upward first
            // (pklnx/dokumentum-legacy#312). The other sizes keep the swipe.
            let large = UITestApp.contentSize?.hasPrefix("Accessibility") == true
            let searchTries = large ? 30 : 14
            let upFirst = large && identifier.hasPrefix("archiveExport.")
            var misses = 0
            for _ in 0..<(large ? 70 : 40) {
                guard element.exists else {
                    misses += 1
                    let down = (misses <= searchTries) != upFirst
                    if large {
                        let window = ui.app.windows.firstMatch
                        let height = window.frame.height
                        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: down ? 0.85 : 0.2))
                        start.press(
                            forDuration: 0.1,
                            thenDragTo: start.withOffset(CGVector(dx: 0, dy: down ? -height * 0.66 : height * 0.66)),
                            withVelocity: .slow, thenHoldForDuration: 0.4)
                    } else if down {
                        settings.swipeUp(velocity: .slow)
                    } else {
                        settings.swipeDown(velocity: .slow)
                    }
                    continue
                }
                let frame = element.frame
                let delta: CGFloat
                if frame.minY < top {
                    delta = frame.minY - top - 60
                } else if frame.maxY > bottom, frame.minY > top + 60 {
                    delta = min(frame.maxY - bottom + 60, frame.minY - top - 20)
                } else {
                    return
                }
                let start = settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                start.press(
                    forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -max(-300, min(300, delta)))),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
            }
        #else
            let list = ui.element("archiveImport.sheet").descendants(matching: .outline).firstMatch
            for _ in 0..<40 where !(element.exists && element.isHittable) {
                guard list.exists else { return }
                list.scroll(byDeltaX: 0, deltaY: -60)
            }
        #endif
    }

    #if os(macOS)
        /// Opens the File menu and clicks the item; with `screenshot`, the open menu's own pixels.
        @MainActor
        private func clickMenuItem(_ titles: [String], _ ui: UITestApp, screenshot: Bool = false) {
            let (file, item) = openFileMenu(titles, ui)
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: item)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "“\(titles[0])” is disabled")
            if screenshot { attachElement(file.menus.firstMatch, "import-1-menu") }
            item.click()
        }

        /// Whether the File menu's item is enabled; the menu is closed again.
        @MainActor
        private func isMenuItemEnabled(_ titles: [String], _ ui: UITestApp) -> Bool {
            let (file, item) = openFileMenu(titles, ui)
            let isEnabled = item.isEnabled
            // A second click on the menu's title closes it; Esc could reach the sheet below instead.
            file.click()
            return isEnabled
        }

        @MainActor
        private func openFileMenu(_ titles: [String], _ ui: UITestApp) -> (menu: XCUIElement, item: XCUIElement) {
            // In front again first: the item is disabled without a focused window (review B of pklnx/dokumentum-legacy#53).
            ui.app.activate()
            let file = ui.app.menuBars.menuBarItems.matching(NSPredicate(format: "title IN %@", Self.fileMenuTitles))
                .firstMatch
            XCTAssertTrue(file.waitForExistence(timeout: 10), "no File menu")
            file.click()
            let item = file.menuItems.matching(NSPredicate(format: "title IN %@", titles)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 10), "no “\(titles[0])” item")
            return (file, item)
        }

        @MainActor
        private func closeSheet(_ ui: UITestApp) {
            ui.activate("archiveImport.done")
            XCTAssertTrue(
                ui.element("archiveImport.sheet").waitForNonExistence(timeout: 10), "the import sheet stayed open")
        }
    #endif

    #if os(iOS)
        /// Opens the settings from the library.
        @MainActor
        private func openSettings(_ ui: UITestApp) {
            let back = ui.app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(back.waitForExistence(timeout: 10), "no back button")
            back.tap()
            ui.activate("settings.open")
            XCTAssertTrue(ui.element("settings").waitForExistence(timeout: 20), "the settings did not open")
        }
    #endif

    /// The iPhone's audit of the import's own elements (`archiveImport.*`; the settings' other sections are audited
    /// by `LibrarySmokeTests` in their own positions), going on after a failing issue so its `audit-<name>` attachment
    /// lists every issue by identifier (a failure still fails the test).
    ///
    /// Without the audit's contrast check, which was not repeatable here (`UITestApp.auditAccessibility`,
    /// `excluding`); the texts' contrast is measured (`assertTextContrast`). Only where sections follow the import's
    /// rows (the summary with the existing records, the result with its
    /// lists). In the short states the "Backup" section is the last thing in the settings, where the audit reports
    /// Dynamic Type "unsupported" and "Text clipped" on whatever row stands there, in one language and not in another
    /// (pklnx/dokumentum-legacy#270 found it for "Export Archive"); those states are measured for contrast instead.
    @MainActor
    private func audit(_ name: String, _ ui: UITestApp) {
        XCTAssertTrue(ui.waitUntilWindowSettles(), "the settings did not come to rest before the audit")
        continueAfterFailure = true
        defer { continueAfterFailure = false }
        ui.auditAccessibility(name, in: self, scope: ["archiveImport."], excluding: .contrast)
    }

    /// The app's window (on the Mac with the import sheet over it).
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
