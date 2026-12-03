import XCTest

#if os(iOS)
    import UIKit
#endif

/// The library on the sample documents (`-UITestSeed`): the sidebar filters, the tag tree expands,
/// and the detail shows a PDF or why there is none. Rows show their first page's thumbnail, and the detail of a
/// document whose text recognition failed says so and offers "Try again" (pklnx/dokumentum-legacy#6, part 4), one waiting for its
/// suggestions says that (#1, part 3). The sidebar footer's sync line opens "iCloud Sync" (pklnx/dokumentum-legacy#31, with an injected
/// status). The settings show the suggestions switch and the model's availability (#1, part 3, with an injected
/// availability) and, from pklnx/dokumentum-legacy#12's part 3, the "Reminders" section (on, 3 days, 09:00, allowed, the footnote) and, from
/// pklnx/dokumentum-legacy#13's part 2, the "Spotlight" section (on, enabled, the footnote). Deadlines
/// (pklnx/dokumentum-legacy#12, part 2a) lists the open deadlines in day order, the overdue one marked, with a count
/// of overdue plus due soon, and the detail's deadline bar marks one done. On the iPhone the split view is a navigation
/// stack, on the Mac three columns. The Favorites row (pklnx/dokumentum-legacy#14, part 3) counts and lists the two sample favorites.
final class LibrarySmokeTests: XCTestCase {
    // The identifiers and fixed IDs of the app (`AccessibilityID`, `FixtureCatalog`); a UI test
    // cannot see the app's code.
    private static func documentRow(_ number: Int) -> String {
        "documentList.row." + String(format: "5EED0000-0000-4000-8000-%012d", number)
    }

    private static func tagRow(_ number: Int) -> String {
        "sidebar.tag." + String(format: "5EED0001-0000-4000-8000-%012d", number)
    }

    private static func tagDisclosure(_ number: Int) -> String {
        "sidebar.tagDisclosure." + String(format: "5EED0001-0000-4000-8000-%012d", number)
    }

    /// The sample saved view "Stadtwerke Tax" (pklnx/dokumentum-legacy#15, part 4): the electricity bill and the water bill.
    private static let sampleViewRow = "sidebar.savedView.5EED0004-0000-4000-8000-000000000001"

