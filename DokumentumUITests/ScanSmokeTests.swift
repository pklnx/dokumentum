import XCTest

/// The scanner and the photo cleanup on an empty in-memory store (pklnx/dokumentum-legacy#5, parts 2 and 3, plan tests 14 and 18).
/// `-UITestScanSynthetic YES` puts "Scan…" into the "+" menu without a camera and hands the import two rendered
/// pages instead: "+" → "Scan…" gives one "Scan …" document in the Inbox, which opens (iPhone only; the Mac has no
/// "Scan…"). `-UITestCleanupSynthetic YES` makes "Photos…" open the cleanup with two rendered photos instead of the
/// Photos picker: the sheet shows two pages with handles, page 1 is turned (its page becomes landscape), page 2 is
/// removed, and Save gives one "Photo …" document, which opens (both devices).
final class ScanSmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testScanAndCleanupLandInInbox() throws {
        let ui = UITestApp()
        ui.launch(.empty, extraArguments: ["-UITestScanSynthetic", "YES", "-UITestCleanupSynthetic", "YES"])
        defer { ui.app.terminate() }
        let rows = ui.app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "documentList.row."))

        #if os(macOS)
            // The empty Inbox shows its placeholder, the detail "No document selected", and the cleanup sheet covers
            // both in a moment: the audit then measures the sheet's pixels over the hidden titles, and the verdict and
            // the appearance depend on the saved window frame (accepted issues, pklnx/dokumentum-legacy#256 and pklnx/dokumentum-legacy#383). This measures each
            // title's own pixels while it is visible, so a real contrast loss still fails.
            ui.assertTextContrast("documentList.empty", in: self)
            ui.assertTextContrast("documentDetail.noSelection", in: self)
        #endif

        #if os(iOS)
            ui.activate("import.menu")
            let scan = ui.element("import.scan")
            XCTAssertTrue(scan.waitForExistence(timeout: 10), "no “Scan…” item")
            ui.attachWindowScreenshot("scan-1-import-menu", to: self)
            scan.tap()

            // The new document opens (PQ1): its PDF, the first scanned page.
            XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 60), "the scan did not open")
            ui.attachWindowScreenshot("scan-2-page", to: self)
            goBack(ui)

            // One document in the Inbox, titled "Scan <date, time>" ("Scan" in English and German).
            let row = rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Scan ")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), "no “Scan …” row in the Inbox")
            XCTAssertEqual(Set(rows.allElementsBoundByIndex.map(\.identifier)).count, 1, "not one document")
            XCTAssertTrue(ui.element("documentList").exists, "the row is not in the document list")
            ui.attachWindowScreenshot("scan-3-inbox", to: self)
        #endif

        // The cleanup: two pages with handles.
        ui.activate("import.menu")
        let photos = ui.element("import.photos")
        XCTAssertTrue(photos.waitForExistence(timeout: 10), "no “Photos…” item")
        click(photos)
        let page = ui.element("cleanup.page")
        XCTAssertTrue(page.waitForExistence(timeout: 30), "the cleanup did not open")
        XCTAssertTrue(ui.element("cleanup.thumbnail.0").waitForExistence(timeout: 10), "no first page")
        XCTAssertTrue(ui.element("cleanup.thumbnail.1").exists, "no second page")
        XCTAssertFalse(ui.element("cleanup.thumbnail.2").exists, "more than two pages")
        for corner in ["topLeft", "topRight", "bottomRight", "bottomLeft"] {
            XCTAssertTrue(ui.element("cleanup.corner.\(corner)").exists, "no \(corner) handle")
        }
        XCTAssertGreaterThan(page.frame.height, page.frame.width, "page 1 is not portrait before the turn")
        ui.attachWindowScreenshot("cleanup-1-sheet", to: self)
        // The Filter menu's VoiceOver name, "Filter" in English and German (pklnx/dokumentum-legacy#136): the iPhone's menu button has it as
        // its label, the Mac's AppKit menu button as its title (its label stays empty there, so the audit lists it so).
        let filter = ui.element("cleanup.filter")
        #if os(macOS)
            XCTAssertEqual(filter.title, "Filter", "the Filter menu has no VoiceOver name")
        #else
            XCTAssertEqual(filter.label, "Filter", "the Filter menu has no VoiceOver name")
            // The toolbar's system buttons, whose "Contrast failed" the audit's accepted issues let pass (pklnx/dokumentum-legacy#136):
            // their measured text contrast is the check instead.
            ui.assertTextContrast("cleanup.cancel", in: self)
            ui.assertTextContrast("cleanup.save", in: self)
            // The bottom bar's own labels (pklnx/dokumentum-legacy#153): the audit judges them through their identifiers, and their measured
            // contrast is the check where the audit's own result is unstable: its "Contrast nearly passed" on a title's symbol
            // came and went between runs.
            for label in ["rotate", "filter", "edges", "remove"] {
                ui.assertTextContrast("cleanup.\(label).label", in: self)
            }
        #endif
        // The sheet's audit on both devices (a review of pklnx/dokumentum-legacy#133, pklnx/dokumentum-legacy#136).
        ui.auditAccessibility("cleanup", in: self)
        #if os(macOS)
            // The Filter menu still opens its list (pklnx/dokumentum#52: it is drawn as a button now). The items are the
            // four filters' names; the checkmark of the chosen one is not exposed to XCUITest (no `value`, and
            // `isSelected` is false for it too, measured), so the check is that the items appear. Escape comes after
            // the audit and is waited out, because Cancel is the sheet's `.cancellationAction`: an Escape that finds no
            // menu closes the whole sheet, which `cleanup.page` would show.
            filter.click()
            let filterNames: [[String: String]] = [
                ["en": "Original", "de": "Original"], ["en": "Enhanced", "de": "Optimiert"],
                ["en": "Grayscale", "de": "Graustufen"], ["en": "Black & White", "de": "Schwarzweiß"],
            ]
            var items: [XCUIElement] = []
            for names in filterNames {
                let accepted = UITestApp.acceptedTexts(names)
                let item = filter.menus.menuItems.matching(NSPredicate(format: "title IN %@", accepted)).firstMatch
                XCTAssertTrue(item.waitForExistence(timeout: 10), "no filter item \(accepted)")
                items.append(item)
            }
            ui.app.typeKey(.escape, modifierFlags: [])
            for item in items {
                XCTAssertTrue(item.waitForNonExistence(timeout: 10), "the Filter menu stayed open")
            }
            XCTAssertTrue(page.exists, "Escape closed the whole sheet, not the menu")
        #endif

        // Page 1 turned a quarter: the page shows landscape. The page's frame comes from the app's accessibility
        // tree, which can lag behind the screen on a busy simulator (the turned page was on screen in a failed run
        // with a fixed 10 s, a review of pklnx/dokumentum-legacy#133), so the wait is the suite's 30 s, scaled (pklnx/dokumentum-legacy#136).
        click(ui.element("cleanup.rotate"))
        let landscape = XCTNSPredicateExpectation(
            predicate: NSPredicate { element, _ in
                guard let element = element as? XCUIElement, element.exists else { return false }
                return element.frame.width > element.frame.height
            }, object: page)
        XCTAssertEqual(
            XCTWaiter.wait(for: [landscape], timeout: UITestApp.timeout(30)), .completed, "page 1 did not turn")
        ui.attachWindowScreenshot("cleanup-2-rotated", to: self)

        // Page 2 removed.
        click(ui.element("cleanup.thumbnail.1"))
        click(ui.element("cleanup.remove"))
        XCTAssertTrue(ui.element("cleanup.thumbnail.1").waitForNonExistence(timeout: 10), "page 2 was not removed")
        XCTAssertTrue(ui.element("cleanup.thumbnail.0").exists, "page 1 went too")
        ui.attachWindowScreenshot("cleanup-3-one-page", to: self)
        #if os(macOS)
            // The Mac sheet's confirmation button is the accent's fill under a white label (pklnx/dokumentum-legacy#458); the iPhone's is the
            // system's glass, measured above.
            ui.assertFilledButton("cleanup.save", in: self)
        #endif

        // Save: the sheet closes and the new document opens (PQ1), titled "Photo …" ("Foto …" in German).
        click(ui.element("cleanup.save"))
        XCTAssertTrue(page.waitForNonExistence(timeout: 20), "the cleanup stayed open")
        XCTAssertTrue(ui.element("documentDetail.pdf").waitForExistence(timeout: 60), "the photo did not open")
        ui.attachWindowScreenshot("cleanup-4-document", to: self)
        #if os(iOS)
            goBack(ui)
        #endif
        let photo = rows.matching(
            NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Photo ", "Foto ")
        ).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20), "no “Photo …” row in the Inbox")
        #if os(iOS)
            let expected = 2
        #else
            let expected = 1
        #endif
        XCTAssertEqual(Set(rows.allElementsBoundByIndex.map(\.identifier)).count, expected, "not one new document")
        ui.attachWindowScreenshot("cleanup-5-inbox", to: self)
    }

    #if os(iOS)
        /// The bar's disabled look (pklnx/dokumentum-legacy#153): with both pages removed no page is selected and the whole bar is disabled.
        /// `BarLabelStyle` sets its own colour, which hides SwiftUI's dimming unless the style reads `isEnabled`;
        /// a disabled title in the enabled colour fails. The disabled look is exempt from 4.5:1 on purpose, and its
        /// contrast can sit close to the enabled one (dark: the red 6.03:1, the secondary 5.94:1), so the measured text
        /// colour must differ and the ratio must be lower (the smallest margin measured: 0.09, dark remove).
        @MainActor
        func testCleanupBarLabelsDimWhenDisabled() throws {
            let ui = UITestApp()
            ui.launch(.empty, extraArguments: ["-UITestCleanupSynthetic", "YES"])
            defer { ui.app.terminate() }
            ui.activate("import.menu")
            let photos = ui.element("import.photos")
            XCTAssertTrue(photos.waitForExistence(timeout: 10), "no “Photos…” item")
            photos.tap()
            XCTAssertTrue(ui.element("cleanup.page").waitForExistence(timeout: 30), "the cleanup did not open")
            let names = ["rotate", "filter", "edges", "remove"]
            var enabled: [String: TextContrast] = [:]
            for name in names {
                let title = ui.element("cleanup.\(name).label")
                XCTAssertTrue(title.waitForExistence(timeout: 20), "no \(name) title")
                enabled[name] = try XCTUnwrap(TextContrast(png: title.screenshot().pngRepresentation, minimum: 4.5))
            }
            // The first removal leaves one page (it takes the index 0), the second leaves none.
            ui.element("cleanup.remove").tap()
            XCTAssertTrue(ui.element("cleanup.thumbnail.1").waitForNonExistence(timeout: 10), "page 2 was not removed")
            ui.element("cleanup.remove").tap()
            XCTAssertTrue(ui.element("cleanup.thumbnail.0").waitForNonExistence(timeout: 10), "page 1 was not removed")
            for name in names {
                let title = ui.element("cleanup.\(name).label")
                XCTAssertTrue(title.waitForExistence(timeout: 20), "no \(name) title when disabled")
                let disabled = try XCTUnwrap(TextContrast(png: title.screenshot().pngRepresentation, minimum: 4.5))
                let before = try XCTUnwrap(enabled[name])
                let summary = "DISABLED \(name): \(disabled.description), enabled \(before.description)"
                print(summary)
                let attachment = XCTAttachment(string: summary)
                attachment.name = "disabled-contrast-\(name)"
                attachment.lifetime = .keepAlways
                add(attachment)
                XCTAssertNotEqual(
                    disabled.text, before.text,
                    "\(name): the disabled title (\(disabled.description)) has the enabled colour (\(before.description))"
                )
                XCTAssertLessThan(
                    disabled.ratio, before.ratio,
                    "\(name): the disabled title (\(disabled.description)) is not dimmer than the enabled one (\(before.description))"
                )
            }
        }
    #endif

    /// Taps on iOS, clicks on macOS.
    @MainActor
    private func click(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element) did not appear", file: file, line: line)
        #if os(macOS)
            element.click()
        #else
            element.tap()
        #endif
    }

    #if os(iOS)
        @MainActor
        private func goBack(_ ui: UITestApp) {
            let back = ui.app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(back.waitForExistence(timeout: 10), "no back button")
            back.tap()
        }
    #endif
}
