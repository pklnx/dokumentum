import XCTest

#if os(iOS)
    import UIKit
#endif

/// The refused-store screen (pklnx/dokumentum-legacy#54, item 1, PR B), through the real gate: `-UITestLocalStore StoreRefused
/// -UITestRefusedStore <reason>` puts a store in the app's temporary directory that the downgrade guard refuses. Each
/// reason shows its screen and none of the library; "Try Again" exists for an unreadable archive only and finds it
/// still unreadable (the fixture stays junk); the app stays in the foreground. On the Mac the Settings window shows the
/// same screen and the menu commands that need a library window are disabled.
final class StoreRefusedSmokeTests: XCTestCase {
    // The identifiers of the app (`AccessibilityID`); a UI test cannot see the app's code.
    private let title = "storeRefused.title"
    private let tryAgain = "storeRefused.tryAgain"
    private let stillUnreadable = "storeRefused.stillUnreadable"
    private let libraryIdentifiers = ["documentList", "sidebar", "import.menu", "dokumentum.root"]

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testEachRefusedStoreShowsItsScreenAndNoLibrary() {
        for reason in ["tooNew", "incompatible", "unreadable"] {
            let ui = UITestApp()
            ui.launch(.refused(reason: reason))
            defer { ui.app.terminate() }
            XCTAssertTrue(ui.element(title).waitForExistence(timeout: UITestApp.timeout(60)), "\(reason): no title")
            XCTAssertTrue(ui.element("storeRefused.body").exists, "\(reason): no body")
            for identifier in libraryIdentifiers {
                XCTAssertFalse(ui.element(identifier).exists, "\(reason): \(identifier) is on the screen")
            }
            XCTAssertEqual(ui.app.state, .runningForeground, "\(reason): the app is not in the foreground")
            ui.attachWindowScreenshot("store-refused-\(reason)", to: self)

            if reason == "unreadable" {
                XCTAssertTrue(ui.element(tryAgain).exists, "no “Try Again” for an unreadable archive")
                XCTAssertFalse(ui.element(stillUnreadable).exists, "“still can't be read” before “Try Again”")
                // White on the accent's fill, in every appearance (pklnx/dokumentum-legacy#458): the tint is #9791f1 in dark, 2.75:1 under white.
                ui.assertFilledButton(tryAgain, in: self)
                ui.activate(tryAgain)
                XCTAssertTrue(
                    ui.element(stillUnreadable).waitForExistence(timeout: UITestApp.timeout(20)),
                    "“Try Again” did not say the archive still can't be read")
                XCTAssertTrue(ui.element(title).exists, "the screen left after “Try Again”")
                XCTAssertTrue(ui.element(tryAgain).exists, "no “Try Again” after “Try Again”")
                XCTAssertEqual(ui.app.state, .runningForeground, "the app left the foreground after “Try Again”")
                ui.attachWindowScreenshot("store-refused-unreadable-again", to: self)
            } else {
                XCTAssertFalse(ui.element(tryAgain).exists, "“Try Again” for \(reason)")
            }
            XCTAssertFalse(ui.element("storeRefused.close").exists, "the close button before the archive reads")
        }
    }

