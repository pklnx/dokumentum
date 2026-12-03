import XCTest

#if os(macOS)
    import AppKit
#endif

/// The Deadlines list's "Allow Notifications" notice (pklnx/dokumentum-legacy#434), on the iPhone and the Mac.
///
/// - **At AccessibilityXXXL (iPhone):** with the sentence at its fixed vertical size the notice was 661 pt high on an
///   874 pt screen, so the list was covered. Now the sentence scrolls in a bounded view and the button sits below it:
///   the notice takes at most half of the screen and "Allow Notifications" is hittable on it.
/// - **At the default size (both):** the button sits beside the sentence, on its first line, not at the sentence's
///   bottom edge (review B1 of pklnx/dokumentum-legacy#436: a scroll view gives the row no first baseline), and on the Mac its label is not
///   cut (pklnx/dokumentum-legacy#439).
/// - **With the take-over bar as well (iPhone, AccessibilityXXXL, pklnx/dokumentum-legacy#437):** the two notices share the column, and the
///   list keeps room.
final class DeadlineReminderNoticeSmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Launches on the samples with the system not asked yet, and opens Deadlines. `size` is a content size category
    /// name (iPhone), or `nil` for the simulator's own.
    @MainActor
    private func openDeadlines(
        language: String, size: String?, store: UITestApp.Store = .samples, extraArguments: [String] = []
    ) throws -> UITestApp {
        try XCTSkipIf(UITestApp.contentSize != nil, "the run fixes the text size; this test sets its own")
        let ui = UITestApp()
        // Without `-UITestNotifications authorized` of every launch: the system has not been asked.
        var arguments =
            UITestApp.launchArguments(store) + extraArguments + [
                "-UITestToday", UITestApp.today, "-UITestNotifications", "notDetermined",
                "-AppleLanguages", "(\(language))", "-AppleLocale", language,
            ]
        if let size {
            let category = try XCTUnwrap(UITestApp.contentSizeCategory(named: size), "unknown size \(size)")
            arguments += ["-UIPreferredContentSizeCategoryName", category]
        }
        ui.app.launchArguments = arguments
        ui.app.launch()
        XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: UITestApp.timeout(60)), "no list")
        #if os(iOS)
            // The iPhone opens on the Inbox; back to the sidebar, then Deadlines.
            let back = ui.app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(back.waitForExistence(timeout: UITestApp.timeout(10)), "no back button")
            back.tap()
            let row = ui.element("sidebar.deadlines")
            XCTAssertTrue(row.waitForExistence(timeout: UITestApp.timeout(20)), "no Deadlines row")
            for _ in 0..<4 where !row.isHittable { ui.element("sidebar").swipeUp() }
            row.tap()
        #else
            ui.activate("sidebar.deadlines")
        #endif
        return ui
    }

    /// At the default size the button starts within a few points of the sentence's top (a line is about 20 pt): beside
    /// the first line. With the row aligned by `.firstTextBaseline`, the bounded scroll view gave it no baseline and
    /// the button sat 46 pt below the sentence's top on the iPhone.
    @MainActor
    private func checkAlignment(language: String) throws {
        let ui = try openDeadlines(language: language, size: nil)
        defer { ui.app.terminate() }
        let notice = ui.element("documentList.reminderNotice")
        XCTAssertTrue(notice.waitForExistence(timeout: UITestApp.timeout(20)), "no notice")
        let allow = ui.element("documentList.reminderNotice.allow")
        XCTAssertTrue(allow.waitForExistence(timeout: UITestApp.timeout(10)), "no “Allow Notifications”")
        #if os(macOS)
            // The Mac's content column is narrow (at least 260 pt): there the button sits below the sentence, so the
            // sentence keeps a readable width (pklnx/dokumentum-legacy#439). Where the column is wide enough it would sit on the first line;
            // that branch is not reached in the default window. Below: directly under the sentence (at most 12 pt
            // gap) and at its leading edge (within 2 pt).
            let gap = allow.frame.minY - notice.frame.maxY
            let offset = abs(allow.frame.minY - notice.frame.minY)
            let indent = abs(allow.frame.minX - notice.frame.minX)
            XCTAssertTrue(
                (gap >= -1 && gap <= 12 && indent <= 2) || offset <= 8,
                "the button \(allow.frame) is neither on the sentence's first line nor directly below the sentence "
                    + "\(notice.frame), at its leading edge")
        #else
            let offset = abs(allow.frame.minY - notice.frame.minY)
            XCTAssertLessThanOrEqual(
                offset, 8, "the button \(allow.frame) is \(offset) pt from the sentence's top \(notice.frame)")
        #endif
        ui.attachWindowScreenshot("deadlines-notice-\(language)-default", to: self)
    }

    #if os(macOS)
        /// On the Mac the button's label is not cut (pklnx/dokumentum-legacy#439): the push button is wider than the label's text needs, the
        /// bezel's padding on top. The row gave it only part of a narrow column, and it was 104 pt wide for a label of
        /// 108.5 pt in English and 107 pt for 126.2 pt in German ("Allow Notifica…", "Mitteilungen e…"). The label's
        /// width is the string's width at the callout style in the medium weight, the notice's font.
        @MainActor
        private func checkLabelIsNotTruncated(language: String) throws {
            let ui = try openDeadlines(language: language, size: nil)
            defer { ui.app.terminate() }
            let notice = ui.element("documentList.reminderNotice")
            XCTAssertTrue(notice.waitForExistence(timeout: UITestApp.timeout(20)), "no notice")
            let allow = ui.element("documentList.reminderNotice.allow")
            XCTAssertTrue(allow.waitForExistence(timeout: UITestApp.timeout(10)), "no “Allow Notifications”")
            let frame = allow.frame
            let label = allow.label
            let size = NSFont.preferredFont(forTextStyle: .callout).pointSize
            let font = NSFont.systemFont(ofSize: size, weight: .medium)
            let needed = (label as NSString).size(withAttributes: [.font: font]).width
            XCTAssertGreaterThan(label.count, 5, "the button has no label")
            XCTAssertGreaterThanOrEqual(
                frame.width, needed + 16, "“\(label)” needs \(needed) pt and the button is \(frame.width) pt wide: cut")
            ui.attachWindowScreenshot("deadlines-notice-label-\(language)", to: self)
        }

        @MainActor func testButtonLabelIsNotTruncatedInEnglish() throws { try checkLabelIsNotTruncated(language: "en") }
        @MainActor func testButtonLabelIsNotTruncatedInGerman() throws { try checkLabelIsNotTruncated(language: "de") }
    #endif

    @MainActor func testButtonIsOnTheSentencesFirstLineInEnglish() throws { try checkAlignment(language: "en") }
    @MainActor func testButtonIsOnTheSentencesFirstLineInGerman() throws { try checkAlignment(language: "de") }

    #if os(iOS)
        @MainActor
        private func checkBounded(language: String) throws {
            let size = "AccessibilityXXXL"
            let ui = try openDeadlines(language: language, size: size)
            defer { ui.app.terminate() }
            let notice = ui.element("documentList.reminderNotice")
            XCTAssertTrue(notice.waitForExistence(timeout: UITestApp.timeout(20)), "no notice")
            let allow = ui.element("documentList.reminderNotice.allow")
            XCTAssertTrue(allow.waitForExistence(timeout: UITestApp.timeout(10)), "no “Allow Notifications”")
            let screen = ui.app.windows.firstMatch.frame
            XCTAssertTrue(allow.isHittable, "“Allow Notifications” is not hittable at \(size): \(allow.frame)")
            XCTAssertLessThanOrEqual(allow.frame.maxY, screen.maxY, "the button lies below the screen at \(size)")
            // The sentence and its button together: within the screen, and at most half of it high.
            let union = notice.frame.union(allow.frame)
            XCTAssertLessThanOrEqual(union.maxY, screen.maxY, "the notice lies below the screen at \(size)")
            XCTAssertLessThanOrEqual(
                union.height, screen.height * 0.5 + 16,
                "the notice is \(union.height) pt high on a \(screen.height) pt screen")
            ui.attachWindowScreenshot("deadlines-notice-\(language)-\(size)", to: self)
        }

        @MainActor func testNoticeIsBoundedAtAccessibilityXXXLInEnglish() throws { try checkBounded(language: "en") }
        @MainActor func testNoticeIsBoundedAtAccessibilityXXXLInGerman() throws { try checkBounded(language: "de") }

        /// With the take-over bar showing as well (pklnx/dokumentum-legacy#437), at AccessibilityXXXL in portrait: the two notices share one bound.
        /// Measured on the iPhone 18 Pro simulator (column 517 pt, line 61 pt, buttons 91 and 121 pt): each limited to half the
        /// column on its own, the bar took 258 pt and the notice 257 pt, and the first document row started at 840 pt
        /// of 874, and the column (the screen less the 34 pt home-indicator zone) ends at 840: the list had no room (0 pt
        /// in the column). The notice's sentence is now limited to what half the column leaves after the bar, never
        /// less than one line: 61 pt, the row starts at 788 pt and the list keeps 52 pt in the column.
        @MainActor
        private func checkSharedBound(language: String) throws {
            let size = "AccessibilityXXXL"
            let ui = try openDeadlines(
                language: language, size: size, store: .fallback(mode: "pending"),
                extraArguments: ["-UITestFallbackMainSamples", "YES"])
            defer { ui.app.terminate() }
            let bar = ui.element("fallbackTakeover.sentences")
            XCTAssertTrue(bar.waitForExistence(timeout: UITestApp.timeout(60)), "no take-over bar")
            let sentences = ui.element("documentList.reminderNotice.sentences")
            XCTAssertTrue(sentences.waitForExistence(timeout: UITestApp.timeout(20)), "no notice")
            let allow = ui.element("documentList.reminderNotice.allow")
            let takeOver = ui.element("fallbackTakeover.takeOver")
            let row = ui.app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "documentList.row.")
            ).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: UITestApp.timeout(30)), "no document row")
            let screen = ui.app.windows.firstMatch.frame
            let value = [bar.label, bar.value as? String ?? ""].joined(separator: " ")
            let line = try XCTUnwrap(
                value.firstMatch(of: /line (\d+)/).flatMap { Double($0.1) }, "no measured line in “\(value)”")
            let column = try XCTUnwrap(
                value.firstMatch(of: /column (\d+)/).flatMap { Double($0.1) }, "no measured column in “\(value)”")
            // The column's bottom: the notice is the topmost inset, 8 pt of padding above its sentence, and the
            // column is measured outside every inset, so its top is the notice's top.
            let columnBottom = sentences.frame.minY - 8 + column
            let figures = XCTAttachment(
                string:
                    "screen \(screen), column \(column) ending at \(columnBottom), line \(line); bar sentences \(bar.frame), Take Over \(takeOver.frame); notice "
                    + "sentences \(sentences.frame), button \(allow.frame); first row \(row.frame)")
            figures.name = UITestApp.attachmentName("deadlines-notice-with-takeover-\(language)")
            figures.lifetime = .keepAlways
            add(figures)
            ui.attachWindowScreenshot("deadlines-notice-with-takeover-\(language)", to: self)
            XCTAssertTrue(takeOver.isHittable, "“Take Over” is not hittable: \(takeOver.frame)")
            XCTAssertTrue(allow.isHittable, "“Allow Notifications” is not hittable: \(allow.frame)")
            // Words first: the notice keeps one full line of its sentence.
            XCTAssertGreaterThanOrEqual(
                sentences.frame.height, line - 1,
                "the notice's sentence is \(sentences.frame.height) pt: less than a line")
            // The list keeps room for a hit area in the column below both notices (it had none; the home-indicator
            // zone below the column does not count).
            let room = columnBottom - row.frame.minY
            XCTAssertGreaterThanOrEqual(
                room, 44,
                "the list keeps \(room) pt in the column below the notices: the first row starts at \(row.frame.minY), the column ends at \(columnBottom)"
            )
        }

        @MainActor func testNoticeSharesTheColumnWithTheTakeoverBarInEnglish() throws {
            try checkSharedBound(language: "en")
        }
        @MainActor func testNoticeSharesTheColumnWithTheTakeoverBarInGerman() throws {
            try checkSharedBound(language: "de")
        }
    #endif
}
