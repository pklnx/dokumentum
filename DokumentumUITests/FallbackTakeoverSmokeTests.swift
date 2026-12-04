import XCTest

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// The take-over bar of the second fallback (pklnx/dokumentum-legacy#54 item 11, part 2), on the iPhone and the Mac. `-UITestLocalStore
/// Takeover -UITestFallbackArchive <mode>` (Debug builds) writes a second fallback with three documents, one of them in
/// the Trash, into the launch's temporary folder, and the main archive there starts empty; the inspection and the
/// take-over are the real ones (`UITestFallbackArchive`): `pending` takes over all three, `hold` holds before the third
/// document ("2 of 3") until Cancel, `failed` fails after the first, `nothing` damages every document; `blocked`, `noAccount`
/// and `unavailable` stand in for a syncing archive with the import gate blocked, no iCloud account, or iCloud not
/// available, each with "Take Over" off. Nothing is ever released on these launches.
///
/// Screenshots (`takeover-*`) are of the app's window, for the maintainer's string check; the bar's texts are measured
/// for contrast and the bar is audited (scope `fallbackTakeover.`, every audit type). On the Mac the window must lie
/// within the screen once the bar shows (review B1 of pklnx/dokumentum-legacy#433); on the iPhone at AccessibilityXXXL "Take Over" must be
/// hittable and the list must keep room (review B2).
final class FallbackTakeoverSmokeTests: XCTestCase {
    // The identifiers of the app (`AccessibilityID`); a UI test cannot see the app's code.
    private let notice = "fallbackTakeover.notice"
    private let takeOver = "fallbackTakeover.takeOver"
    private let availability = "fallbackTakeover.availability"
    private let progress = "fallbackTakeover.progress"
    private let cancel = "fallbackTakeover.cancel"
    private let result = "fallbackTakeover.result"
    private let ok = "fallbackTakeover.ok"
    private let sentences = "fallbackTakeover.sentences"
    private var barIdentifiers: [String] { [notice, takeOver, availability, progress, cancel, result, ok] }

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ mode: String, extraArguments: [String] = []) -> UITestApp {
        let ui = UITestApp()
        ui.launch(.fallback(mode: mode), extraArguments: extraArguments)
        XCTAssertTrue(ui.element("documentList").waitForExistence(timeout: UITestApp.timeout(60)), "no document list")
        return ui
    }

    @MainActor
    private func label(_ identifier: String, _ ui: UITestApp) -> String {
        Self.text(of: ui.element(identifier))
    }

    /// A text's words: the iPhone gives them as the label, the Mac as the value.
    @MainActor
    private static func text(of element: XCUIElement) -> String {
        [element.label, element.value as? String ?? ""].joined(separator: " ")
    }

    /// Fails unless one of the texts is in the element's label.
    @MainActor
    private func assertLabel(
        _ identifier: String, contains texts: [String], _ ui: UITestApp, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let text = label(identifier, ui)
        XCTAssertTrue(texts.contains { text.contains($0) }, "\(identifier): “\(text)”", file: file, line: line)
    }

    /// On the Mac, fails unless the app's window lies within the screen (review B1 of pklnx/dokumentum-legacy#433): with the bar's texts at
    /// their fixed size the window grew past the screen or its content rose above it. Nothing on the iPhone.
    @MainActor
    private func assertWindowOnScreen(
        _ ui: UITestApp, _ moment: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        #if os(macOS)
            let window = ui.app.windows.firstMatch.frame
            let screen = NSScreen.screens.first?.frame ?? .zero
            XCTAssertTrue(
                window.minY >= screen.minY && window.maxY <= screen.maxY && window.height <= screen.height,
                "\(moment): the window \(window) does not lie within the screen \(screen)", file: file, line: line)
            let button = [takeOver, cancel, ok].map(ui.element).first { $0.exists }
            if let button {
                XCTAssertTrue(
                    button.isHittable, "\(moment): \(button.identifier) is not hittable", file: file, line: line)
            }
        #endif
    }

    /// The column, one document row and one line of text as the bar measured them (Debug builds give them as the
    /// value of `fallbackTakeover.sentences`).
    private struct Measures {
        let column: Double
        let row: Double
        let line: Double
    }

    @MainActor
    private static func measures(_ ui: UITestApp, sentences: String) -> Measures? {
        let value = text(of: ui.element(sentences))
        guard let match = value.firstMatch(of: /column (\d+) row (\d+) line (\d+)/),
            let column = Double(match.1), let row = Double(match.2), let line = Double(match.3)
        else { return nil }
        return Measures(column: column, row: row, line: line)
    }

    /// Fails unless the bar keeps the rule of `FallbackTakeoverNotice.textHeightLimit`, from the measures the bar
    /// itself took, and attaches the figures:
    /// - a tall column (half the column, less the button and the padding, holds one line): the whole bar, from its
    ///   scroll view to its button, is at most half the column;
    /// - a short column: the list keeps one document row, or, where even that leaves no line, the scroll view is one
    ///   line and no more.
    @MainActor
    private func assertBarWithinHalfColumn(
        _ ui: UITestApp, _ moment: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let scroll = ui.element(sentences)
        let button = [takeOver, cancel, ok].map(ui.element).first { $0.exists }
        guard let button, let measures = Self.measures(ui, sentences: sentences) else {
            XCTFail("\(moment): no bar or no measures (“\(Self.text(of: scroll))”)", file: file, line: line)
            return
        }
        let bar = button.frame.maxY + 8 - (scroll.frame.minY - 8)
        let figures = XCTAttachment(
            string:
                "column \(measures.column) pt, row \(measures.row) pt, line \(measures.line) pt; sentences "
                + "\(scroll.frame); button \(button.frame); bar \(bar) pt")
        figures.name = UITestApp.attachmentName("takeover-bar-height-\(moment)")
        figures.lifetime = .keepAlways
        add(figures)
        let tall = measures.column / 2 - button.frame.height - 24 >= measures.line
        if tall {
            XCTAssertLessThanOrEqual(
                bar, measures.column / 2 + 1, "\(moment): the bar is \(bar) pt high in a \(measures.column) pt column",
                file: file, line: line)
        } else {
            XCTAssertTrue(
                measures.column - bar >= measures.row - 1 || scroll.frame.height <= measures.line + 1,
                "\(moment): in a short column (\(measures.column) pt) the bar is \(bar) pt high: the list keeps less "
                    + "than a row (\(measures.row) pt) with more than one line (\(scroll.frame.height) pt) of text",
                file: file, line: line)
        }
    }

    /// Fails unless at least one full line of `first`, the bar's first sentence, is in view in the bar's scroll view,
    /// and the bar's button is on the screen and hittable (review B's delta 2, D2).
    @MainActor
    private func assertFirstLineAndButton(
        _ ui: UITestApp, first: String, _ moment: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let sentence = ui.element(first).frame
        let scroll = ui.element(sentences).frame
        let window = ui.app.windows.firstMatch.frame
        guard let measures = Self.measures(ui, sentences: sentences) else {
            XCTFail("\(moment): no measures", file: file, line: line)
            return
        }
        let visible = sentence.intersection(scroll).intersection(window)
        XCTAssertGreaterThanOrEqual(
            visible.isNull ? 0 : visible.height, measures.line - 1,
            "\(moment): \(first) shows \(visible.isNull ? 0 : visible.height) pt, less than one line (\(measures.line) pt)",
            file: file, line: line)
        let button = [takeOver, cancel, ok].map(ui.element).first { $0.exists }
        XCTAssertTrue(button?.isHittable == true, "\(moment): the button is not hittable", file: file, line: line)
        if let frame = button?.frame {
            XCTAssertTrue(
                window.contains(frame), "\(moment): the button \(frame) is not on the screen \(window)", file: file,
                line: line)
        }
    }

    /// On the iPhone, fails unless a text's frame is as tall as the lines its words need at its width (a lower bound:
    /// the regular callout font at the run's size, no word wrap), so a cut text ("kannst du sie ü…") fails. Nothing on
    /// the Mac.
    @MainActor
    private func assertNotCut(
        _ element: XCUIElement, _ moment: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        #if os(iOS)
            let category =
                UITestApp.contentSizeCategory(named: UITestApp.contentSize)
                .map { UIContentSizeCategory(rawValue: $0) } ?? .large
            let font = UIFont.preferredFont(
                forTextStyle: .callout, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
            let width = (element.label as NSString).size(withAttributes: [.font: font]).width
            let lines = (width / max(element.frame.width, 1)).rounded(.up)
            XCTAssertGreaterThanOrEqual(
                element.frame.height, lines * font.lineHeight * 0.9,
                "\(moment): the text is cut: \(element.frame.height) pt for \(lines) lines", file: file, line: line)
        #endif
    }

    @MainActor
    private func waitForGone(_ identifier: String, _ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line)
    {
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: ui.element(identifier))
        XCTAssertEqual(
            XCTWaiter().wait(for: [gone], timeout: UITestApp.timeout(30)), .completed, "\(identifier) stayed",
            file: file, line: line)
    }

    /// The offer, the real take-over of all three, the result, and "OK", after which nothing is left and the bar is gone.
    @MainActor
    func testTakeOverMovesTheDocumentsAndTheBarGoes() {
        let ui = launch("pending")
        defer { ui.app.terminate() }
        XCTAssertTrue(ui.element(notice).waitForExistence(timeout: UITestApp.timeout(60)), "no notice")
        assertLabel(notice, contains: ["with 3 documents", "mit 3 Dokumenten"], ui)
        XCTAssertFalse(ui.element(availability).exists, "a local archive says why “Take Over” is off")
        XCTAssertTrue(ui.element(takeOver).isEnabled, "“Take Over” is off")
        assertWindowOnScreen(ui, "offer")
        assertBarWithinHalfColumn(ui, "offer")
        ui.attachWindowScreenshot("takeover-1-offer", to: self)
        ui.assertTextContrast(notice, in: self)
        // White on the accent's fill, in every appearance (pklnx/dokumentum-legacy#458): the tint is #9791f1 in dark, 2.75:1 under white.
        ui.assertFilledButton(takeOver, in: self)
        ui.auditAccessibility("takeover-offer", in: self, scope: ["fallbackTakeover."])

        ui.activate(takeOver)
        XCTAssertTrue(ui.element(result).waitForExistence(timeout: UITestApp.timeout(60)), "no result")
        assertLabel(result, contains: ["3 documents taken over.", "3 Dokumente übernommen."], ui)
        assertLabel(result, contains: ["1 of them is in the Trash.", "Davon ist 1 im Papierkorb."], ui)
        assertWindowOnScreen(ui, "result")
        ui.attachWindowScreenshot("takeover-3-result", to: self)
        ui.assertTextContrast(result, in: self)
        ui.auditAccessibility("takeover-result", in: self, scope: ["fallbackTakeover."])

        ui.activate(ok)
        for identifier in [result, ok] { waitForGone(identifier, ui) }
        for identifier in barIdentifiers {
            XCTAssertFalse(ui.element(identifier).exists, "\(identifier) after “OK” with nothing left")
        }
        let rows = ui.app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "documentList.row."))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: UITestApp.timeout(30)), "no document in the list")
        ui.attachWindowScreenshot("takeover-4-done", to: self)
    }

    #if os(iOS)
        /// The Sync lab's line "Fallback" (pklnx/dokumentum-legacy#54 item 11, part 3; Debug builds): after the take-over on the fixture's
        /// launch it shows the inspection's verdict, the counts, the record's state and "release off on this launch",
        /// since this launch never releases. The screenshot `takeover-10-synclab` shows the line (a developer line, in
        /// English in every language).
        @MainActor
        func testTheSyncLabShowsTheFallbackLine() {
            let ui = launch("pending")
            defer { ui.app.terminate() }
            XCTAssertTrue(ui.element(notice).waitForExistence(timeout: UITestApp.timeout(60)), "no notice")
            ui.activate(takeOver)
            XCTAssertTrue(ui.element(ok).waitForExistence(timeout: UITestApp.timeout(60)), "no result")
            ui.activate(ok)
            waitForGone(ok, ui)
            // Back from the list to the sidebar, whose toolbar has the debug menu.
            ui.app.navigationBars.buttons.element(boundBy: 0).tap()
            ui.activate("debug.menu")
            ui.activate("debug.syncLab")
            let lab = ui.element("syncLab.root")
            XCTAssertTrue(lab.waitForExistence(timeout: UITestApp.timeout(20)), "the Sync lab did not open")
            let line = ui.app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "release off on this launch")
            ).firstMatch
            XCTAssertTrue(line.waitForExistence(timeout: UITestApp.timeout(30)), "no fallback line")
            for _ in 0..<10 where !line.isHittable { lab.swipeUp() }
            let text = Self.text(of: line)
            XCTAssertTrue(text.contains("readable, pending 0, changed 0, waiting for export 0"), text)
            XCTAssertTrue(text.contains("released 0, record valid, exports this launch 0"), text)
            ui.attachWindowScreenshot("takeover-10-synclab", to: self)
        }
    #endif

    /// The progress while the take-over holds after its second document, Cancel, the cancelled result with 2 taken
    /// over, and "OK", which inspects again and offers the one left.
    @MainActor
    func testCancelStopsTheTakeOverAndTheRestIsOfferedAgain() {
        let ui = launch("hold")
        defer { ui.app.terminate() }
        ui.activate(takeOver)
        let line = ui.element(progress)
        XCTAssertTrue(line.waitForExistence(timeout: UITestApp.timeout(60)), "no progress")
        let holding = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                let text = MainActor.assumeIsolated { Self.text(of: line) }
                return ["Taking over 2 of 3", "2 von 3 wird übernommen"].contains { text.contains($0) }
            }, object: nil)
        XCTAssertEqual(
            XCTWaiter().wait(for: [holding], timeout: UITestApp.timeout(60)), .completed, Self.text(of: line))
        XCTAssertTrue(ui.element(cancel).exists, "no Cancel")
        ui.attachWindowScreenshot("takeover-2-progress", to: self)
        ui.assertTextContrast(progress, in: self)
        ui.auditAccessibility(
            "takeover-progress", in: self, scope: ["fallbackTakeover."])

        ui.activate(cancel)
        XCTAssertTrue(ui.element(result).waitForExistence(timeout: UITestApp.timeout(60)), "no result after Cancel")
        assertLabel(
            result,
            contains: [
                "The takeover was cancelled. 2 documents were taken over",
                "Die Übernahme wurde abgebrochen. 2 Dokumente wurden übernommen",
            ], ui)
        ui.attachWindowScreenshot("takeover-5-cancelled", to: self)

        ui.activate(ok)
        XCTAssertTrue(ui.element(notice).waitForExistence(timeout: UITestApp.timeout(60)), "the rest is not offered")
        assertLabel(notice, contains: ["with 1 document that", "mit 1 Dokument, das"], ui)
        ui.attachWindowScreenshot("takeover-6-rest", to: self)
    }

    /// A take-over that fails after its first document: the failure with 1 taken over, and "OK" offers the two left.
    @MainActor
    func testAFailureSaysWhatWasTakenOver() {
        let ui = launch("failed")
        defer { ui.app.terminate() }
        ui.activate(takeOver)
        XCTAssertTrue(ui.element(result).waitForExistence(timeout: UITestApp.timeout(60)), "no result")
        assertLabel(
            result,
            contains: [
                "The takeover stopped because of an error. 1 document was taken over",
                "Die Übernahme wurde wegen eines Fehlers abgebrochen. 1 Dokument wurde übernommen",
            ], ui)
        ui.attachWindowScreenshot("takeover-7-failed", to: self)
        ui.assertTextContrast(result, in: self)

        ui.activate(ok)
        XCTAssertTrue(ui.element(notice).waitForExistence(timeout: UITestApp.timeout(60)), "the rest is not offered")
        assertLabel(notice, contains: ["with 2 documents", "mit 2 Dokumenten"], ui)
    }

    /// Every document damaged: nothing is taken over, the result says what stays, and "OK" hides the bar for the
    /// session.
    @MainActor
    func testNothingTakenOverHidesTheBarForTheSession() {
        let ui = launch("nothing")
        defer { ui.app.terminate() }
        ui.activate(takeOver)
        XCTAssertTrue(ui.element(result).waitForExistence(timeout: UITestApp.timeout(60)), "no result")
        assertLabel(
            result,
            contains: [
                "3 documents could not be taken over and stay in the separate archive.",
                "3 Dokumente konnten nicht übernommen werden und bleiben im separaten Archiv.",
            ], ui)
        ui.attachWindowScreenshot("takeover-8-nothing", to: self)
        ui.activate(ok)
        for identifier in [result, ok] { waitForGone(identifier, ui) }
        for identifier in barIdentifiers {
            XCTAssertFalse(ui.element(identifier).exists, "\(identifier) after “OK” on a run that took over nothing")
        }
    }

    /// A syncing archive whose import gate is blocked, with no iCloud account, or without iCloud: the notice, the line
    /// that says why, and "Take Over" off.
    @MainActor
    func testTheButtonIsOffWithItsReason() {
        let lines: [(mode: String, texts: [String])] = [
            ("blocked", ["Wait until iCloud has finished syncing.", "Warte, bis iCloud fertig abgeglichen hat."]),
            ("noAccount", ["Sign in to iCloud to take them over.", "Melde dich bei iCloud an, um sie zu übernehmen."]),
            ("unavailable", ["iCloud is not available.", "iCloud ist nicht verfügbar."]),
            (
                "busy",
                [
                    "Close the archive import first.", "Schließe zuerst den Archiv-Import.",
                ]
            ),
        ]
        for (mode, texts) in lines {
            let ui = launch(mode)
            defer { ui.app.terminate() }
            XCTAssertTrue(ui.element(notice).waitForExistence(timeout: UITestApp.timeout(60)), "\(mode): no notice")
            XCTAssertTrue(ui.element(availability).exists, "\(mode): no line")
            // The reason starts on the screen, is never cut, and the bar stays within half the column at every text
            // size (review A's and review B's delta reviews of pklnx/dokumentum-legacy#433).
            let reason = ui.element(availability)
            let window = ui.app.windows.firstMatch.frame
            XCTAssertTrue(
                reason.frame.minY >= window.minY && reason.frame.minY < window.maxY,
                "\(mode): the reason \(reason.frame) does not start on the screen \(window)")
            assertNotCut(reason, mode)
            assertBarWithinHalfColumn(ui, mode)
            assertLabel(availability, contains: texts, ui)
            XCTAssertTrue(ui.element(takeOver).exists, "\(mode): no “Take Over”")
            XCTAssertFalse(ui.element(takeOver).isEnabled, "\(mode): “Take Over” is on")
            assertWindowOnScreen(ui, mode)
            ui.attachWindowScreenshot("takeover-9-\(mode)", to: self)
            // Measured where the reason is in view in full; at the accessibility sizes it may run on below the bar's
            // scroll view, where the screenshot of its frame would hold the button.
            if reason.frame.maxY <= ui.element(sentences).frame.maxY + 1 {
                ui.assertTextContrast(availability, in: self)
            }
        }
    }

    #if os(iOS)
        /// At AccessibilityXXXL (or `TEST_RUNNER_DOKUMENTUM_UI_CONTENT_SIZE`) the bar keeps "Take Over" on the screen and
        /// hittable, with the sentences scrolling inside the bar, and leaves the list room: after the take-over a
        /// document row can be reached. Review B2 of pklnx/dokumentum-legacy#433: with fixed-size sentences the bar covered the title, the
        /// search field and the list, and "Übernehmen" lay below the screen.
        @MainActor
        func testTakeOverIsReachableAtAccessibilityXXXL() throws {
            let size = UITestApp.contentSize ?? "AccessibilityXXXL"
            let category = try XCTUnwrap(UITestApp.contentSizeCategory(named: size), "unknown size \(size)")
            let ui = launch("pending", extraArguments: ["-UIPreferredContentSizeCategoryName", category])
            defer { ui.app.terminate() }
            let suffix = UITestApp.contentSize == nil ? "-xxxl" : ""
            XCTAssertTrue(ui.element(notice).waitForExistence(timeout: UITestApp.timeout(60)), "no notice")
            let button = ui.element(takeOver)
            XCTAssertTrue(button.waitForExistence(timeout: UITestApp.timeout(10)), "no “Take Over”")
            let screen = ui.app.windows.firstMatch.frame
            XCTAssertTrue(button.isHittable, "“Take Over” is not hittable at \(size): \(button.frame)")
            XCTAssertLessThanOrEqual(button.frame.maxY, screen.maxY, "“Take Over” lies below the screen at \(size)")
            assertBarWithinHalfColumn(ui, "offer\(suffix)")
            ui.attachWindowScreenshot("takeover-1-offer\(suffix)", to: self)
            // The notice's own element is taller than the bar's scroll view, so its screenshot cannot be measured; the
            // visible part, `sentences`, is, and the audit's accepted "Contrast failed" on the notice rests on it (#66).
            ui.assertTextContrast(sentences, in: self)
            ui.auditAccessibility(
                "takeover-offer\(suffix)", in: self, scope: ["fallbackTakeover."], contentSize: size)

            button.tap()
            XCTAssertTrue(ui.element(result).waitForExistence(timeout: UITestApp.timeout(60)), "no result")
            let okButton = ui.element(ok)
            XCTAssertTrue(okButton.isHittable, "“OK” is not hittable at \(size): \(okButton.frame)")
            // The list keeps room below the bar: a document row can be reached, scrolling the list if needed.
            let row = ui.app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "documentList.row.")
            ).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: UITestApp.timeout(30)), "no document row at \(size)")
            for _ in 0..<3 where !row.isHittable { ui.element("documentList").swipeUp(velocity: .slow) }
            XCTAssertTrue(row.isHittable, "no document row can be reached at \(size): \(row.frame)")
            ui.attachWindowScreenshot("takeover-3-result\(suffix)", to: self)

            okButton.tap()
            waitForGone(result, ui)
        }

        /// In landscape, at the default size, AccessibilityL and AccessibilityXXXL, for the pending offer and with "Take
        /// Over" off (`noAccount`): one full line of the bar's first sentence (the notice, or the reason) shows with
        /// the button, and the bar keeps its rule (`assertBarWithinHalfColumn`). Review B's delta 2, D2: with no
        /// least height the scroll view shrank to 14.7 pt at AccessibilityL and to nothing at AccessibilityXXXL.
        /// Skipped when the run fixes a text size itself: it sets its own.
        @MainActor
        func testTheBarKeepsALineInLandscape() throws {
            try XCTSkipIf(UITestApp.contentSize != nil, "the run fixes the text size; this test sets its own")
            defer { XCUIDevice.shared.orientation = .portrait }
            for size in ["", "AccessibilityL", "AccessibilityXXXL"] {
                for mode in ["pending", "noAccount"] {
                    let arguments =
                        try size.isEmpty
                        ? []
                        : [
                            "-UIPreferredContentSizeCategoryName",
                            XCTUnwrap(UITestApp.contentSizeCategory(named: size), "unknown size \(size)"),
                        ]
                    let ui = launch(mode, extraArguments: arguments)
                    XCUIDevice.shared.orientation = .landscapeLeft
                    let moment = "\(mode)-landscape\(size.isEmpty ? "" : "-" + size.lowercased())"
                    XCTAssertTrue(
                        ui.element(notice).waitForExistence(timeout: UITestApp.timeout(60)), "\(moment): no notice")
                    let landscape = XCTNSPredicateExpectation(
                        predicate: NSPredicate { _, _ in
                            MainActor.assumeIsolated {
                                let frame = ui.app.windows.firstMatch.frame
                                return frame.width > frame.height
                            }
                        }, object: nil)
                    XCTAssertEqual(
                        XCTWaiter().wait(for: [landscape], timeout: UITestApp.timeout(20)), .completed,
                        "\(moment): the window did not turn")
                    let first = mode == "pending" ? notice : availability
                    // The bar's measures follow the turn; wait until one full line is in view or the time is up.
                    let settled = XCTNSPredicateExpectation(
                        predicate: NSPredicate { _, _ in
                            MainActor.assumeIsolated {
                                guard let measures = Self.measures(ui, sentences: self.sentences) else { return false }
                                let visible = ui.element(first).frame.intersection(ui.element(self.sentences).frame)
                                return !visible.isNull && visible.height >= measures.line - 1
                            }
                        }, object: nil)
                    _ = XCTWaiter().wait(for: [settled], timeout: UITestApp.timeout(10))
                    assertFirstLineAndButton(ui, first: first, moment)
                    assertBarWithinHalfColumn(ui, moment)
                    let shot = mode == "pending" ? "takeover-1-offer" : "takeover-9-noAccount"
                    ui.attachWindowScreenshot(
                        "\(shot)-landscape\(size.isEmpty ? "" : size == "AccessibilityL" ? "-axl" : "-xxxl")",
                        to: self)
                    XCUIDevice.shared.orientation = .portrait
                    ui.app.terminate()
                }
            }
        }
    #endif
}