    #if os(iOS)
        /// At AccessibilityXXXL the iPhone screen shows all its text (pklnx/dokumentum-legacy#351, N2): the content scrolls, so the title and the
        /// body keep the height their lines need (a text cut to the screen falls short of it, by the lower bound of
        /// `LibrarySmokeTests`' Reminders footnote: regular font at the launch size, no word wrap), and "Try Again" is
        /// reachable by scrolling. `TEST_RUNNER_DOKUMENTUM_UI_CONTENT_SIZE` overrides the size.
        @MainActor
        func testTheScreenShowsAllItsTextAtAccessibilityXXXL() throws {
            let size = UITestApp.contentSize ?? "AccessibilityXXXL"
            let category = try XCTUnwrap(UITestApp.contentSizeCategory(named: size), "unknown size \(size)")
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(rawValue: category))
            for reason in ["tooNew", "incompatible", "unreadable"] {
                let ui = UITestApp()
                ui.launch(
                    .refused(reason: reason),
                    extraArguments: ["-UIPreferredContentSizeCategoryName", category])
                defer { ui.app.terminate() }
                let titleElement = ui.element(title)
                XCTAssertTrue(titleElement.waitForExistence(timeout: UITestApp.timeout(60)), "\(reason): no title")
                ui.attachWindowScreenshot("store-refused-\(reason)-\(size.lowercased())", to: self)
                let body = ui.element("storeRefused.body")
                XCTAssertTrue(body.exists, "\(reason): no body")
                for (element, style) in [(titleElement, UIFont.TextStyle.title2), (body, .body)] {
                    let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
                    let textWidth = (element.label as NSString).size(withAttributes: [.font: font]).width
                    let lines = (textWidth / max(element.frame.width, 1)).rounded(.up)
                    XCTAssertGreaterThanOrEqual(
                        element.frame.height, lines * font.lineHeight * 0.9,
                        "\(reason): the \(style.rawValue) text is cut at \(size): \(element.frame.height) pt for \(lines) lines"
                    )
                }
                ui.app.swipeUp(velocity: .fast)
                ui.app.swipeUp(velocity: .fast)
                ui.attachWindowScreenshot("store-refused-\(reason)-\(size.lowercased())-scrolled", to: self)
                if reason == "unreadable" {
                    ui.activate(tryAgain)
                    XCTAssertTrue(
                        ui.element(stillUnreadable).waitForExistence(timeout: UITestApp.timeout(20)),
                        "“Try Again” at \(size) did not say the archive still can't be read")
                    ui.attachWindowScreenshot("store-refused-unreadable-again-\(size.lowercased())", to: self)
                }
            }
        }
    #endif

    #if os(macOS)
        private static let fileMenuTitles = ["File", "Ablage"]
        private static let goMenuTitles = ["Go", "Gehe zu"]
        private static let importDocuments = ["Import Documents…", "Dokumente importieren …"]
        private static let exportArchive = ["Export Archive…", "Archiv exportieren …"]
        private static let importArchive = ["Import Archive…", "Archiv importieren …"]
        private static let inbox = ["Inbox", "Posteingang"]

        @MainActor
        func testTheMacSettingsWindowAndTheMenusFollowTheRefusal() {
            let ui = UITestApp()
            ui.launch(.refused(reason: "tooNew"))
            defer { ui.app.terminate() }
            XCTAssertTrue(ui.element(title).waitForExistence(timeout: UITestApp.timeout(60)), "no title")

            // ⌘, opens the Settings window with the same screen: two windows, two titles.
            ui.app.activate()
            ui.app.typeKey(",", modifierFlags: .command)
            let titles = ui.app.descendants(matching: .any).matching(identifier: title)
            let both = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in titles.count == 2 }, object: nil)
            XCTAssertEqual(
                XCTWaiter.wait(for: [both], timeout: UITestApp.timeout(20)), .completed,
                "the Settings window did not show the refused screen: \(titles.count) titles")
            ui.attachWindowScreenshot("store-refused-settings", to: self)
            ui.app.typeKey("w", modifierFlags: .command)

            assertDisabled(ui, menu: Self.fileMenuTitles, item: Self.importDocuments)
            assertDisabled(ui, menu: Self.fileMenuTitles, item: Self.exportArchive)
            assertDisabled(ui, menu: Self.fileMenuTitles, item: Self.importArchive)
            assertDisabled(ui, menu: Self.goMenuTitles, item: Self.inbox)
            assertDisabled(ui, menu: ["Debug"], item: ["Add Sample Documents"])
        }

        /// Opens `menu` in the menu bar and requires `item` there to exist and be disabled.
        @MainActor
        private func assertDisabled(
            _ ui: UITestApp, menu titles: [String], item itemTitles: [String], line: UInt = #line
        ) {
            ui.app.activate()
            let menu = ui.app.menuBars.menuBarItems.matching(NSPredicate(format: "title IN %@", titles)).firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 10), "no \(titles[0]) menu", line: line)
            menu.click()
            defer { ui.app.typeKey(.escape, modifierFlags: []) }
            let item = menu.menuItems.matching(NSPredicate(format: "title IN %@", itemTitles)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 10), "no “\(itemTitles[0])” item", line: line)
            XCTAssertFalse(item.isEnabled, "“\(itemTitles[0])” is enabled on a refused launch", line: line)
        }
    #endif
}
