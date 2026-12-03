import XCTest

/// The search field on the sample documents (`-UITestSeed`; pklnx/dokumentum-legacy#7, part 3): a word from one document's text, the scope
/// switch, a filter chip, and on the Mac Edit › Find… (⌘F) and a sidebar change that keeps the search (P7). The index
/// is held after its first text batch (`-UITestHoldSearchIndex`), which holds every sample text, so the "Indexing
/// texts…" line shows and is audited. A word of the car insurance's note finds it (pklnx/dokumentum-legacy#14, part 2), and so does its archive
/// serial number "ASN 2" (pklnx/dokumentum-legacy#14, part 3). The search with a word
/// and a chip is saved as a view and opened from the sidebar (pklnx/dokumentum-legacy#15, part 4). A second launch opens a Spotlight result
/// (pklnx/dokumentum-legacy#13, part 2).
final class SearchSmokeTests: XCTestCase {
    // The identifiers and fixed IDs of the app (`AccessibilityID`, `FixtureCatalog`); a UI test cannot see the
    // app's code.
    private static func documentRow(_ number: Int) -> String {
        "documentList.row." + String(format: "5EED0000-0000-4000-8000-%012d", number)
    }

    private static func documentID(_ number: Int) -> String { String(format: "5EED0000-0000-4000-8000-%012d", number) }

    private static func tagID(_ number: Int) -> String { String(format: "5EED0001-0000-4000-8000-%012d", number) }

