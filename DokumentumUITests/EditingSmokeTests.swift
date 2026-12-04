import XCTest

/// Editing in the info panel (plan of pklnx/dokumentum-legacy#3, part 3) on the sample documents (`-UITestSeed`): the title and the
/// correspondent change, and the list shows the new values after leaving the Inbox and coming back. On the Mac
/// the delete key in the title field only edits the text (a regression of the predecessor,
/// `MacSmokeTests.testDeleteKeyInTheTitleFieldOnlyEditsText`). Then a matching rule is edited from the sidebar and
/// applied from the settings (pklnx/dokumentum-legacy#10, part 2; plan review N9: in this test, not a suite of its own). The electricity bill's
/// due date is suggested from its text, added, and marked done (pklnx/dokumentum-legacy#12, part 2b). A second launch shows the line under the
/// title field when its save fails (part 5); these stay in this test, so the smoke suite keeps its count (plan §4). The
/// bill gets a note with Markdown and a link in the info panel (pklnx/dokumentum-legacy#14, part 2), in this test too. The toolbar's star takes
/// the bill out of the favorites and back, and the info panel gives it the next archive serial number (pklnx/dokumentum-legacy#14, part 3).
final class EditingSmokeTests: XCTestCase {
    // The identifiers and fixed IDs of the app (`AccessibilityID`, `FixtureCatalog`); a UI test cannot see the
    // app's code. The titles and names are sample data, the same in every language.
    private static let electricityBill = "documentList.row.5EED0000-0000-4000-8000-000000000001"
    private static let newTitle = "Electricity bill edited"
    private static let newCorrespondent = "Musterbank AG"
    /// Musterbank AG's sidebar row (`FixtureCatalog.musterbank`).
    private static let musterbankRow = "sidebar.correspondent.5EED0002-0000-4000-8000-000000000002"
    /// Typed into the pattern field as a regular expression: not valid, and the field must keep it as typed (N8).
    /// `typeText` bypasses smart punctuation on both platforms (re-review N5, measured on pklnx/dokumentum-legacy#200: with the field's
    /// settings removed this test still passes), so `MatchingPatternFieldTests` pins the settings themselves.
    private static let invalidPattern = "(\"--"
    /// The rule: "Golf inspection", the one sample without a correspondent, has "Autohaus" in its text.
    private static let rulePattern = "Autohaus"
    /// The note typed in the notes editor (pklnx/dokumentum-legacy#14, part 2): bold, a Markdown link and a bare URL.
    private static let note = "**Stand** 4711, [Portal](https://example.com/portal) and https://example.com/strom"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testEditingAndMatchingRules() {
        let ui = UITestApp()
        ui.launch()
        defer { ui.app.terminate() }
        XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
        ui.activate(Self.electricityBill)
        XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
        checkFavoriteStar(ui)
        let showInfo = ui.element("documentDetail.showInfo")
        XCTAssertTrue(showInfo.waitForExistence(timeout: 20), "no Show Info button")
        let closedLabel = showInfo.label
        ui.activate("documentDetail.showInfo")
        let title = ui.element("documentInfo.title")
        XCTAssertTrue(title.waitForExistence(timeout: 20), "no info panel")
        // The button now hides the panel and says so, also to VoiceOver ("Hide Info").
        let relabelled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", closedLabel), object: showInfo)
        XCTAssertEqual(
            XCTWaiter.wait(for: [relabelled], timeout: 10), .completed, "the button still says \(closedLabel)")
        ui.attachWindowScreenshot("1-info", to: self)

        // The title: replaced, saved with Return.
        #if os(macOS)
            title.click()
            title.typeKey("a", modifierFlags: .command)
            title.typeText(Self.newTitle + "\r")
            // ⌫ in the field deletes a character and nothing else: the document stays open and listed. Return
            // leaves the whole text selected, so the cursor goes to the end first.
            title.typeKey(.rightArrow, modifierFlags: [])
            title.typeText("X")
            title.typeKey(.delete, modifierFlags: [])
            XCTAssertEqual(title.value as? String, Self.newTitle, "⌫ did not only edit the text")
            XCTAssertTrue(ui.element("documentDetail.pdf").exists, "⌫ closed the document")
            XCTAssertTrue(ui.element(Self.electricityBill).exists, "⌫ removed the document from the list")
        #else
            title.tap()
            let length = (title.value as? String)?.count ?? 0
            title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length + 5))
            title.typeText(Self.newTitle + "\n")
        #endif

        // The correspondent: another existing one.
        ui.activate("documentInfo.correspondent")
        #if os(macOS)
            let choice = ui.app.menuItems[Self.newCorrespondent]
            XCTAssertTrue(choice.waitForExistence(timeout: 10), "no \(Self.newCorrespondent) in the picker")
            choice.click()
        #else
            let choice = ui.app.buttons[Self.newCorrespondent]
            XCTAssertTrue(choice.waitForExistence(timeout: 10), "no \(Self.newCorrespondent) in the picker")
            choice.tap()
        #endif
        let picked = XCTNSPredicateExpectation(
            predicate: NSPredicate(
                format: "value CONTAINS %@ OR label CONTAINS %@", Self.newCorrespondent, Self.newCorrespondent),
            object: ui.element("documentInfo.correspondent"))
        XCTAssertEqual(XCTWaiter.wait(for: [picked], timeout: 10), .completed, "the picker does not show the choice")
        ui.attachWindowScreenshot("2-info-edited", to: self)
        checkSerialNumber(ui)
        checkNotes(ui)

        // To All Documents and back to the Inbox: the row shows both new values.
        #if os(iOS)
            ui.activate("documentInfo.done")
            // The sheet's own bar must be gone before the back button is looked up.
            XCTAssertTrue(ui.element("documentInfo").waitForNonExistence(timeout: 10), "the info sheet stayed open")
            goBack(ui)
            XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 10), "no list after going back")
            goBack(ui)
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
        #endif
        ui.activate("sidebar.all")
        XCTAssertTrue(ui.element(Self.electricityBill).waitForExistence(timeout: 10), "not in All Documents")
        #if os(iOS)
            goBack(ui)
        #endif
        ui.activate("sidebar.inbox")
        let row = ui.element(Self.electricityBill)
        let updated = XCTNSPredicateExpectation(
            predicate: NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@", Self.newTitle, Self.newCorrespondent),
            object: row)
        XCTAssertEqual(
            XCTWaiter.wait(for: [updated], timeout: 20), .completed,
            "the row does not show the new values: \(row.label)")
        XCTAssertFalse(row.label.contains("Stadtwerke Musterstadt"), "the row still shows the old correspondent")
        ui.attachWindowScreenshot("3-row-updated", to: self)

        checkDeadlineSuggestion(ui)
        checkMatchingRules(ui)
        checkATitleThatCannotBeSavedSaysSo(ui)
    }

    /// The detail's toolbar star (pklnx/dokumentum-legacy#14, part 3): the electricity bill is a sample favorite, so the star removes it ("Remove
    /// from Favorites", its label changes) and adds it again. Labels are compared, not read: they are localized.
    @MainActor
    private func checkFavoriteStar(_ ui: UITestApp) {
        let star = ui.element("documentDetail.favorite")
        XCTAssertTrue(star.waitForExistence(timeout: 20), "no star in the toolbar")
        let favoriteLabel = star.label
        ui.activate("documentDetail.favorite")
        let removed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", favoriteLabel), object: star)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 10), .completed, "the star still says \(favoriteLabel)")
        ui.activate("documentDetail.favorite")
        let added = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", favoriteLabel), object: star)
        XCTAssertEqual(XCTWaiter.wait(for: [added], timeout: 10), .completed, "the star did not add it again")
    }

    /// The archive serial number (pklnx/dokumentum-legacy#14, part 3): the info panel's "Favorite" switch is on for the bill, which has no
    /// number; "Assign Next Number" gives it ASN 4 (the samples have 1 to 3), the field shows it, and the menu with
    /// "Assign Next Number" and "Remove Number" takes the button's place. The row's visible label is "ASN" (fix round
    /// of pklnx/dokumentum-legacy#259; the same in every language, so the step can read it), and VoiceOver keeps the full name, which the
    /// step checks exactly (pklnx/dokumentum-legacy#260): the field's name is neither empty nor the short label nor doubled, and where the
    /// run's language is known (`UITestApp.language`; the smoke runs set it) it is the catalogue's value of
    /// "Archive Serial Number" — the Mac reads the field's hidden label, the iPhone its explicit accessibility
    /// label, and both give the same single name (a later iOS that reads the hidden title as the Mac does would
    /// double the iPhone's). With no language the app follows the system's, which the step does not guess: only the
    /// loose checks run. The panel passes the audit on the Mac (on the iPhone the whole Info sheet's audit reports
    /// its older controls, as in `checkNotes`).
    @MainActor
    private func checkSerialNumber(_ ui: UITestApp) {
        let favorite = ui.element("documentInfo.favorite")
        XCTAssertTrue(favorite.waitForExistence(timeout: 10), "no Favorite switch")
        XCTAssertEqual("\(favorite.value ?? "")", "1", "the bill's Favorite switch is off")
        let field = ui.element("documentInfo.serialNumber")
        XCTAssertTrue(field.exists, "no number field")
        XCTAssertTrue(ui.app.staticTexts["ASN"].exists, "the row's visible label is not ASN")
        ui.activate("documentInfo.serialNumber.assign")
        let assigned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "ASN 4"), object: field)
        XCTAssertEqual(
            XCTWaiter.wait(for: [assigned], timeout: 10), .completed,
            "the field does not show ASN 4: \(String(describing: field.value))")
        XCTAssertTrue(ui.element("documentInfo.serialNumber.menu").waitForExistence(timeout: 10), "no number menu")
        XCTAssertFalse(ui.element("documentInfo.serialNumber.assign").exists, "the button stayed next to a number")
        // The field's VoiceOver name (pklnx/dokumentum-legacy#260), in every language: not empty (the iPhone leaves a hidden label out of
        // the name, measured in the fix round of pklnx/dokumentum-legacy#259, so the field says it there explicitly), not the short
        // visible label, and not doubled — a later iOS that reads the hidden title as the Mac does would join it
        // and the explicit iOS label ", " apart, as the Mac did when the label was not iOS-only (measured in
        // pklnx/dokumentum-legacy#259's counter-proof: "Archiv-Seriennummer, Archiv-Seriennummer"). Every failure names the label measured.
        print("ASN FIELD VOICEOVER NAME: \(field.label)")
        XCTAssertFalse(field.label.isEmpty, "the number field has no VoiceOver name: \(field.label)")
        XCTAssertNotEqual(field.label, "ASN", "the field's VoiceOver name is the visible label: \(field.label)")
        XCTAssertFalse(field.label.contains(", "), "the field's VoiceOver name is doubled: \(field.label)")
        // The exact name in the run's language (pklnx/dokumentum-legacy#260): the catalogue's value of the key "Archive Serial Number"
        // (`Localizable.xcstrings`; "en" is the key itself, the development language's value), hard-coded because
        // the runner cannot resolve the app's catalogue. Only where the run's language is known: without
        // `UITestApp.language` the app follows the system's, which the step does not guess.
        let expectedName: String? =
            switch UITestApp.language {
            case "de": "Archiv-Seriennummer"
            case "en": "Archive Serial Number"
            default: nil
            }
        if let expectedName {
            XCTAssertEqual(
                field.label, expectedName,
                "the field's VoiceOver name is not the catalogue's value of “Archive Serial Number”: \(field.label)")
        }
        ui.attachWindowScreenshot("serial-number", to: self)
        #if os(macOS)
            ui.auditAccessibility("serial-number", in: self)
        #endif
    }

    /// Notes (pklnx/dokumentum-legacy#14, part 2; plan, Tests of part 2): Info › Add Notes… opens the editor with Save disabled; a note with bold
    /// text, a Markdown link and a bare URL is typed and saved. The section then shows the rendered text (no asterisks) and
    /// a link element, which is not opened: there is no browser in tests. The editor and the section pass the audit; on the
    /// Mac the note's links are accepted there in dark and measured instead (pklnx/dokumentum-legacy#258). Ends with the info panel open, as
    /// before this step.
    @MainActor
    private func checkNotes(_ ui: UITestApp) {
        XCTAssertFalse(ui.element("documentInfo.notes").exists, "a note before one was added")
        ui.activate("documentInfo.notes.edit")
        let editor = ui.element("notesEditor.text")
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "the notes editor did not open")
        let save = ui.element("notesEditor.save")
        XCTAssertFalse(save.isEnabled, "Save is enabled before a change")
        focus(editor)
        editor.typeText(Self.note)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "Save stayed disabled")
        XCTAssertTrue(ui.element("notesEditor.hint").exists, "no Markdown line under the editor")
        ui.attachWindowScreenshot("notes-editor", to: self)
        #if os(iOS)
            // The iPhone's editor is a page of its own. On the Mac it is a sheet, and an audit of a sheet covers the
            // window the sheet dims: the detail's due-date bar behind it failed "Contrast failed" there only because of
            // the dimming (measured on this test's first run, pklnx/dokumentum-legacy#243). The Mac's editor holds the same system controls.
            // The system toolbar buttons in their glass capsules: accepted in the audit, so measured here (pklnx/dokumentum-legacy#136).
            ui.assertTextContrast("notesEditor.cancel", in: self)
            ui.assertTextContrast("notesEditor.save", in: self)
            ui.auditAccessibility("notes-editor", in: self)
        #else
            // The Mac sheet's confirmation button is the accent's fill under a white label (pklnx/dokumentum-legacy#458).
            ui.assertFilledButton("notesEditor.save", in: self)
        #endif
        ui.activate("notesEditor.save")
        XCTAssertTrue(editor.waitForNonExistence(timeout: 10), "the editor stayed open after Save")

        let section = ui.element("documentInfo.notes")
        XCTAssertTrue(section.waitForExistence(timeout: 10), "the info panel shows no note")
        let shown = section.label + " " + ((section.value as? String) ?? "")
        XCTAssertTrue(shown.contains("Stand 4711"), "the note is not shown: \(shown)")
        XCTAssertFalse(shown.contains("**"), "the note is not rendered: \(shown)")
        let links = ui.app.links.matching(NSPredicate(format: "label CONTAINS %@", "Portal"))
        let link = links.firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "the note's Markdown link is no link element")
        #if os(macOS)
            // The audit fails the note's links in dark although they meet WCAG: accepted
            // (UITestApp.acceptedAuditIssues, pklnx/dokumentum-legacy#258), and this measures the Markdown link itself, from its own
            // screenshot, in whichever appearance the run is in, so a link colour below 4.5:1 fails the run. The
            // bare URL is the same system link colour by construction.
            ui.assertTextContrast(link, name: "documentInfo.notes.link", in: self)
        #endif
        ui.attachWindowScreenshot("notes", to: self)
        #if os(macOS)
            // On the iPhone this would be the first audit of the whole Info sheet, and it reports the sheet's older
            // controls one by one (the title field "Text clipped", "Add Deadline" and "Done" Dynamic Type; pklnx/dokumentum-legacy#243, a
            // follow-up). The note's own section is audited on the Mac, the editor on both.
            ui.auditAccessibility("notes", in: self)
        #endif
    }

    /// The matching rules (pklnx/dokumentum-legacy#10, part 2; plan of pklnx/dokumentum-legacy#10, Tests 2): "Edit Matching…" on Musterbank AG; a regular expression
    /// that is not valid shows the line under the field and disables Save, and the field keeps what was typed (N8: no
    /// smart quotes or dashes); "Any word" with "Autohaus" is saved and there when the sheet opens again; "Apply
    /// Matching Rules to All Documents…" in the settings, confirmed, changes one document, and Musterbank AG's count
    /// is one higher. Counts are relative to the value read first. The sheet and the settings with the result pass the
    /// accessibility audit.
    @MainActor
    private func checkMatchingRules(_ ui: UITestApp) {
        #if os(iOS)
            goBack(ui)
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
        #else
            // The info panel closed: the audit of the sheet covers the window behind it, and the panel's correspondent
            // picker is reported there ("Action is missing", measured on this test's first run), as no other audit
            // sees it open.
            if ui.element("documentInfo.title").exists {
                ui.activate("documentDetail.showInfo")
                XCTAssertTrue(
                    ui.element("documentInfo.title").waitForNonExistence(timeout: 10), "the info panel stayed open")
            }
        #endif
        ui.revealSidebarRow(Self.musterbankRow, missingTowards: .bottom)
        let before = documentCount(Self.musterbankRow, ui)
        XCTAssertNotNil(before, "no count on Musterbank AG's row")

        // A regular expression that is not valid: the line, Save disabled, the field as typed.
        openRuleSheet(ui)
        chooseMode("regex", ui)
        let pattern = ui.element("matching.pattern")
        XCTAssertTrue(pattern.waitForExistence(timeout: 10), "no pattern field")
        focus(pattern)
        pattern.typeText(Self.invalidPattern)
        let error = ui.element("matching.error")
        XCTAssertTrue(error.waitForExistence(timeout: 10), "no line under the field for an invalid expression")
        XCTAssertFalse(ui.element("matching.save").isEnabled, "Save is enabled with an invalid expression")
        XCTAssertEqual(pattern.value as? String, Self.invalidPattern, "the field changed what was typed")
        ui.attachWindowScreenshot("5-matching-invalid", to: self)
        #if os(iOS)
            // The system toolbar button in its glass capsule: accepted in the audit, so measured here (pklnx/dokumentum-legacy#136).
            ui.assertTextContrast("matching.cancel", in: self)
        #endif
        ui.auditAccessibility("matching-sheet", in: self)

        // Any word, "Autohaus": saved.
        chooseMode("any", ui)
        replaceText(of: pattern, with: Self.rulePattern)
        XCTAssertTrue(error.waitForNonExistence(timeout: 10), "the line stayed for a valid rule")
        let save = ui.element("matching.save")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "Save stayed disabled")
        ui.attachWindowScreenshot("6-matching-rule", to: self)
        #if os(iOS)
            ui.assertTextContrast("matching.save", in: self)
        #else
            // The Mac sheet's confirmation button is the accent's fill under a white label (pklnx/dokumentum-legacy#458).
            ui.assertFilledButton("matching.save", in: self)
        #endif
        ui.activate("matching.save")
        XCTAssertTrue(pattern.waitForNonExistence(timeout: 10), "the sheet stayed open after Save")

        // Opened again: the rule is there.
        openRuleSheet(ui)
        let reopened = ui.element("matching.pattern")
        XCTAssertTrue(reopened.waitForExistence(timeout: 10), "no pattern field")
        XCTAssertEqual(reopened.value as? String, Self.rulePattern, "the pattern was not saved")
        XCTAssertTrue(reopened.isEnabled, "the mode was not saved: the field is disabled for no rule")
        ui.activate("matching.cancel")
        XCTAssertTrue(reopened.waitForNonExistence(timeout: 10), "the sheet stayed open after Cancel")

        // Applied to all documents from the settings.
        openSettings(ui)
        #if os(macOS)
            // The Settings window shows one pane per toolbar tab (pklnx/dokumentum-legacy#231), and only the selected pane is in the
            // accessibility tree: the Matching tab opens the pane with the Apply button, whatever pane the window
            // starts on (the Settings scene persists its tab).
            openSettingsTab(.matching, ui)
        #endif
        let apply = ui.element("settings.matching.apply")
        XCTAssertTrue(apply.waitForExistence(timeout: 10), "no Apply in the settings")
        #if os(iOS)
            // Scrolled only when it is out of view (a large text size): a scrolled form cuts the texts at its top,
            // which the audit reports as clipped.
            for _ in 0..<4 where !apply.isHittable {
                ui.element("settings").swipeUp(velocity: .slow)
            }
        #endif
        ui.activate("settings.matching.apply")
        ui.activate("settings.matching.confirm")
        let result = ui.element("settings.matching.result")
        XCTAssertTrue(result.waitForExistence(timeout: 60), "no result after applying the rules")
        let resultText = (result.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? result.label
        XCTAssertTrue(resultText.hasPrefix("1 "), "the result is not one document changed: \(resultText)")
        attachSettingsScreenshot("7-matching-applied", ui)
        ui.auditAccessibility("matching-settings", in: self)
        #if os(iOS)
            ui.activate("settings.done")
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "the settings stayed open")
        #else
            ui.app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(result.waitForNonExistence(timeout: 10), "the Settings window stayed open")
        #endif

        if let before {
            ui.revealSidebarRow(Self.musterbankRow, missingTowards: .bottom)
            let row = ui.element(Self.musterbankRow)
            let counted = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value BEGINSWITH %@", "\(before + 1) "), object: row)
            XCTAssertEqual(
                XCTWaiter.wait(for: [counted], timeout: 20), .completed,
                "Musterbank AG's count is not \(before + 1): \(String(describing: row.value))")
        }
        ui.attachWindowScreenshot("8-matching-count", to: self)
    }

    /// The due-date suggestion (pklnx/dokumentum-legacy#12, part 2b; plan Tests 2b): the electricity bill's text says "Zahlbar bis" 14 days after
    /// the run's `-UITestToday`, and the detail's bar offers that day (its identifier names the day, so no localized text
    /// is read) with "Add Deadline" and "Dismiss". The bar passes the audit over the PDF. "Add Deadline" turns it into
    /// the deadline (the bar then shows it, due in 14 days); the bill is in Deadlines, and "Mark as Done" takes it out.
    /// Ends in the Inbox (on the Mac with the bill open), as the steps after it expect.
    @MainActor
    private func checkDeadlineSuggestion(_ ui: UITestApp) {
        #if os(macOS)
            // The info panel closed first: the audit covers the whole window, and the panel's correspondent picker is
            // reported there ("Action is missing", as in `checkMatchingRules`).
            if ui.element("documentInfo.title").exists {
                ui.activate("documentDetail.showInfo")
                XCTAssertTrue(
                    ui.element("documentInfo.title").waitForNonExistence(timeout: 10), "the info panel stayed open")
            }
        #endif
        ui.activate(Self.electricityBill)
        XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
        let day = UITestApp.day(daysAfterToday: 14)
        let suggestion = ui.element("documentDetail.deadlineSuggestion.\(day)")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 20), "no suggestion for \(day)")
        XCTAssertTrue(ui.element("documentDetail.deadlineSuggestion.dismiss").exists, "no “Dismiss”")
        XCTAssertFalse(ui.element("documentDetail.deadline.upcoming").exists, "a deadline before it was added")
        ui.attachWindowScreenshot("9-deadline-suggestion", to: self)
        #if os(macOS)
            ui.assertTextContrast("documentDetail.deadlineSuggestion.\(day)", in: self)
        #endif
        ui.auditAccessibility("deadline-suggestion", in: self)

        ui.activate("documentDetail.deadlineSuggestion.add")
        XCTAssertTrue(
            ui.element("documentDetail.deadline.upcoming").waitForExistence(timeout: 20),
            "the deadline bar did not appear")
        XCTAssertTrue(suggestion.waitForNonExistence(timeout: 10), "the suggestion stayed after Add")
        ui.attachWindowScreenshot("10-deadline-added", to: self)

        // In Deadlines; "Mark as Done" takes it out.
        #if os(iOS)
            goBack(ui)
            goBack(ui)
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
        #endif
        ui.revealSidebarRow("sidebar.deadlines")
        ui.activate("sidebar.deadlines")
        let row = ui.element(Self.electricityBill)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the added deadline is not in Deadlines")
        ui.activate(Self.electricityBill)
        ui.activate("documentDetail.deadline.markDone")
        XCTAssertTrue(row.waitForNonExistence(timeout: 20), "the done deadline stayed in Deadlines")
        #if os(iOS)
            // The detail closes with the selection; back from the list (once more if it stayed).
            for _ in 0..<2 where !ui.element("sidebar").exists {
                goBack(ui)
                _ = ui.element("sidebar").waitForExistence(timeout: 5)
            }
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
        #endif
        ui.revealSidebarRow("sidebar.inbox")
        ui.activate("sidebar.inbox")
        XCTAssertTrue(ui.element(Self.electricityBill).waitForExistence(timeout: 10), "the bill left the Inbox")
        #if os(macOS)
            // Open again, as before this step: the matching sheet's audit covers the window behind it, and "No document
            // selected" there is a known false positive of the audit in light (pklnx/dokumentum-legacy#89).
            ui.activate(Self.electricityBill)
            XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
        #endif
    }

    /// The number a sidebar row's VoiceOver value starts with ("5 documents", "5 Dokumente").
    @MainActor
    private func documentCount(_ identifier: String, _ ui: UITestApp) -> Int? {
        let row = ui.element(identifier)
        guard row.waitForExistence(timeout: 10), let value = row.value as? String else { return nil }
        return Int(value.prefix { $0.isNumber })
    }

    /// "Edit Matching…" from Musterbank AG's context menu: a right click on the Mac, a long press on the iPhone.
    @MainActor
    private func openRuleSheet(_ ui: UITestApp) {
        ui.revealSidebarRow(Self.musterbankRow, missingTowards: .bottom)
        let row = ui.element(Self.musterbankRow)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no Musterbank AG row")
        #if os(macOS)
            row.rightClick()
        #else
            row.press(forDuration: 1.2)
        #endif
        ui.activate("matching.edit")
        XCTAssertTrue(ui.element("matching.mode").waitForExistence(timeout: 10), "the rule sheet did not open")
    }

    /// Picks a mode in the sheet's picker by the option's identifier (`matching.mode.<mode>`): on the Mac a radio
    /// button, on the iPhone an item of the picker's menu.
    @MainActor
    private func chooseMode(_ mode: String, _ ui: UITestApp) {
        #if os(iOS)
            ui.activate("matching.mode")
        #endif
        let option = ui.element("matching.mode.\(mode)")
        guard option.waitForExistence(timeout: 10) else {
            let tree = XCTAttachment(string: ui.app.debugDescription)
            tree.name = "tree-no-mode-\(mode)"
            tree.lifetime = .keepAlways
            add(tree)
            XCTFail("no option matching.mode.\(mode)")
            return
        }
        #if os(macOS)
            option.click()
        #else
            option.tap()
        #endif
    }

    @MainActor
    private func focus(_ field: XCUIElement) {
        #if os(macOS)
            field.click()
        #else
            field.tap()
        #endif
    }

    /// Replaces a text field's whole text.
    @MainActor
    private func replaceText(of field: XCUIElement, with text: String) {
        focus(field)
        #if os(macOS)
            field.typeKey("a", modifierFlags: .command)
            field.typeText(text)
        #else
            let length = (field.value as? String)?.count ?? 0
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length + 5) + text)
        #endif
    }

    /// The settings: the iPhone's sheet from the sidebar's toolbar, the Mac's Settings window (⌘,). On the Mac a
    /// document is opened first: the audit covers the library window behind the Settings window too, and its "No
    /// document selected" is a known false positive in light (pklnx/dokumentum-legacy#89).
    @MainActor
    private func openSettings(_ ui: UITestApp) {
        #if os(iOS)
            ui.activate("settings.open")
        #else
            ui.activate(Self.electricityBill)
            XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
            ui.app.typeKey(",", modifierFlags: .command)
        #endif
        XCTAssertTrue(ui.element("settings").waitForExistence(timeout: 20), "the settings did not open")
    }

    /// The settings' own pixels: on the Mac the Settings window is not the library's, so the view's screenshot.
    @MainActor
    private func attachSettingsScreenshot(_ name: String, _ ui: UITestApp) {
        #if os(macOS)
            let attachment = XCTAttachment(screenshot: ui.element("settings").screenshot())
            attachment.name = UITestApp.attachmentName(name)
            attachment.lifetime = .keepAlways
            add(attachment)
        #else
            ui.attachWindowScreenshot(name, to: self)
        #endif
    }

    /// A title whose save fails (`-UITestFailingSaves YES`: every save of the editor fails and is rolled back) says
    /// so under the field, the field shows the stored title again, and typing ends the line (maintainer decision on
    /// pklnx/dokumentum-legacy#74). Launches the app again, with the sample documents as they were.
    @MainActor
    private func checkATitleThatCannotBeSavedSaysSo(_ ui: UITestApp) {
        ui.launch(extraArguments: ["-UITestFailingSaves", "YES"])
        XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
        ui.activate(Self.electricityBill)
        XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
        ui.activate("documentDetail.showInfo")
        let title = ui.element("documentInfo.title")
        XCTAssertTrue(title.waitForExistence(timeout: 20), "no info panel")
        let storedTitle = title.value as? String ?? ""
        let notSaved = ui.element("documentInfo.titleNotSaved")
        XCTAssertFalse(notSaved.exists, "the line shows before any edit")

        #if os(macOS)
            title.click()
            title.typeKey("a", modifierFlags: .command)
            title.typeText(Self.newTitle + "\r")
        #else
            title.tap()
            let length = (title.value as? String)?.count ?? 0
            title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length + 5))
            title.typeText(Self.newTitle + "\n")
        #endif
        XCTAssertTrue(notSaved.waitForExistence(timeout: 10), "no “could not be saved” line")
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", storedTitle), object: title)
        XCTAssertEqual(
            XCTWaiter.wait(for: [restored], timeout: 10), .completed,
            "the field does not show the stored title: \(String(describing: title.value))")
        ui.attachWindowScreenshot("4-title-not-saved", to: self)

        // Typing again ends the line.
        #if os(macOS)
            title.click()
        #else
            title.tap()
        #endif
        title.typeText("X")
        XCTAssertTrue(notSaved.waitForNonExistence(timeout: 10), "the line stayed while typing")
    }

    #if os(iOS)
        /// The compact date pickers' popover on the iPhone (#67, part A of #45): while it is open, the capsule's text,
        /// the chevron beside the month title and today's number are drawn in the picker's own tint
        /// (`DatePickerTint`), not the brand tint, which is 3.87:1 on the capsule and 3.6:1 on the chevron in dark. On
        /// the date picker (the electricity bill's date) and the due-date picker (its deadline): the capsule and the
        /// chevron are at fixed places and are gated at 4.5:1; today's number sits on a disc whose glass follows the
        /// cell, which moves with the day of the run, so it is pinned to the tint and its ratio attached, not gated.
        /// The test depends on the system's identifiers `DatePicker.Show`, `DatePicker.PreviousMonth` and
        /// `DatePicker.NextMonth` and on the day buttons' label starting with "Heute" or "Today"
        /// (`docs/development/ui-tests.md`). Run in dark and in light (`xcrun simctl ui <device> appearance dark`).
        @MainActor
        func testDatePickerTintIsReadableWhileOpen() {
            guard let tint = UITestApp.datePickerTint else {
                XCTFail("the simulator's appearance is unspecified: set it with `xcrun simctl ui <device> appearance`")
                return
            }
            let ui = UITestApp()
            ui.launch()
            defer { ui.app.terminate() }
            XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            ui.activate(Self.electricityBill)
            XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
            ui.activate("documentDetail.showInfo")
            XCTAssertTrue(ui.element("documentInfo.title").waitForExistence(timeout: 20), "no info panel")

            // 1. The date picker: the capsule and the chevron.
            ui.activate("documentInfo.date")
            openPopover(ui, "the date picker")
            let capsule = ui.assertTextContrast("documentInfo.date", in: self)
            if let capsule {
                XCTAssertTrue(
                    TextContrast.isClose(capsule.text, to: tint),
                    "the open capsule's text is not the tint #\(String(format: "%06x", tint)): \(capsule)")
            }
            ui.assertDatePickerChevron(
                ui.app.buttons["DatePicker.Show"], name: "date-picker-chevron", tint: tint, in: self)
            ui.attachWindowScreenshot("date-picker-open", to: self)
            closePopover(ui, "the date picker")

            // 2. The due-date picker: the chevron, and today's number in whatever month today falls.
            addDeadline(ui)
            ui.activate("documentInfo.deadline.date")
            openPopover(ui, "the due-date picker")
            ui.assertDatePickerChevron(
                ui.app.buttons["DatePicker.Show"], name: "due-date-picker-chevron", tint: tint, in: self)
            if let today = stepToToday(ui) {
                ui.measureDatePickerToday(today, name: "due-date-picker-today", tint: tint, in: self)
            }
            ui.attachWindowScreenshot("due-date-picker-open", to: self)
            closePopover(ui, "the due-date picker")
        }

        /// Waits until the compact picker's popover shows (its month button exists) and the window has come to rest.
        @MainActor
        private func openPopover(_ ui: UITestApp, _ name: String) {
            XCTAssertTrue(
                ui.app.buttons["DatePicker.Show"].waitForExistence(timeout: 20), "\(name): the popover did not open")
            ui.waitUntilWindowSettles()
        }

        /// Dismisses the popover by a tap on the area around it and waits until its month button is gone.
        @MainActor
        private func closePopover(_ ui: UITestApp, _ name: String) {
            let dismiss = ui.app.buttons["PopoverDismissRegion"]
            XCTAssertTrue(dismiss.waitForExistence(timeout: 10), "\(name): no area to dismiss the popover by")
            dismiss.tap()
            XCTAssertTrue(
                ui.app.buttons["DatePicker.Show"].waitForNonExistence(timeout: 10), "\(name): the popover stayed open")
        }

        /// "Add Deadline" in the info panel (the form creates its last rows only once scrolled near), then the day's picker.
        @MainActor
        private func addDeadline(_ ui: UITestApp) {
            let add = ui.element("documentInfo.deadline.add")
            for _ in 0..<6 where !add.isHittable {
                ui.element("documentInfo").swipeUp(velocity: .slow)
            }
            ui.activate("documentInfo.deadline.add")
            XCTAssertTrue(
                ui.element("documentInfo.deadline.date").waitForExistence(timeout: 20), "the deadline did not appear")
            let picker = ui.element("documentInfo.deadline.date")
            for _ in 0..<6 where !picker.isHittable {
                ui.element("documentInfo").swipeUp(velocity: .slow)
            }
        }

        /// The button of today's day in the open popover, stepping back (or forward) a month at a time, each step waiting
        /// for the month button's value to change, at most 36 steps: the picker opens on the deadline's month, which is
        /// the run day plus 14 days, so today is in it or the month before, on any day of the year. The label starts with
        /// "Heute" in German and "Today" in English.
        @MainActor
        private func stepToToday(_ ui: UITestApp) -> XCUIElement? {
            let today = ui.app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Heute", "Today")
            ).firstMatch
            let month = ui.app.buttons["DatePicker.Show"]
            for _ in 0..<36 {
                if today.exists { return today }
                let before = month.value as? String ?? month.label
                let previous = ui.app.buttons["DatePicker.PreviousMonth"]
                let next = ui.app.buttons["DatePicker.NextMonth"]
                guard let step = [previous, next].first(where: { $0.exists && $0.isEnabled }) else { break }
                step.tap()
                let changed = XCTNSPredicateExpectation(
                    predicate: NSPredicate { _, _ in
                        MainActor.assumeIsolated { (month.value as? String ?? month.label) != before }
                    }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed, "the month did not change")
            }
            XCTAssertTrue(today.exists, "no button for today within 36 months")
            return today.exists ? today : nil
        }

        /// The navigation bar's back button.
        @MainActor
        private func goBack(_ ui: UITestApp) {
            let back = ui.app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(back.waitForExistence(timeout: 10), "no back button")
            back.tap()
        }
    #endif
}