    private static let tax = 1
    private static let important = 2
    private static let auto = 3
    private static let golf = 4
    /// Electricity bill (Tax, Inbox, a PDF), Medical invoice (Tax, Inbox), Water bill (Tax, no file),
    /// Account statement (no tag), Car insurance (Auto, not in the Inbox).
    private static let electricityBill = 1
    private static let medicalInvoice = 2
    private static let waterBill = 3
    private static let accountStatement = 4
    private static let carInsurance = 7
    /// Scanned receipt (Inbox, a file that is not a PDF, so no thumbnail; its text recognition failed).
    private static let scannedReceipt = 9
    /// The annual statement with the long title (Inbox, a PDF whose text recognition failed).
    private static let annualStatement = 6
    /// The letter without a title (Inbox, a PDF waiting for its suggestions, `classify`).
    private static let letterWithoutTitle = 5
    // Deadlines (pklnx/dokumentum-legacy#12, part 2a), relative to the run's `-UITestToday` (`UITestApp.today`): the medical invoice overdue by
    // 2 days, the water bill due in 2, the account statement in 10; the car insurance's is done.

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSidebarFiltersAndOpensAPDF() {
        let ui = UITestApp()
        ui.launch()
        defer { ui.app.terminate() }
        XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
        XCTAssertTrue(ui.element(Self.documentRow(Self.electricityBill)).waitForExistence(timeout: 10))
        // The app opens on the Inbox (PQ1).
        XCTAssertFalse(ui.element(Self.documentRow(Self.accountStatement)).exists, "the start list is not the Inbox")
        ui.attachWindowScreenshot("1-inbox", to: self)
        #if os(macOS)
            assertMacListElements(ui)
        #endif
        assertRowsShowThumbnails(ui)

        #if os(iOS)
            // The iPhone opens on the Inbox list; back to the sidebar.
            goBack(ui)
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
            ui.attachWindowScreenshot("2-sidebar", to: self)
        #endif
        // Every sidebar row tells VoiceOver its count (pklnx/dokumentum-legacy#47, from the reviews of pklnx/dokumentum-legacy#53), and the app's own elements
        // pass the system's accessibility audit (plan of pklnx/dokumentum-legacy#3, part 5).
        assertEverySidebarRowHasACount(ui)
        ui.auditAccessibility("sidebar", in: self)

        // A chevron expands the tag's nested tags and does not select the tag.
        XCTAssertFalse(ui.element(Self.tagRow(Self.golf)).exists, "Golf is shown before Auto is expanded")
        ui.revealSidebarRow(Self.tagDisclosure(Self.auto), missingTowards: .bottom)
        ui.activate(Self.tagDisclosure(Self.auto))
        XCTAssertTrue(ui.element(Self.tagRow(Self.golf)).waitForExistence(timeout: 10), "Golf did not appear")
        #if os(iOS)
            XCTAssertTrue(ui.element("sidebar").exists, "the chevron left the sidebar")
            XCTAssertFalse(ui.element(Self.documentRow(Self.carInsurance)).exists, "the chevron selected Auto")
            XCTAssertFalse(ui.element("documentList").exists, "the chevron opened a list")
        #else
            XCTAssertTrue(ui.element(Self.documentRow(Self.electricityBill)).exists, "the chevron changed the list")
            XCTAssertFalse(ui.element(Self.documentRow(Self.carInsurance)).exists, "the chevron selected Auto")
        #endif
        ui.attachWindowScreenshot("3-tags-expanded", to: self)

        // Tax lists only its documents.
        ui.revealSidebarRow(Self.tagRow(Self.tax), missingTowards: .bottom)
        ui.activate(Self.tagRow(Self.tax))
        XCTAssertTrue(ui.element(Self.documentRow(Self.waterBill)).waitForExistence(timeout: 10), "Tax not shown")
        XCTAssertTrue(ui.element(Self.documentRow(Self.electricityBill)).exists)
        XCTAssertTrue(ui.element(Self.documentRow(Self.medicalInvoice)).exists)
        XCTAssertFalse(ui.element(Self.documentRow(Self.accountStatement)).exists, "a document without Tax")
        XCTAssertFalse(ui.element(Self.documentRow(Self.carInsurance)).exists, "a document without Tax")
        ui.attachWindowScreenshot("4-tag-tax", to: self)

        // Favorites (pklnx/dokumentum-legacy#14, part 3): the row counts 2 and lists the electricity bill and the car insurance.
        #if os(iOS)
            goBack(ui)
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
        #endif
        ui.revealSidebarRow("sidebar.favorites")
        let favoritesCount = ui.app.descendants(matching: .any).matching(identifier: "sidebar.favorites")
            .matching(NSPredicate(format: "value BEGINSWITH %@", "2 ")).firstMatch
        XCTAssertTrue(favoritesCount.waitForExistence(timeout: 10), "the Favorites row does not count 2")
        ui.activate("sidebar.favorites")
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.carInsurance)).waitForExistence(timeout: 10), "Favorites is empty")
        XCTAssertTrue(ui.element(Self.documentRow(Self.electricityBill)).exists)
        XCTAssertFalse(ui.element(Self.documentRow(Self.medicalInvoice)).exists, "a document that is no favorite")
        XCTAssertFalse(ui.element(Self.documentRow(Self.waterBill)).exists, "a document that is no favorite")
        ui.attachWindowScreenshot("favorites", to: self)

        // The sample saved view (pklnx/dokumentum-legacy#15, part 4) under "Views" lists its two documents, Stadtwerke Musterstadt with Tax:
        // not the medical invoice, which has Tax from another correspondent.
        #if os(iOS)
            goBack(ui)
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
        #endif
        ui.revealSidebarRow(Self.sampleViewRow)
        ui.activate(Self.sampleViewRow)
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.medicalInvoice)).waitForNonExistence(timeout: 10),
            "the view lists the medical invoice")
        XCTAssertTrue(ui.element(Self.documentRow(Self.waterBill)).waitForExistence(timeout: 10), "the view is empty")
        XCTAssertTrue(ui.element(Self.documentRow(Self.electricityBill)).exists)
        ui.attachWindowScreenshot("4b-saved-view", to: self)

        // A document with a file shows its PDF.
        ui.activate(Self.documentRow(Self.electricityBill))
        XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
        ui.attachWindowScreenshot("5-pdf", to: self)
        ui.auditAccessibility("pdf", in: self)

        #if os(iOS)
            goBack(ui)
        #endif

        // A document without a file says it is still downloading.
        ui.activate(Self.documentRow(Self.waterBill))
        XCTAssertTrue(
            ui.element("documentDetail.stillDownloading").waitForExistence(timeout: 20), "no “Still downloading”")
        XCTAssertFalse(ui.element("documentDetail.pdf").exists)
        ui.attachWindowScreenshot("6-still-downloading", to: self)
        #if os(macOS)
            // The placeholder's title and description are primary and reach 4.5:1 (pklnx/dokumentum-legacy#82 P1, pklnx/dokumentum-legacy#89), measured from
            // their own pixels: the audit fails regular-weight text in light whatever its colour (plan of pklnx/dokumentum-legacy#89).
            ui.assertTextContrast("documentDetail.stillDownloading", in: self)
            ui.assertTextContrast("documentDetail.stillDownloading.description", in: self)

            // A file that is not a PDF says it cannot be shown (pklnx/dokumentum-legacy#89). The Inbox does not list the water bill, so
            // the selection clears first.
            ui.activate("sidebar.inbox")
            ui.activate(Self.documentRow(Self.scannedReceipt))
            XCTAssertTrue(
                ui.element("documentDetail.unreadable").waitForExistence(timeout: 20), "no “This PDF cannot be shown”")
            XCTAssertFalse(ui.element("documentDetail.pdf").exists)
            ui.attachWindowScreenshot("7-unreadable", to: self)
            ui.assertTextContrast("documentDetail.unreadable", in: self)
            ui.assertTextContrast("documentDetail.unreadable.description", in: self)
        #else
            // The annual statement is in the Inbox: back to the sidebar first. The Inbox row in full view before the
            // tap, and the Inbox's list as the tap's signal (pklnx/dokumentum-legacy#168).
            goBack(ui)
            goBack(ui)
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
            ui.revealSidebarRow("sidebar.inbox")
            ui.activate("sidebar.inbox")
            XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 10), "the Inbox did not open")
        #endif
        ui.activate(Self.documentRow(Self.annualStatement))
        XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
        assertFailedProcessingCanBeTriedAgain(ui)
        #if os(iOS)
            goBack(ui)
        #endif
        assertClassifyLine(ui)
        assertDeadlines(ui)
        ui.app.terminate()

        // The sync status line of a CloudKit store, injected (`-UITestSyncStatus`, pklnx/dokumentum-legacy#31 T7): a problem and "on".
        assertSyncStatusFooter(status: "storageFull", showsCode: true)
        assertSyncStatusFooter(status: "on", showsCode: false)

        // The suggestions settings with an injected availability (`-UITestClassifierAvailability`, #1 part 3): turned
        // off in the system (the switch disabled, the reason shown) and getting ready (the switch works).
        assertSuggestionsSettings(
            availability: "appleIntelligenceNotEnabled", switchIsEnabled: false, spotlightUnavailable: true)
        // The second launch also checks the "Reminders" (pklnx/dokumentum-legacy#12, part 3) and "Spotlight" (pklnx/dokumentum-legacy#13, part 2) sections.
        assertSuggestionsSettings(availability: "notReady", switchIsEnabled: true, checksReminders: true)
    }

    #if os(iOS)
        /// The saved view's Delete swipe action is the icon and the word white on the destructive fill (pklnx/dokumentum-legacy#464), not on
        /// the system red (3.4 to 3.6:1): measured on its own screenshot, the background pinned as for Move to Trash
        /// (`TrashSmokeTests`). At least 5 components: the icon is 1, and every letter adds at least one ("Delete" 7
        /// in English, "Löschen" 10 in German), so a title of four letters or more passes and the icon alone (the
        /// document row's layout, with the title below the capsule) fails. The swipe is closed again; no view is
        /// deleted.
        @MainActor
        func testSavedViewDeleteSwipeIsTheDestructiveFill() {
            let ui = UITestApp()
            ui.launch()
            defer { ui.app.terminate() }
            XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
            goBack(ui)
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
            ui.revealSidebarRow(Self.sampleViewRow)
            let row = ui.element(Self.sampleViewRow)
            row.swipeLeft()
            let delete = ui.element("savedView.swipe.delete")
            XCTAssertTrue(delete.waitForExistence(timeout: 10), "no Delete swipe action on the saved view")
            ui.attachWindowScreenshot("saved-view-delete-swipe", to: self)
            ui.assertSwipeActionFill(
                "savedView.swipe.delete", onFill: UITestApp.destructiveFill, minimumComponents: 5, in: self)
            row.swipeRight()
            XCTAssertTrue(delete.waitForNonExistence(timeout: 10), "the Delete swipe action stayed open")
            XCTAssertTrue(row.exists, "the saved view is gone")
        }
    #endif

    /// Deadlines (pklnx/dokumentum-legacy#12, part 2a): the sidebar row counts 2 (overdue, and due within the default 3 days; maintainer
    /// decision Q7), the list shows the three open deadlines by day, the overdue medical invoice first, and not the done
    /// car insurance or a document without a deadline. The overdue row says so in words: its VoiceOver sentence ends
    /// with the status word of the detail bar, whose identifier names the overdue status (tests read no localized text).
    /// The medical invoice's bar passes the audit over its PDF (not over a placeholder, whose description the audit fails
    /// in light whatever its contrast, pklnx/dokumentum-legacy#89). The water bill's "Edit…" opens the info panel's "Deadline" section, and its
    /// "Mark as Done" takes it out of the list and the count.
    @MainActor
    private func assertDeadlines(_ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line) {
        #if os(iOS)
            // From the letter's detail back to the sidebar.
            goBack(ui)
            goBack(ui)
            XCTAssertTrue(
                ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back", file: file,
                line: line)
        #endif
        ui.revealSidebarRow("sidebar.deadlines", file: file, line: line)
        XCTAssertTrue(
            Self.waitForCount(2, of: ui.element("sidebar.deadlines")), "the Deadlines count is not 2", file: file,
            line: line)
        // The whole value, not only its count (review N2 of pklnx/dokumentum-legacy#219): it says "overdue or due soon", so it differs from
        // the "2 documents" of the Important tag, which also counts 2 (tests read no localized text).
        let important = ui.element(Self.tagRow(Self.important))
        XCTAssertTrue(
            Self.waitForCount(2, of: important), "the Important tag does not count 2", file: file, line: line)
        let deadlinesValue = ui.element("sidebar.deadlines").value as? String ?? ""
        let documentsValue = important.value as? String ?? ""
        XCTAssertNotEqual(
            deadlinesValue, documentsValue, "the Deadlines row reads as documents: \(deadlinesValue)", file: file,
            line: line)
        ui.activate("sidebar.deadlines", file: file, line: line)
        let medical = ui.element(Self.documentRow(Self.medicalInvoice))
        let water = ui.element(Self.documentRow(Self.waterBill))
        let statement = ui.element(Self.documentRow(Self.accountStatement))
        XCTAssertTrue(medical.waitForExistence(timeout: 10), "Deadlines did not open", file: file, line: line)
        XCTAssertTrue(water.exists && statement.exists, "an open deadline is missing", file: file, line: line)
        XCTAssertFalse(
            ui.element(Self.documentRow(Self.carInsurance)).exists, "a done deadline", file: file, line: line)
        XCTAssertFalse(
            ui.element(Self.documentRow(Self.electricityBill)).exists, "a document without a deadline", file: file,
            line: line)
        XCTAssertLessThan(medical.frame.minY, water.frame.minY, "not in day order", file: file, line: line)
        XCTAssertLessThan(water.frame.minY, statement.frame.minY, "not in day order", file: file, line: line)
        let medicalLabel = medical.label
        let waterLabel = water.label
        ui.attachWindowScreenshot("14-deadlines", to: self)

        // The overdue one: the bar's identifier names the status, and the row's sentence has the bar's words.
        ui.activate(Self.documentRow(Self.medicalInvoice), file: file, line: line)
        let overdue = ui.element("documentDetail.deadline.overdue")
        XCTAssertTrue(
            overdue.waitForExistence(timeout: 20), "the medical invoice is not overdue", file: file, line: line)
        let overdueWord = Self.statusWord(of: overdue)
        XCTAssertFalse(overdueWord.isEmpty, "the bar has no text: \(overdue)", file: file, line: line)
        XCTAssertTrue(
            medicalLabel.hasSuffix(", " + overdueWord),
            "the overdue row does not say so: \(medicalLabel) / \(overdueWord)", file: file, line: line)
        XCTAssertFalse(
            waterLabel.contains(overdueWord), "the water bill's row reads as overdue", file: file, line: line)
        XCTAssertTrue(
            ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear", file: file,
            line: line)
        XCTAssertTrue(
            ui.element("documentDetail.deadline.markDone").exists, "no “Mark as Done”", file: file, line: line)
        ui.attachWindowScreenshot("15-deadline-overdue", to: self)
        #if os(macOS)
            ui.assertTextContrast("documentDetail.deadline.overdue", in: self, file: file, line: line)
        #endif
        ui.auditAccessibility("deadline-overdue", in: self, file: file, line: line)
        #if os(iOS)
            goBack(ui)
        #endif

        // The water bill: due in 2 days, above "Still downloading", with its buttons.
        ui.activate(Self.documentRow(Self.waterBill), file: file, line: line)
        let upcoming = ui.element("documentDetail.deadline.upcoming")
        XCTAssertTrue(upcoming.waitForExistence(timeout: 20), "no deadline bar", file: file, line: line)
        let upcomingWord = Self.statusWord(of: upcoming)
        XCTAssertFalse(upcomingWord.isEmpty, "the bar has no text: \(upcoming)", file: file, line: line)
        XCTAssertTrue(
            waterLabel.hasSuffix(", " + upcomingWord), "the row's sentence lacks the status: \(waterLabel)",
            file: file, line: line)
        XCTAssertTrue(
            ui.element("documentDetail.stillDownloading").waitForExistence(timeout: 20), "no “Still downloading”",
            file: file, line: line)
        XCTAssertTrue(ui.element("documentDetail.deadline.edit").exists, "no “Edit…”", file: file, line: line)
        ui.attachWindowScreenshot("16-deadline-bar", to: self)
        #if os(macOS)
            ui.assertTextContrast("documentDetail.deadline.upcoming", in: self, file: file, line: line)
        #endif

        // "Edit…" opens the info panel at its deadline: the day's picker, the label, "Completed" and "Remove".
        ui.activate("documentDetail.deadline.edit", file: file, line: line)
        XCTAssertTrue(
            ui.element("documentInfo.deadline.date").waitForExistence(timeout: 20), "“Edit…” opened no info panel",
            file: file, line: line)
        #if os(iOS)
            // The first section's Favorite and number rows (pklnx/dokumentum-legacy#14, part 3), and the water bill's collision line, push the
            // deadline's last rows below the sheet's fold: the form creates them only once scrolled near.
            for _ in 0..<4 where !ui.element("documentInfo.deadline.remove").isHittable {
                ui.element("documentInfo").swipeUp(velocity: .slow)
            }
        #endif
        for identifier in ["documentInfo.deadline.label", "documentInfo.deadline.done", "documentInfo.deadline.remove"]
        {
            XCTAssertTrue(ui.element(identifier).exists, "no \(identifier)", file: file, line: line)
        }
        XCTAssertFalse(
            ui.element("documentInfo.deadline.add").exists, "“Add Deadline” with a deadline", file: file, line: line)
        ui.attachWindowScreenshot("17-deadline-info", to: self)
        #if os(iOS)
            ui.activate("documentInfo.done", file: file, line: line)
        #else
            ui.app.typeKey("i", modifierFlags: .command)
        #endif
        XCTAssertTrue(
            ui.element("documentInfo.deadline.date").waitForNonExistence(timeout: 10), "the info panel stayed open",
            file: file, line: line)

        // "Mark as Done": out of the list, and the count goes to 1.
        ui.activate("documentDetail.deadline.markDone", file: file, line: line)
        XCTAssertTrue(
            water.waitForNonExistence(timeout: 20), "the done deadline stayed in the list", file: file, line: line)
        XCTAssertTrue(medical.exists && statement.exists, file: file, line: line)
        #if os(iOS)
            // The detail closes with the selection; back from the list (once more if it stayed).
            for _ in 0..<2 where !ui.element("sidebar").exists {
                goBack(ui)
                _ = ui.element("sidebar").waitForExistence(timeout: 5)
            }
            XCTAssertTrue(
                ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back", file: file,
                line: line)
        #endif
        XCTAssertTrue(
            Self.waitForCount(1, of: ui.element("sidebar.deadlines")), "the Deadlines count did not go to 1",
            file: file, line: line)
    }

    /// The last part of a deadline bar's text, its status ("Overdue", "Überfällig"): the label on the iPhone, the value
    /// on the Mac (a static text), with the parts joined by " · " as shown or by ", " as spoken.
    @MainActor
    private static func statusWord(of element: XCUIElement) -> String {
        let text = element.label.isEmpty ? (element.value as? String ?? "") : element.label
        return text.components(separatedBy: " · ").last?.components(separatedBy: ", ").last ?? ""
    }

    /// Waits until a sidebar row's VoiceOver value ("2 overdue or due soon", "3 documents") starts with `count`.
    @MainActor
    private static func waitForCount(_ count: Int, of element: XCUIElement) -> Bool {
        let predicate = NSPredicate { object, _ in
            guard let element = object as? XCUIElement, element.exists else { return false }
            return (element.value as? String)?.hasPrefix("\(count) ") == true
        }
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 20) == .completed
    }

    /// The letter without a title waits for its suggestions (`classify`): the detail says "Suggesting metadata…" above
    /// its PDF, without "Try again", and passes the audit; on the Mac the line's text reaches 4.5:1.
    @MainActor
    private func assertClassifyLine(_ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line) {
        ui.activate(Self.documentRow(Self.letterWithoutTitle), file: file, line: line)
        XCTAssertTrue(
            ui.element("documentDetail.processing.classify").waitForExistence(timeout: 20),
            "no “Suggesting metadata…”", file: file, line: line)
        XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear")
        XCTAssertFalse(ui.element("documentDetail.processing.retry").exists, "“Try again” while classifying")
        ui.attachWindowScreenshot("12-processing-classify", to: self)
        #if os(macOS)
            ui.assertTextContrast("documentDetail.processing.classify", in: self, file: file, line: line)
        #endif
        ui.auditAccessibility("processing-classify", in: self, file: file, line: line)
    }

    /// With `-UITestClassifierAvailability <availability>` the settings (the Mac's Settings window through ⌘,, the
    /// iPhone's sheet from the sidebar's toolbar) show the switch, enabled or not, the availability's note and the
    /// privacy statement, and pass the audit. An enabled switch turns off and on again (the in-memory launch keeps the
    /// switch in a suite of its own, never this Mac's real setting). With `checksReminders`, the "Reminders" section too
    /// (`assertRemindersSettings`).
    @MainActor
    private func assertSuggestionsSettings(
        availability: String, switchIsEnabled: Bool, checksReminders: Bool = false, spotlightUnavailable: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let ui = UITestApp()
        ui.launch(
            extraArguments: ["-UITestClassifierAvailability", availability]
                + (spotlightUnavailable ? ["-UITestSpotlightUnavailable", "YES"] : []))
        defer { ui.app.terminate() }
        XCTAssertTrue(
            ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch", file: file,
            line: line)
        #if os(iOS)
            goBack(ui)
            ui.activate("settings.open", file: file, line: line)
        #else
            // The audit covers the library window behind the Settings window too: a PDF there, not "No document
            // selected", whose text the audit fails in light whatever its contrast (a known false positive, pklnx/dokumentum-legacy#89). The
            // car insurance (in All Documents): its deadline is done, so the detail has no bar at its top. With the
            // "Reminders" section (pklnx/dokumentum-legacy#12, part 3) the taller Settings window covers that place, and the audit failed the
            // electricity bill's due-date suggestion under it ("Contrast failed").
            ui.activate("sidebar.all", file: file, line: line)
            ui.activate(Self.documentRow(Self.carInsurance), file: file, line: line)
            XCTAssertTrue(
                ui.element("documentDetail.pdf").waitForExistence(timeout: 20), "the PDF did not appear", file: file,
                line: line)
            ui.app.typeKey(",", modifierFlags: .command)
            // The Settings window has a toolbar tab per section (maintainer decision on PR pklnx/dokumentum-legacy#231); "Suggestions" first.
            openSettingsTab(.suggestions, ui, file: file, line: line)
        #endif
        let toggle = ui.element("settings.suggestions.switch")
        XCTAssertTrue(toggle.waitForExistence(timeout: 20), "the settings did not open", file: file, line: line)
        XCTAssertEqual(toggle.isEnabled, switchIsEnabled, "the switch's state", file: file, line: line)
        XCTAssertEqual(Self.isOn(toggle), true, "the switch is on by default", file: file, line: line)
        XCTAssertTrue(
            ui.element("settings.suggestions.availability").exists, "no availability note", file: file, line: line)
        XCTAssertTrue(
            ui.element("settings.suggestions.privacy").exists, "no privacy statement", file: file, line: line)
        attachSettingsScreenshot(ui, "13-settings-\(availability)")
        ui.assertTextContrast("settings.suggestions.availability", in: self, file: file, line: line)
        ui.assertTextContrast("settings.suggestions.privacy", in: self, file: file, line: line)
        #if os(iOS)
            // The system "Done" in its glass capsule: accepted in the audit, so measured here (pklnx/dokumentum-legacy#136, pklnx/dokumentum-legacy#139).
            ui.assertTextContrast("settings.done", in: self, file: file, line: line)
        #endif
        ui.auditAccessibility(
            "settings-\(availability)", in: self, scope: Self.settingsAuditScope, file: file, line: line)

        if switchIsEnabled {
            Self.flip(toggle)
            XCTAssertTrue(
                Self.waitForValue(toggle, on: false), "the switch did not turn off", file: file, line: line)
            Self.flip(toggle)
            XCTAssertTrue(Self.waitForValue(toggle, on: true), "the switch did not turn on", file: file, line: line)
        }
        if checksReminders {
            #if os(macOS)
                openSettingsTab(.matching, ui, file: file, line: line)
                openSettingsTab(.reminders, ui, file: file, line: line)
            #endif
            assertRemindersSettings(ui, file: file, line: line)
            #if os(macOS)
                openSettingsTab(.spotlight, ui, file: file, line: line)
            #endif
            assertSpotlightSettings(ui, file: file, line: line)
        }
        if spotlightUnavailable {
            #if os(macOS)
                openSettingsTab(.spotlight, ui, file: file, line: line)
            #endif
            assertSpotlightUnavailable(ui, file: file, line: line)
        }
        #if os(iOS)
            ui.activate("settings.done", file: file, line: line)
            XCTAssertTrue(
                ui.element("sidebar").waitForExistence(timeout: 10), "the sheet did not close", file: file, line: line)
        #endif
    }

    /// The settings audits' scope (pklnx/dokumentum-legacy#285). On the iPhone the audit scrolls the sheet to its end and also reports the
    /// "Backup" section after "Spotlight" (`archiveExport.*`, `archiveImport.*`: "Dynamic Type unsupported" on the
    /// foot row, "Contrast nearly passed" on "Export Archive", each in some runs only), which the archive tests audit
    /// themselves (`ArchiveExportSmokeTests`, `ArchiveImportSmokeTests`); so the settings audits count the settings'
    /// own identifiers (`settings.*`, the matching section's `matching.*`), as the audit of pklnx/dokumentum-legacy#279. The Mac's window
    /// shows the form whole and keeps the audits unscoped.
    private static let settingsAuditScope: [String]? = {
        #if os(iOS)
            ["settings.", "matching."]
        #else
            nil
        #endif
    }()

    /// The settings' "Reminders" section (pklnx/dokumentum-legacy#12, part 3; maintainer decisions Q3–Q5): on, 3 days before, at 09:00 (each
    /// picker's identifier names its value, so no localized text is read), "allowed" (the launch's in-memory center
    /// answers `authorized` through `-UITestNotifications`, so there is no "Allow Notifications"), and the footnote
    /// on what a reminder shows. It passes the audit, and on the Mac its texts reach the contrast.
    @MainActor
    private func assertRemindersSettings(_ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line) {
        let footnote = ui.element("settings.reminders.footnote")
        let toggle = ui.element("settings.reminders.switch")
        #if os(iOS)
            // The section is after "Matching": its switch scrolled to just below the navigation bar, so no row of
            // "Matching" lies under the translucent bar (the audit fails an element there, "Contrast failed") and the
            // section's texts stand high enough for the audit's larger text sizes (scrolled only as far as its own
            // footnote, the audit failed the status line: "Dynamic Type font sizes are partially unsupported"; pklnx/dokumentum-legacy#224).
            for _ in 0..<6 where !(toggle.exists && toggle.isHittable) {
                ui.element("settings").swipeUp(velocity: .slow)
            }
            Self.scroll(toggle, toTop: ui.app.navigationBars.firstMatch.frame.maxY + 60, in: ui.element("settings"))
        #endif
        XCTAssertTrue(footnote.waitForExistence(timeout: 10), "no reminders footnote", file: file, line: line)
        XCTAssertTrue(toggle.exists, "no reminders switch", file: file, line: line)
        XCTAssertEqual(Self.isOn(toggle), true, "reminders are on by default", file: file, line: line)
        XCTAssertTrue(ui.element("settings.reminders.lead.3").exists, "not 3 days before", file: file, line: line)
        XCTAssertTrue(ui.element("settings.reminders.time.0900").exists, "not at 09:00", file: file, line: line)
        XCTAssertTrue(
            ui.element("settings.reminders.status.authorized").exists, "not allowed", file: file, line: line)
        XCTAssertFalse(
            ui.element("settings.reminders.allow").exists, "Allow Notifications while allowed", file: file, line: line)
        attachSettingsScreenshot(ui, "18-settings-reminders")
        // On the iPhone too (pklnx/dokumentum-legacy#285): the audit sees the status line and the footnote only under the bar, where it
        // accepts their issues; here they stand in full view.
        ui.assertTextContrast("settings.reminders.status.authorized", in: self, file: file, line: line)
        ui.assertTextContrast("settings.reminders.footnote", in: self, file: file, line: line)
        #if os(iOS)
            // The audit does not report a footnote cut to one line (pklnx/dokumentum-legacy#285, counter-proof `.lineLimit(1)`: it listed no
            // issue for it), so its height is checked: at least the lines its text needs at its width, by a lower
            // bound (regular callout font at the app's launch content size, no word wrap), which a truncated
            // footnote falls short of (pklnx/dokumentum-legacy#287, N3: the runner's own size is not the app's).
            let font = UITestApp.preferredFont(forTextStyle: .callout)
            let textWidth = (footnote.label as NSString).size(withAttributes: [.font: font]).width
            let lines = (textWidth / max(footnote.frame.width, 1)).rounded(.up)
            XCTAssertGreaterThanOrEqual(
                footnote.frame.height, lines * font.lineHeight * 0.9,
                "the Reminders footnote is truncated: \(footnote.frame.height) pt for \(lines) lines",
                file: file, line: line)
        #endif
        ui.auditAccessibility("settings-reminders", in: self, scope: Self.settingsAuditScope, file: file, line: line)
    }

    /// The settings' "Spotlight" section (pklnx/dokumentum-legacy#13, part 2; Q1, Q2), after "Reminders": "Show Documents in Spotlight" on by
    /// default (the launch's in-memory index and suite, never this device's), enabled (the in-memory index can index),
    /// no unavailability note, and the footnote. It passes the audit, and on the Mac its footnote reaches the contrast.
    @MainActor
    private func assertSpotlightSettings(_ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line) {
        let footnote = ui.element("settings.spotlight.footnote")
        // The section is the last one: scrolled into view on the iPhone (the Mac's window shows it whole).
        #if os(iOS)
            for _ in 0..<6 where !(footnote.exists && footnote.isHittable) {
                ui.element("settings").swipeUp(velocity: .slow)
            }
        #endif
        XCTAssertTrue(footnote.waitForExistence(timeout: 10), "no Spotlight footnote", file: file, line: line)
        let toggle = ui.element("settings.spotlight.switch")
        XCTAssertTrue(toggle.exists, "no Spotlight switch", file: file, line: line)
        XCTAssertEqual(Self.isOn(toggle), true, "Spotlight is on by default", file: file, line: line)
        XCTAssertTrue(toggle.isEnabled, "the Spotlight switch is disabled", file: file, line: line)
        XCTAssertFalse(
            ui.element("settings.spotlight.unavailable").exists, "“not available” with an index", file: file,
            line: line)
        attachSettingsScreenshot(ui, "19-settings-spotlight")
        // On the iPhone too (pklnx/dokumentum-legacy#285): the audit lists a low-contrast footnote there under an element without an
        // identifier, which does not fail the test (the mutation run of pklnx/dokumentum-legacy#285), so the measurement is the check.
        ui.assertTextContrast("settings.spotlight.footnote", in: self, file: file, line: line)
        ui.auditAccessibility("settings-spotlight", in: self, scope: Self.settingsAuditScope, file: file, line: line)
    }

    /// With `-UITestSpotlightUnavailable YES` (a device that cannot index; review B N5 of pklnx/dokumentum-legacy#231): the "Spotlight" switch
    /// is disabled and the note says why.
    @MainActor
    private func assertSpotlightUnavailable(_ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line) {
        let note = ui.element("settings.spotlight.unavailable")
        #if os(iOS)
            for _ in 0..<6 where !(note.exists && note.isHittable) {
                ui.element("settings").swipeUp(velocity: .slow)
            }
        #endif
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no “not available” note", file: file, line: line)
        let toggle = ui.element("settings.spotlight.switch")
        XCTAssertTrue(toggle.exists, "no Spotlight switch", file: file, line: line)
        XCTAssertFalse(toggle.isEnabled, "the Spotlight switch is enabled without an index", file: file, line: line)
        attachSettingsScreenshot(ui, "19-settings-spotlight-unavailable")
    }

    /// Drags the form so that `element`'s top stands at `top` (iPhone), slowly and held at the end, so the list does not
    /// coast on.
    @MainActor
    private static func scroll(_ element: XCUIElement, toTop top: CGFloat, in list: XCUIElement) {
        let delta = element.frame.minY - top
        guard abs(delta) > 8 else { return }
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: delta > 0 ? 0.8 : 0.3))
        start.press(
            forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -delta)), withVelocity: .slow,
            thenHoldForDuration: 0.5)
    }

    /// The settings' own pixels: on the Mac the Settings window is not the library's, so the view's screenshot.
    @MainActor
    private func attachSettingsScreenshot(_ ui: UITestApp, _ name: String) {
        #if os(macOS)
            let attachment = XCTAttachment(screenshot: ui.element("settings").screenshot())
            attachment.name = UITestApp.attachmentName(name)
            attachment.lifetime = .keepAlways
            add(attachment)
        #else
            ui.attachWindowScreenshot(name, to: self)
        #endif
    }

    /// A switch's value: "1"/"0" on the iPhone, a number on the Mac.
    @MainActor
    private static func isOn(_ toggle: XCUIElement) -> Bool? {
        switch toggle.value {
        case let number as NSNumber: number.boolValue
        case let text as String: text == "1"
        default: nil
        }
    }

    /// Flips a switch: a click on the Mac; on the iPhone a tap at its trailing end, where the control is (a tap on
    /// the row's centre lands on the label).
    @MainActor
    private static func flip(_ toggle: XCUIElement) {
        #if os(macOS)
            toggle.click()
        #else
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        #endif
    }

    /// Waits until the switch shows `on`, by its value (a number on the Mac, text on the iPhone), bounded.
    @MainActor
    private static func waitForValue(_ toggle: XCUIElement, on: Bool) -> Bool {
        let format = on ? "value == 1 OR value == '1'" : "value == 0 OR value == '0'"
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: toggle)
        return XCTWaiter().wait(for: [expectation], timeout: 10) == .completed
    }

    /// With `-UITestSyncStatus <status>` the sidebar footer shows the CloudKit store's line (`sidebar.syncStatus`, not
    /// the in-memory store's "Sync off"), primary text on the bar that reaches 4.5:1 on the Mac (light and dark through
    /// `TEST_RUNNER_DOKUMENTUM_UI_APPEARANCE`), and activating it opens "iCloud Sync" (a popover on the Mac, a sheet on
    /// the iPhone) with the line and, for a problem, its CloudKit code.
    @MainActor
    private func assertSyncStatusFooter(
        status: String, showsCode: Bool, file: StaticString = #filePath, line: UInt = #line
    ) {
        let ui = UITestApp()
        ui.launch(extraArguments: ["-UITestSyncStatus", status])
        defer { ui.app.terminate() }
        XCTAssertTrue(
            ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch", file: file,
            line: line)
        #if os(iOS)
            goBack(ui)
        #endif
        let footer = ui.element("sidebar.syncStatus")
        XCTAssertTrue(footer.waitForExistence(timeout: 20), "no sync status line", file: file, line: line)
        XCTAssertFalse(
            ui.element("sidebar.syncOff").exists, "the store's line instead of the status", file: file, line: line)
        ui.attachWindowScreenshot("10-sync-status-\(status)", to: self)
        #if os(macOS)
            ui.assertTextContrast("sidebar.syncStatus", in: self, file: file, line: line)
        #endif
        ui.activate("sidebar.syncStatus", file: file, line: line)
        XCTAssertTrue(
            ui.element("syncStatus.detail.line").waitForExistence(timeout: 20), "“iCloud Sync” did not open",
            file: file,
            line: line)
        XCTAssertEqual(
            ui.element("syncStatus.detail.code").exists, showsCode, "the CloudKit code", file: file, line: line)
        if showsCode {
            // A static text reads its text as the label on the iPhone and as the value on the Mac.
            let code = ui.element("syncStatus.detail.code")
            XCTAssertTrue(
                [code.label, code.value as? String ?? ""].contains("CKError 25"), "the code: \(code.label)", file: file,
                line: line)
        }
        ui.attachWindowScreenshot("11-sync-detail-\(status)", to: self)
        #if os(iOS)
            ui.activate("syncStatus.detail.done", file: file, line: line)
        #else
            ui.app.typeKey(.escape, modifierFlags: [])
        #endif
        XCTAssertTrue(
            footer.waitForExistence(timeout: 10), "the sidebar did not come back", file: file, line: line)
    }

    /// The annual statement is open: above its PDF the detail says that text recognition failed, with "Try again"
    /// (pklnx/dokumentum-legacy#6, P2), and passes the audit (over the PDF: the placeholders' descriptions are a known false positive in light,
    /// see `assertTextContrast`); "Try again" sets it back to pending (the UI test's in-memory store runs no queue, so
    /// it stays there), and the button goes. On the Mac the line's text reaches 4.5:1 in light and dark, measured from
    /// its own pixels.
    @MainActor
    private func assertFailedProcessingCanBeTriedAgain(
        _ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(
            ui.element("documentDetail.processing.failed").waitForExistence(timeout: 20),
            "no “Text recognition failed”", file: file, line: line)
        XCTAssertTrue(ui.element("documentDetail.processing.retry").exists, "no “Try again”", file: file, line: line)
        ui.attachWindowScreenshot("8-processing-failed", to: self)
        #if os(macOS)
            ui.assertTextContrast("documentDetail.processing.failed", in: self, file: file, line: line)
        #endif
        ui.auditAccessibility("processing-failed", in: self, file: file, line: line)

        ui.activate("documentDetail.processing.retry", file: file, line: line)
        XCTAssertTrue(
            ui.element("documentDetail.processing.pending").waitForExistence(timeout: 20),
            "“Try again” did not set the document back to pending", file: file, line: line)
        XCTAssertFalse(ui.element("documentDetail.processing.failed").exists, file: file, line: line)
        XCTAssertFalse(ui.element("documentDetail.processing.retry").exists, file: file, line: line)
        ui.attachWindowScreenshot("9-processing-pending", to: self)
    }

    /// The Inbox's rows show their first page's thumbnail at the leading edge (pklnx/dokumentum-legacy#6, P1); the Scanned receipt has none
    /// (its file is not a PDF) and shows the placeholder. The thumbnail is hidden from VoiceOver, so it is compared
    /// in the rows' own pixels: the leading 72 × 60 pt of a row with a thumbnail differ from a row with the placeholder
    /// in at least a quarter of the thumbnail's area (a white page on the grey placeholder, in light and dark). With
    /// both showing the placeholder they are the same.
    @MainActor
    private func assertRowsShowThumbnails(_ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line) {
        let withThumbnail = ui.element(Self.documentRow(Self.electricityBill))
        let placeholder = ui.element(Self.documentRow(Self.scannedReceipt))
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10), "no Scanned receipt row", file: file, line: line)
        // The thumbnail is loaded off the main actor after the row appears: its pixels are the signal.
        var differing = 0
        var minimum = 0
        let deadline = Date().addingTimeInterval(20)
        repeat {
            guard
                let measured = UITestApp.leadingBandDifference(
                    withThumbnail.screenshot(), placeholder.screenshot(), width: 72, height: 60,
                    pointWidths: (withThumbnail.frame.width, placeholder.frame.width))
            else {
                XCTFail("the rows' screenshots could not be measured", file: file, line: line)
                return
            }
            (differing, minimum) = (measured.differing, measured.thumbnailArea / 4)
        } while differing < minimum && Date() < deadline
        let summary = "THUMBNAIL rows 1 vs 9: \(differing) px differ, \(minimum) needed"
        print(summary)
        let attachment = XCTAttachment(string: summary)
        attachment.name = UITestApp.attachmentName("thumbnail-rows")
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertGreaterThanOrEqual(differing, minimum, "the row shows no thumbnail", file: file, line: line)
    }

    /// Every sidebar row (Library, tags, correspondents, types, Trash) has a VoiceOver value that starts with
    /// its count ("3 documents", "1 Dokument"). On the iPhone the list creates its lower rows only once they are
    /// scrolled into view, so it scrolls down to Trash (bounded) and back up to the top, where the list opened.
    @MainActor
    private func assertEverySidebarRowHasACount(_ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line) {
        var values: [String: String] = [:]
        var hasSavedView = false
        func collect() {
            guard let snapshot = try? ui.element("sidebar").snapshot() else { return }
            var pending = [snapshot]
            while let element = pending.popLast() {
                pending += element.children
                let identifier = element.identifier
                guard identifier.hasPrefix("sidebar."), !identifier.hasPrefix("sidebar.tagDisclosure."),
                    identifier != "sidebar.syncOff"
                else { continue }
                // A saved view's row has no count (pklnx/dokumentum-legacy#15, Q6).
                if identifier.hasPrefix("sidebar.savedView.") {
                    hasSavedView = true
                    continue
                }
                // An identifier can match more than one element on iOS; one of them carries the value.
                if let value = element.value as? String, value.first?.isNumber == true {
                    values[identifier] = value
                } else if values[identifier] == nil {
                    values[identifier] = ""
                }
            }
        }
        collect()
        #if os(iOS)
            for _ in 0..<5 where values["sidebar.trash"] == nil {
                ui.element("sidebar").swipeUp(velocity: .slow)
                collect()
            }
        #endif
        for prefix in [
            "sidebar.inbox", "sidebar.all", "sidebar.favorites", "sidebar.deadlines", "sidebar.tag.",
            "sidebar.correspondent.",
            "sidebar.documentType.", "sidebar.trash",
        ] {
            XCTAssertTrue(
                values.keys.contains { $0.hasPrefix(prefix) }, "no sidebar row \(prefix)", file: file, line: line)
        }
        XCTAssertTrue(hasSavedView, "no saved view row", file: file, line: line)
        for (identifier, value) in values.sorted(by: { $0.key < $1.key }) {
            XCTAssertFalse(value.isEmpty, "\(identifier) has no count for VoiceOver", file: file, line: line)
        }
        // Back up to the top, with the Inbox in full view (pklnx/dokumentum-legacy#168). Scrolled back only until the tags were in view, the
        // list left the Inbox under the status bar, and the later tap on it could land on the status bar.
        ui.revealSidebarRow("sidebar.inbox", file: file, line: line)
    }

    #if os(macOS)
        /// What the Mac audit checks, asserted without it, because the audit is not fully stable (a review of pklnx/dokumentum-legacy#74;
        /// plan of pklnx/dokumentum-legacy#82): the list has a name, a document row is a button that reads its sentence, and
        /// "No document selected" is the title alone, without its symbol.
        @MainActor
        private func assertMacListElements(_ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line) {
            let list = ui.element("documentList")
            XCTAssertFalse(list.label.isEmpty, "the document list has no label", file: file, line: line)

            let row = ui.element(Self.documentRow(Self.electricityBill))
            XCTAssertEqual(row.elementType, .button, "a document row is no button", file: file, line: line)
            XCTAssertTrue(
                row.label.hasPrefix("Electricity bill October, ") && row.label.contains("Stadtwerke Musterstadt"),
                "a document row does not read its sentence: \(row.label)", file: file, line: line)

            let noSelection = ui.element("documentDetail.noSelection")
            XCTAssertTrue(
                noSelection.waitForExistence(timeout: 10), "no “No document selected”", file: file, line: line)
            // The title is one line of text; with the symbol the element was 89 pt high.
            XCTAssertLessThan(
                noSelection.frame.height, 40, "“No document selected” is more than its title: \(noSelection.frame)",
                file: file, line: line)
        }
    #endif

    #if os(iOS)
        /// The navigation bar's back button.
        @MainActor
        private func goBack(_ ui: UITestApp) {
            let back = ui.app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(back.waitForExistence(timeout: 10), "no back button")
            back.tap()
        }
    #endif
}