    /// Electricity bill (Inbox), Car insurance (Auto, not in the Inbox), Golf inspection (Auto › Golf, not in the
    /// Inbox; its text alone has the word "Autohaus").
    private static let electricityBill = 1
    private static let carInsurance = 7
    private static let golfInspection = 8
    /// Account statement: ASN 1 (pklnx/dokumentum-legacy#14, part 3).
    private static let accountStatement = 4
    private static let auto = 3
    private static let golf = 4
    /// A word only the car insurance's note has (`FixtureCatalog.carInsuranceNote`), in no title, name or text.
    private static let noteWord = "schadenfreiheit"
    /// The saved view's name: the alert prefills the search's text.
    private static let savedViewName = "inspection"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSearchScopeAndChip() {
        let ui = UITestApp()
        ui.launch(extraArguments: ["-UITestHoldSearchIndex", "YES"])
        defer { ui.app.terminate() }
        XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: 60), "no document list after the launch")
        XCTAssertTrue(ui.element(Self.documentRow(Self.electricityBill)).waitForExistence(timeout: 10))
        let field = ui.app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no search field")

        #if os(macOS)
            // One Find item in the whole menu bar (ours, Edit › Find…; the system adds none), and ⌘F puts the focus
            // into the field (P7, plan review N8).
            let findTitles = ["Find", "Find…", "Suchen", "Suchen …"]
            let findItems = ui.app.menuBars.menuItems.matching(NSPredicate(format: "title IN %@", findTitles))
            XCTAssertEqual(findItems.count, 1, "not exactly one Find item in the menu bar")
            ui.app.typeKey("f", modifierFlags: .command)
            let focused = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
            XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 10), .completed, "⌘F did not focus the search field")
        #else
            field.tap()
        #endif

        // A word only the Golf inspection's text has; the Inbox does not list it.
        field.typeText("autohaus")
        XCTAssertTrue(ui.element("search.empty").waitForExistence(timeout: 10), "no “No Results” in the Inbox")
        XCTAssertFalse(ui.element(Self.documentRow(Self.golfInspection)).exists)
        XCTAssertFalse(ui.element(Self.documentRow(Self.electricityBill)).exists)
        XCTAssertTrue(ui.element("search.indexing").exists, "no “Indexing texts…” line")
        #if os(macOS)
            // The line's own pixels reach 4.5:1 (the audit is not stable on text contrast in light, pklnx/dokumentum-legacy#89).
            ui.assertTextContrast("search.indexing", in: self)
        #endif
        ui.attachWindowScreenshot("search-1-no-results", to: self)

        // The scope All Documents finds it, and only it.
        selectScope(all: true, in: ui)
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.golfInspection)).waitForExistence(timeout: 10),
            "All Documents did not find the text")
        XCTAssertFalse(ui.element(Self.documentRow(Self.electricityBill)).exists)
        ui.attachWindowScreenshot("search-2-all-documents", to: self)
        ui.auditAccessibility("search", in: self)

        // Cleared: no search, so the selected list (the Inbox) again; the scope applies only to a search.
        clear(field)
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.electricityBill)).waitForExistence(timeout: 10), "clearing kept a filter")
        XCTAssertFalse(ui.element(Self.documentRow(Self.golfInspection)).exists, "clearing left All Documents")

        // A word of a note (pklnx/dokumentum-legacy#14, part 2), with the scope still All Documents: the car insurance, and only it.
        field.typeText(Self.noteWord)
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.carInsurance)).waitForExistence(timeout: 10),
            "a word of the note did not find the car insurance")
        XCTAssertFalse(ui.element(Self.documentRow(Self.golfInspection)).exists)
        XCTAssertFalse(ui.element(Self.documentRow(Self.electricityBill)).exists)
        ui.attachWindowScreenshot("search-notes", to: self)
        clear(field)
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.electricityBill)).waitForExistence(timeout: 10), "clearing kept a filter")

        // The archive serial number (pklnx/dokumentum-legacy#14, part 3): "ASN 2" is the car insurance's, and only it; the Golf inspection has
        // ASN 3, the account statement ASN 1.
        field.typeText("ASN 2")
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.carInsurance)).waitForExistence(timeout: 10), "ASN 2 found nothing")
        XCTAssertFalse(ui.element(Self.documentRow(Self.golfInspection)).exists, "ASN 2 found ASN 3")
        XCTAssertFalse(ui.element(Self.documentRow(Self.accountStatement)).exists, "ASN 2 found ASN 1")
        XCTAssertFalse(ui.element(Self.documentRow(Self.electricityBill)).exists)
        ui.attachWindowScreenshot("search-asn", to: self)
        #if os(macOS)
            clear(field)
        #else
            // Two words: `clear`'s double tap would select only one of them. The cursor is still at the end.
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        #endif
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.electricityBill)).waitForExistence(timeout: 10), "clearing kept a filter")

        // A chip from the suggestions, with the scope still All Documents: Tag Auto › Golf.
        field.typeText("golf")
        ui.activate("search.token.tag." + Self.tagID(Self.golf))
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.electricityBill)).waitForNonExistence(timeout: 10),
            "the chip did not filter")
        XCTAssertTrue(ui.element(Self.documentRow(Self.golfInspection)).exists)
        XCTAssertFalse(ui.element(Self.documentRow(Self.carInsurance)).exists)
        ui.attachWindowScreenshot("search-3-chip", to: self)

        #if os(macOS)
            // Back to the selected list (the Inbox): nothing has the chip there. Another sidebar list keeps the search
            // and its chip (P7): Auto lists the Golf inspection, not the car insurance.
            selectScope(all: false, in: ui)
            XCTAssertTrue(ui.element("search.empty").waitForExistence(timeout: 10), "the chip found Inbox documents")
            ui.activate("sidebar.tag." + Self.tagID(Self.auto))
            XCTAssertTrue(
                ui.element(Self.documentRow(Self.golfInspection)).waitForExistence(timeout: 10),
                "the search did not stay with the new list")
            XCTAssertFalse(ui.element(Self.documentRow(Self.carInsurance)).exists, "the chip was dropped")
            ui.attachWindowScreenshot("search-4-other-list", to: self)
        #endif
        assertSavesTheSearchAsAView(field, in: ui)
        ui.app.terminate()
        assertOpensASpotlightResult()
    }

    /// "Save View…" (pklnx/dokumentum-legacy#15, part 4): a word added to the Golf chip, saved under the prefilled name; the new view appears
    /// under "Views", after the sample one, and selecting it lists the match only. The alert's Save is found by its
    /// identifier, or by its title where the system's alert does not carry one.
    @MainActor
    private func assertSavesTheSearchAsAView(_ field: XCUIElement, in ui: UITestApp) {
        #if os(macOS)
            field.click()
        #else
            field.tap()
        #endif
        field.typeText("inspection")
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.golfInspection)).waitForExistence(timeout: 10), "the word found nothing")
        ui.activate("search.saveView")
        let save = ui.element("savedView.name.save")
        let saveByTitle = ui.app.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "Speichern"])).firstMatch
        XCTAssertTrue(
            save.waitForExistence(timeout: 10) || saveByTitle.waitForExistence(timeout: 5), "no “Save View” alert")
        ui.attachWindowScreenshot("saved-view-1-name", to: self)
        let button = save.exists ? save : saveByTitle
        #if os(macOS)
            button.click()
        #else
            button.tap()
        #endif

        #if os(iOS)
            // Back to the sidebar, which ends the search (P7). While the field is active the navigation bar shows only
            // the field and its close button, which ends the search first; then the system's back button is there.
            let back = ui.app.navigationBars.buttons["BackButton"]
            for _ in 0..<3 where !(back.exists && back.isHittable) {
                let first = ui.app.navigationBars.buttons.element(boundBy: 0)
                XCTAssertTrue(first.waitForExistence(timeout: 10), "no button in the navigation bar")
                first.tap()
                _ = back.waitForExistence(timeout: 5)
            }
            XCTAssertTrue(back.waitForExistence(timeout: 10), "no back button")
            back.tap()
            XCTAssertTrue(ui.element("sidebar").waitForExistence(timeout: 10), "no sidebar after going back")
        #endif
        let newView = ui.app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'sidebar.savedView.' AND identifier != %@",
                "sidebar.savedView.5EED0004-0000-4000-8000-000000000001")
        ).firstMatch
        XCTAssertTrue(newView.waitForExistence(timeout: 10), "the view is not under “Views”")
        // The new row is the second under "Views", near the top of the sidebar; on the iPhone it is tapped once the
        // stack's pop has ended (the list's navigation bar, still on screen during the pop, made `revealSidebarRow` see
        // the row as under the bar).
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: newView)
        XCTAssertEqual(XCTWaiter.wait(for: [hittable], timeout: 10), .completed, "the view's row cannot be tapped")
        ui.activate(newView.identifier)
        XCTAssertTrue(
            ui.element(Self.documentRow(Self.golfInspection)).waitForExistence(timeout: 10),
            "the view does not list the Golf inspection")
        XCTAssertFalse(ui.element(Self.documentRow(Self.carInsurance)).exists, "the view lists the car insurance")
        XCTAssertFalse(ui.element(Self.documentRow(Self.electricityBill)).exists, "the view lists the electricity bill")
        // The list's title is the view's name (review N2 of pklnx/dokumentum-legacy#253). On the Mac the list's label carries it; on the
        // iPhone the list has no label, the navigation bar's title does, and its large title must be drawn: the
        // indexing line's band over the results once painted over it, while the title was in the bar.
        #if os(macOS)
            let titled = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label == %@", Self.savedViewName), object: ui.element("documentList"))
            XCTAssertEqual(
                XCTWaiter.wait(for: [titled], timeout: 10), .completed, "the list is not titled with the view")
        #else
            let title = ui.app.navigationBars[Self.savedViewName].staticTexts[Self.savedViewName]
            XCTAssertTrue(title.waitForExistence(timeout: 10), "no navigation title with the view's name")
            let drawn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: title)
            XCTAssertEqual(XCTWaiter.wait(for: [drawn], timeout: 10), .completed, "the title is not on screen")
            // Drawn: at least 10 of the title's own pixels, those clear of the frame's edge (pklnx/dokumentum-legacy#276), reach 4.5:1 on its
            // background (a covered title is one colour).
            let isDrawn = NSPredicate { element, _ in
                // A title with an empty frame has no screenshot (measured without the fix): not drawn either.
                guard let element = element as? XCUIElement, !element.frame.isEmpty else { return false }
                let contrast = TextContrast(png: element.screenshot().pngRepresentation, minimum: 4.5)
                return (contrast?.pixelsReachingMinimum ?? 0) >= 10
            }
            let painted = XCTNSPredicateExpectation(predicate: isDrawn, object: title)
            XCTAssertEqual(XCTWaiter.wait(for: [painted], timeout: 10), .completed, "the view's title is not drawn")
        #endif
        ui.attachWindowScreenshot("saved-view", to: self)
        ui.auditAccessibility("saved-view", in: self)
    }

    /// A tapped Spotlight result (pklnx/dokumentum-legacy#13, part 2; plan §4): a launch with `-UITestOpenDocument spotlight:<id>`, which hands
    /// the system's activity to the app's continuation at launch, opens the Golf inspection (not in the Inbox, where the
    /// library starts): on the iPhone the stack has pushed its detail, on the Mac the third column shows it with All
    /// Documents listing it and the info panel naming it. The launch uses the in-memory index like every UI-test
    /// launch; Spotlight itself is M1.
    @MainActor
    private func assertOpensASpotlightResult() {
        let ui = UITestApp()
        ui.launch(extraArguments: ["-UITestOpenDocument", "spotlight:" + Self.documentID(Self.golfInspection)])
        defer { ui.app.terminate() }
        XCTAssertTrue(
            ui.element("documentDetail.pdf").waitForExistence(timeout: 60), "the Spotlight result did not open its PDF")
        #if os(macOS)
            // All Documents lists it (the Inbox, where the library starts, does not), and the open document is it: the
            // info panel's title field holds the sample document's title (not localized). A row's `isSelected` does not
            // report the List's selection on the Mac (measured on pklnx/dokumentum-legacy#224).
            XCTAssertTrue(
                ui.element(Self.documentRow(Self.golfInspection)).waitForExistence(timeout: 10),
                "All Documents does not list the result")
            ui.activate("documentDetail.showInfo")
            let title = ui.element("documentInfo.title")
            XCTAssertTrue(title.waitForExistence(timeout: 20), "no info panel")
            XCTAssertEqual(title.value as? String, "Golf inspection", "the detail is not the Golf inspection")
        #else
            // The pushed detail's bar carries the sample document's title (not localized).
            XCTAssertTrue(
                ui.app.navigationBars["Golf inspection"].waitForExistence(timeout: 10),
                "the stack did not push the Golf inspection's detail")
            let sidebar = ui.element("sidebar")
            XCTAssertFalse(sidebar.exists && sidebar.isHittable, "the sidebar is still in front")
        #endif
        ui.attachWindowScreenshot("open-from-spotlight", to: self)
    }

    /// Picks a segment of the scope switch: the selected list or All Documents. On the Mac each segment has its
    /// identifier (`search.scope.*`); the iPhone's scope bar is a system segmented control (`scopeBar`) whose segments
    /// keep only their titles, so they are picked by position.
    @MainActor
    private func selectScope(all: Bool, in ui: UITestApp) {
        #if os(macOS)
            ui.activate(all ? "search.scope.all" : "search.scope.selection")
        #else
            let segment = ui.element("scopeBar").buttons.element(boundBy: all ? 1 : 0)
            XCTAssertTrue(segment.waitForExistence(timeout: 10), "no scope switch")
            segment.tap()
        #endif
    }

    /// Empties the field: select all and delete on the Mac; on the iPhone the one word is selected with a double tap.
    @MainActor
    private func clear(_ field: XCUIElement) {
        #if os(macOS)
            field.click()
            field.typeKey("a", modifierFlags: .command)
            field.typeKey(.delete, modifierFlags: [])
        #else
            field.doubleTap()
            field.typeText(XCUIKeyboardKey.delete.rawValue)
        #endif
    }
}
