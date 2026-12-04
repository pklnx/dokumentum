import ImageIO
import XCTest

#if os(macOS)
    import AppKit
#endif

/// Launches the app for a UI test and finds its elements by accessibility identifier, never by
/// localized text.
@MainActor
struct UITestApp {
    let app = XCUIApplication()

    /// The store a UI test launches with; both are in memory and never saved.
    enum Store {
        /// `-UITestSeed`: the sample documents, with the catalog's fixed `instanceID`s.
        case samples
        /// `-UITestEmptyStore`: an empty archive.
        case empty
        /// `-UITestLocalStore <name>`: a new, empty local store on disk in the app's temporary directory,
        /// never the archive's path.
        case localOnDisk(name: String)
        /// `-UITestLocalStore StoreRefused -UITestRefusedStore <reason>`: a store file in the app's temporary directory
        /// that the downgrade guard refuses (`tooNew`, `incompatible` or `unreadable`), so the refused-store screen shows
        /// (pklnx/dokumentum-legacy#54, PR B).
        case refused(reason: String)
        /// `-UITestLocalStore Takeover -UITestFallbackArchive <mode>`: an empty local store on disk whose temporary folder
        /// holds a second fallback with three documents, so the take-over bar shows (pklnx/dokumentum-legacy#54 item 11, part 2).
        case fallback(mode: String)
    }

    /// `-UITestSeed`: the sample library in an in-memory store (the predecessor's argument; `-UITestEmptyStore`
    /// for an empty one). `-ApplePersistenceIgnoreState YES`: a development Mac keeps stale window
    /// state for the app's bundle ID, under which a build with a different root view type opens no
    /// window (plan of pklnx/dokumentum-legacy#3, T5).
    ///
    /// Every argument comes as a `-key value` pair. A bare `-UITestSeed` takes the next argument as its
    /// value, so in `-UITestSeed -ApplePersistenceIgnoreState YES` the `YES` is left over, macOS opens it
    /// as a document, and SwiftUI then opens no window at all (measured on macOS 27, pklnx/dokumentum-legacy#43).
    static func launchArguments(_ store: Store) -> [String] {
        let storeArguments =
            switch store {
            case .samples: ["-UITestSeed", "YES"]
            case .empty: ["-UITestEmptyStore", "YES"]
            case .localOnDisk(let name): ["-UITestLocalStore", name]
            case .refused(let reason): ["-UITestLocalStore", "StoreRefused", "-UITestRefusedStore", reason]
            case .fallback(let mode): ["-UITestLocalStore", "Takeover", "-UITestFallbackArchive", mode]
            }
        return storeArguments + ["-ApplePersistenceIgnoreState", "YES"]
    }

    /// The language of this run: `TEST_RUNNER_DOKUMENTUM_UI_LANGUAGE=de` on the `xcodebuild` command
    /// line gives the German screenshots. Empty: the system's language.
    static var language: String? {
        ProcessInfo.processInfo.environment["DOKUMENTUM_UI_LANGUAGE"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The texts a test accepts in this run, from a table keyed by language code (`"de"`, `"en"`): the run language's
    /// own text when `TEST_RUNNER_DOKUMENTUM_UI_LANGUAGE` is set, every language's text when it is not (the app then
    /// follows the Mac's language, which a test must not guess, pklnx/dokumentum-legacy#383). A run language that is not in the table fails
    /// the test, so a new language cannot pass unchecked.
    static func acceptedTexts(
        _ table: [String: String], file: StaticString = #filePath, line: UInt = #line
    ) -> [String] {
        guard let language else { return table.keys.sorted().compactMap { table[$0] } }
        guard let text = table[language] else {
            XCTFail("no text for the run language “\(language)”: \(table.keys.sorted())", file: file, line: line)
            return []
        }
        return [text]
    }

    /// The Dynamic Type size of this run on the iPhone: `TEST_RUNNER_DOKUMENTUM_UI_CONTENT_SIZE=XXXL` gives the
    /// screenshots at that size (plan of pklnx/dokumentum-legacy#3, part 5). The name of a `UIContentSizeCategory` without its prefix
    /// (`XXXL`, `AccessibilityXXXL`); empty: the simulator's setting.
    static var contentSize: String? {
        ProcessInfo.processInfo.environment["DOKUMENTUM_UI_CONTENT_SIZE"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The content size category of `contentSize` (`UIContentSizeCategory`'s raw value carries the `UICTContentSizeCategory`
    /// prefix, as the launch argument does), or nil when the name is nil, empty or unknown.
    static func contentSizeCategory(named name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let raw = "UICTContentSizeCategory" + name
        let known = [
            "XS", "S", "M", "L", "XL", "XXL", "XXXL", "AccessibilityM", "AccessibilityL", "AccessibilityXL",
            "AccessibilityXXL", "AccessibilityXXXL",
        ]
        return known.contains(name) ? raw : nil
    }

    #if os(iOS)
        /// The preferred font of a text style at the app's content size in this run (pklnx/dokumentum-legacy#287, N3): the launch size when
        /// `contentSize` is set, else the simulator's setting, which the app and the runner share. The runner's own
        /// `UIFont.preferredFont(forTextStyle:)` ignores the launch argument.
        static func preferredFont(forTextStyle style: UIFont.TextStyle) -> UIFont {
            guard let raw = contentSizeCategory(named: contentSize) else { return .preferredFont(forTextStyle: style) }
            return .preferredFont(
                forTextStyle: style,
                compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(rawValue: raw)))
        }
    #endif

    /// The timeout scale of this run: `TEST_RUNNER_DOKUMENTUM_TEST_TIMEOUT_SCALE=3` on the `xcodebuild` command line
    /// multiplies every UI test wait that goes through `timeout(_:)`, as `TestSupport.timeoutScale` does for the
    /// unit tests (the UI test target does not link `DokumentumTestSupport`). 1 when missing or not a positive number.
    static let timeoutScale = timeoutScale(from: ProcessInfo.processInfo.environment)

    static func timeoutScale(from environment: [String: String]) -> Double {
        guard let value = environment["DOKUMENTUM_TEST_TIMEOUT_SCALE"].flatMap(Double.init), value.isFinite, value > 0
        else { return 1 }
        return value
    }

    /// A wait's timeout in seconds, scaled by `timeoutScale`.
    static func timeout(_ seconds: TimeInterval) -> TimeInterval {
        seconds * timeoutScale
    }

    /// The appearance of this run on the Mac, set for the app alone; the system's setting stays as it is.
    /// `TEST_RUNNER_DOKUMENTUM_UI_APPEARANCE=light`: through `-NSRequiresAquaSystemAppearance YES` (plan of pklnx/dokumentum-legacy#82, T1).
    /// `TEST_RUNNER_DOKUMENTUM_UI_APPEARANCE=dark`: through the app's `-UITestAppearance dark` (Debug builds, pklnx/dokumentum-legacy#82).
    /// Empty: the system's appearance. The screenshot and audit names then end with `light` or `dark`.
    static var appearance: String? {
        ProcessInfo.processInfo.environment["DOKUMENTUM_UI_APPEARANCE"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The appearance the screen is shown in, for `AcceptedAuditIssue.condition` (#66): on the iPhone the simulator's
    /// setting (`XCUIDevice.shared.appearance`, which the app follows), `dark` or `light`, nil when it is unspecified;
    /// on the Mac the run's `appearance`.
    static var deviceAppearance: String? {
        #if os(iOS)
            switch XCUIDevice.shared.appearance {
            case .dark: return "dark"
            case .light: return "light"
            default: return nil
            }
        #else
            return appearance
        #endif
    }

    /// The runner's local day as `yyyy-MM-dd`, which every launch passes as `-UITestToday` (pklnx/dokumentum-legacy#12, plan review B2): the
    /// app's "today" (`AppDay`), so the sample deadlines' status and the Deadlines count do not depend on the day or the
    /// hour a run starts in, and a run across midnight keeps the day it started with.
    static let today: String = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }()

    /// The day `days` after `today` as `yyyy-MM-dd`: what the app's day arithmetic on `-UITestToday` gives (pklnx/dokumentum-legacy#12, part
    /// 2b), computed at noon so no daylight saving change can move it.
    static func day(daysAfterToday days: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let parts = today.split(separator: "-").compactMap { Int($0) }
        let noon = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
        let moved = noon.flatMap { calendar.date(byAdding: .day, value: days, to: $0) } ?? Date()
        let result = calendar.dateComponents([.year, .month, .day], from: moved)
        return String(format: "%04d-%02d-%02d", result.year ?? 0, result.month ?? 0, result.day ?? 0)
    }

    /// The status of the app's in-memory notification center in every launch (pklnx/dokumentum-legacy#12, part 3): `-UITestNotifications
    /// authorized`. Every `-UITest*` launch uses that center, never the system's, so no run shows a permission prompt or
    /// writes this device's reminders; with the argument the settings show "allowed" and no "Allow Notifications".
    static let notificationArguments = ["-UITestNotifications", "authorized"]

    /// - Parameter extraArguments: more `-key value` pairs, such as `-UITestImportSynthetic YES`.
    /// - Parameter windowInView: on the Mac, opens the window at a frame that lies in the visible screen
    ///   (`ScreenFrames.windowFrameArgument`, #65); the saved frame of the real app, which a
    ///   launch otherwise uses, can put the window's foot under the Dock. Only the tests that need a window in view ask
    ///   for it; the iPhone ignores it.
    func launch(_ store: Store = .samples, extraArguments: [String] = [], windowInView: Bool = false) {
        var arguments =
            Self.launchArguments(store) + ["-UITestToday", Self.today] + Self.notificationArguments + extraArguments
        if let language = Self.language {
            arguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language]
        }
        if let contentSize = Self.contentSize {
            arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(contentSize)"]
        }
        #if os(macOS)
            switch Self.appearance {
            case "light": arguments += ["-NSRequiresAquaSystemAppearance", "YES"]
            case "dark": arguments += ["-UITestAppearance", "dark"]
            default: break
            }
            if windowInView, let argument = ScreenFrames.windowFrameArgument() {
                arguments += argument
            }
        #endif
        app.launchArguments = arguments
        app.launch()
    }

    /// The first element with this identifier: an identifier on a sidebar row can match more than one
    /// element (measured on iOS in the plan of pklnx/dokumentum-legacy#3).
    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Taps on iOS, clicks on macOS.
    func activate(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = element(identifier)
        XCTAssertTrue(element.waitForExistence(timeout: 20), "\(identifier) did not appear", file: file, line: line)
        #if os(macOS)
            element.click()
        #else
            element.tap()
        #endif
    }

    /// The end of the sidebar to scroll towards.
    enum SidebarEnd {
        case top, bottom
    }

    /// On the iPhone, scrolls the sidebar with slow swipes (at most six) until the row lies in full between the
    /// navigation bar and the footer, and fails the test if it does not get there. On the Mac it does nothing: the
    /// sidebar is a column of its own.
    ///
    /// Not `isHittable` alone (pklnx/dokumentum-legacy#168): a row whose centre lies under the status bar counts as hittable, so XCUITest taps
    /// it there without scrolling it into view. The tap lands on the status bar, which scrolls the list to the top
    /// instead of opening the row. A row the list has not created yet (it creates rows only near the visible part) is
    /// looked for towards `missingTowards`.
    func revealSidebarRow(
        _ identifier: String, missingTowards end: SidebarEnd = .top, file: StaticString = #filePath, line: UInt = #line
    ) {
        #if os(iOS)
            let row = element(identifier)
            let sidebar = element("sidebar")
            XCTAssertTrue(sidebar.waitForExistence(timeout: 10), "no sidebar", file: file, line: line)
            // Slow, so the list does not keep scrolling: a tap on a list that still moves only stops it.
            for _ in 0..<6 {
                switch sidebarScrollToReveal(row, missingTowards: end) {
                case nil: return
                case .top: sidebar.swipeDown(velocity: .slow)
                case .bottom: sidebar.swipeUp(velocity: .slow)
                }
            }
            XCTAssertNil(
                sidebarScrollToReveal(row, missingTowards: end),
                "\(identifier) is not in full view: \(row.exists ? "\(row.frame)" : "not in the list")", file: file,
                line: line)
        #endif
    }

    #if os(iOS)
        /// `nil` when the row lies in full below the navigation bar and above the footer and can be tapped; otherwise
        /// the end of the sidebar to scroll towards.
        private func sidebarScrollToReveal(_ row: XCUIElement, missingTowards end: SidebarEnd) -> SidebarEnd? {
            guard row.exists else { return end }
            let frame = row.frame
            let navigationBar = app.navigationBars.firstMatch
            let top = navigationBar.exists ? navigationBar.frame.maxY : app.windows.firstMatch.frame.minY
            let footer = [element("sidebar.syncOff"), element("sidebar.syncStatus")].first { $0.exists }
            let bottom = footer?.frame.minY ?? app.windows.firstMatch.frame.maxY
            if frame.minY < top { return .top }
            if frame.maxY > bottom { return .bottom }
            return row.isHittable ? nil : end
        }
    #endif

    /// A screenshot of the app's window only, kept with the result. Never `XCUIScreen.main`: on the
    /// Mac that is the whole desktop, with other apps' windows.
    func attachWindowScreenshot(_ name: String, to testCase: XCTestCase) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = Self.attachmentName(name)
        attachment.lifetime = .keepAlways
        testCase.add(attachment)
    }

    /// `<name>[-<content size>][-<appearance>][-<language>]`, as the evidence files are named.
    static func attachmentName(_ name: String) -> String {
        [name, contentSize?.lowercased(), appearance?.lowercased(), language].compactMap { $0 }.joined(separator: "-")
    }

    /// The prefixes of the app's own accessibility identifiers (`AccessibilityID`, `DokumentumApp.rootIdentifier`).
    static let appIdentifierPrefixes = [
        "sidebar", "documentList", "documentDetail", "documentInfo", "import.", "trash.", "debug.", "dokumentum.",
        "cleanup",
        "search.", "syncStatus.", "settings", "matching.", "notesEditor.", "archiveExport.", "archiveImport.",
        "fallbackTakeover.",
    ]

    /// An audit issue on one of the app's own elements that the audit reports although the element is right
    /// (pklnx/dokumentum-legacy#82). It matches the exact identifier, the audit type and the issue's description (`compactDescription`,
    /// in English in every language of the run); any other issue on the same element still fails.
    struct AcceptedAuditIssue {
        let identifier: String
        let auditType: XCUIAccessibilityAuditType
        let description: String
        /// Why it is accepted, with the measurement; repeated in `docs/development/ui-tests.md` ("Accessibility").
        let reason: String
        /// When true, the issue is accepted only while the element's top lies above the front navigation bar's bottom
        /// edge plus `underBarMargin` (pklnx/dokumentum-legacy#285, pklnx/dokumentum-legacy#287): the element is under the bar or just below it. Elsewhere it fails.
        var onlyUnderNavigationBar = false
        /// When set, the issue is accepted only in a run whose content size and appearance fit it (#66): an entry whose
        /// measurement was taken at one size and in one appearance must not hide the same issue elsewhere. The audit
        /// reads the context from its call (`auditAccessibility(contentSize:)`) and the device, not from the environment.
        var condition: Condition?

        /// The run an entry holds in. A nil field matches any value; a set one must equal the run's, ignoring case
        /// (`AccessibilityXXXL` for the content size, `dark` or `light` for the appearance). A run whose value is
        /// unknown (nil) fails a set field.
        struct Condition: Equatable {
            var contentSize: String?
            var appearance: String?

            func holds(contentSize: String?, appearance: String?) -> Bool {
                Self.agrees(self.contentSize, contentSize) && Self.agrees(self.appearance, appearance)
            }

            private static func agrees(_ required: String?, _ actual: String?) -> Bool {
                guard let required else { return true }
                return actual?.lowercased() == required.lowercased()
            }
        }

        /// Whether the entry is in force in a run of this content size and appearance: always without a condition.
        func isInForce(contentSize: String?, appearance: String?) -> Bool {
            condition?.holds(contentSize: contentSize, appearance: appearance) ?? true
        }

        /// How far below the bar's bottom edge an element still counts as under it (pklnx/dokumentum-legacy#287, B1). The audit looks at an
        /// element while it scrolls the sheet, but the issue's frame is read after it, at the sheet's final position.
        /// There the "Reminders" footnote stands in full view: its top is 150.33 and the sheet's bar ends at 132 (18.33
        /// pt below, measured at the default size on iPhone 18 Pro, iOS 27.0, with crisp black text from its first
        /// line, so no scroll-edge fade). The audit reported its contrast in some English runs and not in others (2 of
        /// 3 in the review's runs; 0 of 3, 8 of 8 and 0 of 3 in the fix runs). 24 pt is that gap with some room; a call
        /// site checks the element in full view before the audit, so the margin hides nothing.
        static let underBarMargin: CGFloat = 24

        @MainActor
        func matches(
            _ issue: XCUIAccessibilityAuditIssue, barBottom: CGFloat, contentSize: String?, appearance: String?
        ) -> Bool {
            guard
                issue.element?.identifier == identifier && issue.auditType == auditType
                    && issue.compactDescription == description
                    && isInForce(contentSize: contentSize, appearance: appearance)
            else { return false }
            guard onlyUnderNavigationBar else { return true }
            guard let frame = issue.element?.frame else { return false }
            return Self.isUnderBar(frame, barBottom: barBottom)
        }

        /// Whether an element's frame lies under the navigation bar or within `underBarMargin` below it: its top above
        /// the bar's bottom edge plus the margin. An empty frame (the element is not laid out, `minY` 0) is never under
        /// the bar (pklnx/dokumentum-legacy#287, N2), as it is not on the screen.
        static func isUnderBar(_ frame: CGRect, barBottom: CGFloat) -> Bool {
            !frame.isEmpty && frame.minY < barBottom + underBarMargin
        }
    }

    #if os(macOS)
        /// The Mac's accepted issues (plan of pklnx/dokumentum-legacy#82, T2). Each is still listed in the audit's attachment, marked
        /// `ACCEPTED`; one the audit did not report in a run is listed as `ACCEPTED, not reported`, without failing,
        /// because the audit is not fully stable (a review of pklnx/dokumentum-legacy#74).
        static let acceptedAuditIssues = [
            AcceptedAuditIssue(
                identifier: "sidebar.syncOff", auditType: .contrast, description: "Contrast failed",
                reason:
                    "text on the .bar material; lowest measured contrast 7.34:1 light (pklnx/dokumentum-legacy#74) and 10.35:1 dark (pklnx/dokumentum-legacy#82), "
                    + "on window PNGs. The bar is translucent, so the values depend on what lies behind the window. "
                    + "The audit fails text over the material whatever its contrast."),
            AcceptedAuditIssue(
                identifier: "settings.reminders.lead.3", auditType: .action, description: "Action is missing",
                reason:
                    "the \"Reminders\" lead-time picker (pklnx/dokumentum-legacy#12, part 3): SwiftUI's own Picker in a grouped Form, which "
                    + "AppKit draws as a pop-up button; the app adds no gesture. VoiceOver opening it: not verified, "
                    + "maintainer's look."),
            AcceptedAuditIssue(
                identifier: "documentInfo.correspondent", auditType: .action, description: "Action is missing",
                reason:
                    "the info panel's correspondent picker, SwiftUI's own menu Picker in a grouped Form, which AppKit "
                    + "draws as a pop-up button, as \"settings.reminders.lead.3\"; reported whenever an audit sees the "
                    + "panel open (EditingSmokeTests closed it before every audit until the notes step, pklnx/dokumentum-legacy#243). "
                    + "VoiceOver opening it: not verified, maintainer's look."),
            AcceptedAuditIssue(
                identifier: "documentInfo.documentType", auditType: .action, description: "Action is missing",
                reason:
                    "the info panel's document type picker, the same Picker as the correspondent's (pklnx/dokumentum-legacy#243). VoiceOver "
                    + "opening it: not verified, maintainer's look."),
            AcceptedAuditIssue(
                identifier: "import.menu", auditType: .action, description: "Action is missing",
                reason:
                    "the AppKit toolbar menu button of a SwiftUI Menu; none of the 13 SwiftUI variants tried passes "
                    + "(pklnx/dokumentum-legacy#82). VoiceOver opening the menu: not verified, pklnx/dokumentum-legacy#3 Done-when."
            ),
            AcceptedAuditIssue(
                identifier: "documentInfo.serialNumber.menu", auditType: .action, description: "Action is missing",
                reason:
                    "the info panel's archive serial number menu (pklnx/dokumentum-legacy#14, part 3), a SwiftUI Menu like import.menu and "
                    + "cleanup.filter, whose AppKit menu button the audit reports the same. VoiceOver opening it: not "
                    + "verified, maintainer's look."),
            AcceptedAuditIssue(
                identifier: "cleanup.filter", auditType: .action, description: "Action is missing",
                reason:
                    "the cleanup sheet's Filter menu, a SwiftUI Menu like import.menu; a pop-up Picker in its place is "
                    + "reported the same (pklnx/dokumentum-legacy#112, fix round 1). Its VoiceOver name \"Filter\" is its title, not its "
                    + "label (ScanSmokeTests, pklnx/dokumentum-legacy#136). VoiceOver opening it: not verified, device check M2."
            ),
            AcceptedAuditIssue(
                identifier: "settings.suggestions.availability", auditType: .contrast, description: "Contrast failed",
                reason:
                    "the settings' availability note, primary text in callout medium on the grouped form; measured "
                    + "14.13:1 light (#262626 on #f7f7f7) and 10.14:1 dark (#dfdfdf on #302e2d) on its own "
                    + "screenshot (pklnx/dokumentum-legacy#139). The audit fails it in light for \"getting ready\" and passes the same "
                    + "element for \"turned off\". LibrarySmokeTests measures its contrast in every run."),
            AcceptedAuditIssue(
                identifier: "settings.reminders.footnote", auditType: .contrast, description: "Contrast failed",
                reason:
                    "the \"Reminders\" footnote in its own Settings tab (maintainer decision on PR pklnx/dokumentum-legacy#231), primary text "
                    + "in callout medium in the grouped form's footer, like the other sections' footnotes; measured "
                    + "10.48:1 dark (#dfdfdf on #2c2c2c) on its own screenshot (pklnx/dokumentum-legacy#224, twice). The audit failed it in "
                    + "both runs of the tab and passed it in the one form before the tabs. LibrarySmokeTests measures "
                    + "its contrast in every run."),
            AcceptedAuditIssue(
                identifier: "documentList.empty", auditType: .contrast, description: "Contrast failed",
                reason:
                    "the Inbox-empty placeholder behind the cleanup sheet (pklnx/dokumentum-legacy#256): the audit measures the occluding "
                    + "sheet's pixels where the hidden title lies (its frame straddles the sheet's material and the "
                    + "synthetic photo's dark desk), so it fails the element whatever the title's own contrast. The "
                    + "verdict (\"failed\" here, \"nearly passed\" in the next entry) and the appearance in which it "
                    + "comes depend on the window's persisted frame, and the two entries together accept every "
                    + "contrast verdict on this element. The identifier is that of all four list placeholders, and the "
                    + "cleanup audit is the only Mac audit that can see one; ScanSmokeTests measures the title's "
                    + "contrast in every run, before the sheet opens."),
            AcceptedAuditIssue(
                identifier: "documentList.empty", auditType: .contrast, description: "Contrast nearly passed",
                reason:
                    "the same covered placeholder as the entry above (pklnx/dokumentum-legacy#383): the saved frame changes between runs "
                    + "(1100×720 and 1100×853 seen; at 1100×720 the audit reported neither verdict), and at the saved "
                    + "window frame, for example 1100×853, the audit reports it as \"nearly passed\" in light and in "
                    + "dark, where the sheet's white (light) or dark (dark) runs into the photo's dark vignette or "
                    + "white corner; the element's own screenshot is a gradient, not text. The title itself measured "
                    + "14.94:1 light (#272727 on #ffffff) before the sheet opened. Which pixels lie under the hidden "
                    + "title, and so the verdict, depends on the window's frame; ScanSmokeTests measures the title's "
                    + "contrast in every run, before the sheet opens."),
            AcceptedAuditIssue(
                identifier: "documentDetail.noSelection", auditType: .contrast, description: "Contrast failed",
                reason:
                    "the \"No document selected\" placeholder behind the cleanup sheet, as \"documentList.empty\" "
                    + "(pklnx/dokumentum-legacy#256): the audit measures the occluding sheet's pixels over the hidden title, which failed it "
                    + "in light and passed it in dark at pklnx/dokumentum-legacy#256's window frame (the verdict depends on the persisted frame, "
                    + "see \"documentList.empty\"); the audit reports the two covered placeholders one after the other, and "
                    + "fails the list's first. Unoccluded the title passes the audit (LibrarySmokeTests and "
                    + "SearchSmokeTests audit it there); ScanSmokeTests measures its contrast in every run, before "
                    + "the sheet opens."),
            AcceptedAuditIssue(
                identifier: "documentInfo.notes", auditType: .contrast, description: "Contrast failed",
                reason:
                    "the note's links in the accent blue, about 4.69:1 in dark (#419cff on #322f2e) by WCAG, "
                    + "which the audit fails there although 4.5:1 is met, as on earlier elements (pklnx/dokumentum-legacy#258); "
                    + "EditingSmokeTests measures the Markdown link itself in every run, in both appearances. "
                    + "The acceptance covers the whole notes text, plain text included, of which only the links "
                    + "are measured: the plain text is the unstyled system primary (13.28:1 in dark) and no "
                    + "measurement guard is possible on this element (on the section, the plain text's own "
                    + "pixels would carry the pass). The notes audit is today the only macOS audit that sees a "
                    + "notes section."),
        ]
    #else
        /// The iPhone's accepted issues, on the cleanup sheet (pklnx/dokumentum-legacy#136) and the settings sheet (pklnx/dokumentum-legacy#139). The
        /// toolbar's Cancel, Save and Done are the system's own toolbar buttons (a glass capsule; the sheets set no
        /// tint, font or background on them). `ScanSmokeTests` and `LibrarySmokeTests` measure their text contrast
        /// from their screenshots in every run (`assertTextContrast`), so a real contrast loss still fails.
        static let acceptedAuditIssues =
            ["cleanup.cancel", "cleanup.save"].flatMap { identifier in
                [
                    AcceptedAuditIssue(
                        identifier: identifier, auditType: .contrast, description: "Contrast failed",
                        reason:
                            "the system toolbar button of the cleanup sheet; measured 20.65:1 light (#000000 on "
                            + "#fdfdfd) and 11.18:1 dark (#ffffff on #3b3b3d) on its screenshot (pklnx/dokumentum-legacy#136). The audit "
                            + "fails the text on the glass capsule whatever its contrast."),
                    AcceptedAuditIssue(
                        identifier: identifier, auditType: .dynamicType,
                        description: "Dynamic Type font sizes are partially unsupported",
                        reason:
                            "the system toolbar button of the cleanup sheet; navigation bar buttons cap their text "
                            + "size and offer the large content viewer instead (pklnx/dokumentum-legacy#136)."),
                ]
            }
            + ["topLeft", "topRight", "bottomRight", "bottomLeft"].map { corner in
                AcceptedAuditIssue(
                    identifier: "cleanup.corner.\(corner)", auditType: .contrast,
                    description: "Contrast nearly passed",
                    reason:
                        "a corner handle of the cleanup sheet: an accent dot with a white ring over the photo, no "
                        + "text; its colours behind depend on the photo (pklnx/dokumentum-legacy#136)."
                )
            }
            + [
                AcceptedAuditIssue(
                    identifier: "cleanup.rotate.label", auditType: .contrast,
                    description: "Contrast nearly passed",
                    reason:
                        "the Rotate title of the cleanup bar (pklnx/dokumentum-legacy#153): reported in every light run, not in dark; the "
                        + "title measures 7.41:1 (the accent #484aaa on white). The filter, edges and remove titles "
                        + "were never reported. `assertTextContrast` is the gate."
                )
            ]
            + [
                AcceptedAuditIssue(
                    identifier: "settings.done", auditType: .dynamicType,
                    description: "Dynamic Type font sizes are partially unsupported",
                    reason:
                        "the settings sheet's \"Done\", the system toolbar button in a glass capsule like the "
                        + "cleanup sheet's; navigation bar buttons cap their text size and offer the large content "
                        + "viewer instead (pklnx/dokumentum-legacy#139)."),
                AcceptedAuditIssue(
                    identifier: "settings.done", auditType: .contrast, description: "Contrast failed",
                    reason:
                        "the settings sheet's \"Done\", the system toolbar button in a glass capsule; the audit "
                        + "fails text on the capsule whatever its contrast (pklnx/dokumentum-legacy#136). LibrarySmokeTests measures it "
                        + "in every run (pklnx/dokumentum-legacy#139)."),
            ]
            + [
                AcceptedAuditIssue(
                    identifier: "settings.reminders.footnote", auditType: .textClipped, description: "Text clipped",
                    reason:
                        "the \"Reminders\" footnote as the audit sees it (pklnx/dokumentum-legacy#285): the audit scrolls the settings "
                        + "sheet itself, to its end (\"Backup\" since pklnx/dokumentum-legacy#279), and there the footnote's first line lies "
                        + "under the translucent navigation bar, so its top is cut. Accepted only while the element's "
                        + "top is above the bar's bottom edge plus 24 pt (`underBarMargin`); in full view it fails. The "
                        + "test's own position, before the audit, shows it in full (18-settings-reminders).",
                    onlyUnderNavigationBar: true),
                AcceptedAuditIssue(
                    identifier: "settings.reminders.footnote", auditType: .contrast, description: "Contrast failed",
                    reason:
                        "the same footnote under the bar (pklnx/dokumentum-legacy#285): the audit measures the bar's material behind its "
                        + "first line; accepted only under the bar and up to 24 pt below its edge (pklnx/dokumentum-legacy#287: in English the "
                        + "audit leaves the footnote at 18.33 pt below the bar, in full view, and reported it in some "
                        + "runs). LibrarySmokeTests measures its contrast in full view, before the audit, in every run "
                        + "(`assertTextContrast`).",
                    onlyUnderNavigationBar: true),
                AcceptedAuditIssue(
                    identifier: "settings.reminders.status.authorized", auditType: .contrast,
                    description: "Contrast failed",
                    reason:
                        "the \"Reminders\" status line under the translucent navigation bar (pklnx/dokumentum-legacy#285), where the "
                        + "audit's own scroll to the sheet's end leaves it (reported in English; German reported the "
                        + "footnote instead); accepted only under the bar and its margin. LibrarySmokeTests measures "
                        + "its contrast in full view, before the audit, in every run (`assertTextContrast`).",
                    onlyUnderNavigationBar: true),
            ]
            + ["matching.cancel", "matching.save"].flatMap { identifier in
                [
                    AcceptedAuditIssue(
                        identifier: identifier, auditType: .contrast, description: "Contrast failed",
                        reason:
                            "the rule sheet's system toolbar button in a glass capsule, as the cleanup sheet's "
                            + "(pklnx/dokumentum-legacy#136); the audit fails text on the capsule whatever its contrast. EditingSmokeTests "
                            + "measures Cancel and the enabled Save in every run (pklnx/dokumentum-legacy#200)."),
                    AcceptedAuditIssue(
                        identifier: identifier, auditType: .dynamicType,
                        description: "Dynamic Type font sizes are partially unsupported",
                        reason:
                            "the rule sheet's system toolbar button; navigation bar buttons cap their text size and "
                            + "offer the large content viewer instead (pklnx/dokumentum-legacy#136, pklnx/dokumentum-legacy#200)."
                    ),
                ]
            }
            + [
                AcceptedAuditIssue(
                    identifier: "settings.suggestions.availability", auditType: .textClipped,
                    description: "Text clipped",
                    reason:
                        "the settings' availability note wraps in full at AccessibilityXXXL (checked on screenshots, pklnx/dokumentum-legacy#139); "
                        + "the audit reports the same on the app's other wrapping texts without an identifier "
                        + "(document titles, the status line, sidebar rows)."),
                AcceptedAuditIssue(
                    identifier: "settings.suggestions.privacy", auditType: .textClipped, description: "Text clipped",
                    reason:
                        "the settings' privacy statement, laid out as the availability note above it (pklnx/dokumentum-legacy#139); first "
                        + "reported once the \"Matching\" section made the form longer than the screen (pklnx/dokumentum-legacy#200), while "
                        + "the statement is shown in full (EditingSmokeTests' settings screenshot)."),
                AcceptedAuditIssue(
                    identifier: "matching.error", auditType: .textClipped, description: "Text clipped",
                    reason:
                        "the rule sheet's line under the pattern field, laid out as the settings' availability note "
                        + "(a hidden symbol and primary callout medium text that wraps; the note wraps in full at "
                        + "AccessibilityXXXL, pklnx/dokumentum-legacy#139). A look at this line at that size is still open (pklnx/dokumentum-legacy#200, not "
                        + "verified)."),
            ]
            + ["notesEditor.cancel", "notesEditor.save"].flatMap { identifier in
                [
                    AcceptedAuditIssue(
                        identifier: identifier, auditType: .contrast, description: "Contrast failed",
                        reason:
                            "the notes editor's system toolbar button in a glass capsule, as the rule sheet's (pklnx/dokumentum-legacy#136, "
                            + "pklnx/dokumentum-legacy#200); the audit fails text on the capsule whatever its contrast. EditingSmokeTests "
                            + "measures Cancel and the enabled Save in every run (pklnx/dokumentum-legacy#243)."),
                    AcceptedAuditIssue(
                        identifier: identifier, auditType: .dynamicType,
                        description: "Dynamic Type font sizes are partially unsupported",
                        reason:
                            "the notes editor's system toolbar button; navigation bar buttons cap their text size and "
                            + "offer the large content viewer instead (pklnx/dokumentum-legacy#136, pklnx/dokumentum-legacy#243)."
                    ),
                ]
            }
            + [
                AcceptedAuditIssue(
                    identifier: "notesEditor.hint", auditType: .textClipped, description: "Text clipped",
                    reason:
                        "the notes editor's Markdown line, footnote text that wraps; it shows in full on the "
                        + "notes-editor screenshot at the default size (pklnx/dokumentum-legacy#243). A look at AccessibilityXXXL is open."
                )
            ]
            + [
                AcceptedAuditIssue(
                    identifier: "fallbackTakeover.notice", auditType: .textClipped, description: "Text clipped",
                    reason:
                        "the take-over bar's notice (pklnx/dokumentum-legacy#54 item 11, part 2), callout medium text that wraps inside the "
                        + "bar's own scroll view, so it is never cut: in German at the default size the audit reports "
                        + "its three lines (frame 370 x 61.33 pt, iPhone 18 Pro, iOS 27.0) as text that \"may be "
                        + "clipped at larger Dynamic Type sizes\", while the screenshot shows them in full; at "
                        + "AccessibilityXXXL the same audit reports nothing (FallbackTakeoverSmokeTests, review B2 of "
                        + "pklnx/dokumentum-legacy#433)."),
                AcceptedAuditIssue(
                    identifier: "fallbackTakeover.notice", auditType: .contrast, description: "Contrast failed",
                    reason:
                        "accepted only at AccessibilityXXXL in dark (`condition`, #66; at any other size or in light "
                        + "the issue fails). The take-over bar at that size and appearance (pklnx/dokumentum-legacy#458): the audit's element for the notice "
                        + "is 481 pt high and holds the notice (white on the black window), the whole \"Take Over\" "
                        + "capsule and the empty list's title; the capsule's fill #484aaa against the black window is "
                        + "2.84:1 (the accepted cost of the fill, `look.md`). At the base the same dark run failed on "
                        + "`fallbackTakeover.takeOver` instead (white on #9791f1, 2.75:1). The label on the fill is "
                        + "measured 7.41:1 by `assertFilledButton` in `FallbackTakeoverSmokeTests` in every run, and "
                        + "the notice text is white on black, measured on `fallbackTakeover.sentences`, the visible "
                        + "part of the notice, by `assertTextContrast` in the same test (21.00:1 in dark).",
                    condition: .init(contentSize: "AccessibilityXXXL", appearance: "dark")),
            ]
            + [
                AcceptedAuditIssue(
                    identifier: "archiveExport.start", auditType: .dynamicType,
                    description: "Dynamic Type font sizes are unsupported",
                    reason:
                        "the settings' \"Export Archive\" (pklnx/dokumentum-legacy#17, part 2), a plain Form button with the default text "
                        + "style, like \"settings.matching.apply\"; reported only while the \"Backup\" section is the "
                        + "last thing in the settings (the form cannot scroll it higher), and not after a result with "
                        + "lists below it. Its text grows with Dynamic Type on the screenshots at AccessibilityXXXL "
                        + "(pklnx/dokumentum-legacy#270)."),
                AcceptedAuditIssue(
                    identifier: "archiveExport.start", auditType: .textClipped, description: "Text clipped",
                    reason:
                        "the same button in the same position, reported with the Dynamic Type issue above; it shows in "
                        + "full on the export screenshots at the default size and at AccessibilityXXXL (pklnx/dokumentum-legacy#270)."
                ),
                AcceptedAuditIssue(
                    identifier: "archiveExport.start", auditType: .contrast, description: "Contrast failed",
                    reason:
                        "the same button in the same position, in dark: the audit's element screenshot showed only the "
                        + "black below the form, not the button (pklnx/dokumentum-legacy#270). The accent's text reaches 4.5:1 by "
                        + "check-project.py, and ArchiveExportSmokeTests measures the button in every run."),
                AcceptedAuditIssue(
                    identifier: "archiveExport.withoutPDF", auditType: .contrast,
                    description: "Contrast nearly passed",
                    reason:
                        "the export result's \"Without PDF\" heading (pklnx/dokumentum-legacy#283): the system's own section header, on "
                        + "which the app sets no colour; measured 3.29:1 light (#85858b on #f2f2f7, iOS 27.0) on "
                        + "its screenshot, below 4.5:1. The audit reported it at rest in one run of five. "
                        + "ArchiveExportSmokeTests measures it in every run against a floor of 3:1, so a heading "
                        + "fainter than the system's still fails."),
            ]
            + ["settings.matching.result", "settings.matching.apply"].map { identifier in
                AcceptedAuditIssue(
                    identifier: identifier, auditType: .dynamicType,
                    description: "Dynamic Type font sizes are partially unsupported",
                    reason:
                        "the settings' \"Matching\" section after a run: its result line (primary callout medium "
                        + "text; reported as a verbatim text, as localized texts and in a stack alike) and, in "
                        + "another run, the system's own Form button above it (pklnx/dokumentum-legacy#200). Both use text styles that "
                        + "follow Dynamic Type; a look at AccessibilityXXXL is still open (pklnx/dokumentum-legacy#200, not verified)."
                )
            }
            + [
                AcceptedAuditIssue(
                    identifier: "settings.reminders.status.authorized", auditType: .dynamicType,
                    description: "Dynamic Type font sizes are unsupported",
                    reason:
                        "the settings' \"Reminders\" status line (pklnx/dokumentum-legacy#12, part 3): primary callout medium text laid "
                        + "out as the availability note (a hidden symbol and the text in a stack); reported as the "
                        + "row's own text, in a stack with its button and in this form alike. It uses a text style "
                        + "that follows Dynamic Type; a look at AccessibilityXL is still open: LibrarySmokeTests at "
                        + "that size stops earlier, at the Scanned receipt row (PR of pklnx/dokumentum-legacy#217, not verified)."
                ),
                AcceptedAuditIssue(
                    identifier: "settings.reminders.status.authorized", auditType: .textClipped,
                    description: "Text clipped",
                    reason:
                        "the same status line, laid out as the availability note, which the audit reports the "
                        + "same way (pklnx/dokumentum-legacy#139); it wraps in full on 18-settings-reminders at the default size."
                ),
            ]
    #endif

    /// Returns once the app's window shows the same pixels in two screenshots in a row: rows that a form inserts,
    /// removes or highlights have come to rest. For an audit right after a tap or a change of the rows (pklnx/dokumentum-legacy#283): the
    /// audit measures an element's contrast on a screenshot, and one taken while a row fades in or its highlight
    /// fades out was reported "Contrast failed" or "Contrast nearly passed" in one run and not in the next. No fixed
    /// wait: the signal is the window itself; after `attempts` screenshots it returns `false`.
    @discardableResult
    func waitUntilWindowSettles(attempts: Int = 30) -> Bool {
        var last = app.windows.firstMatch.screenshot().pngRepresentation
        for _ in 0..<attempts {
            let next = app.windows.firstMatch.screenshot().pngRepresentation
            if next == last { return true }
            last = next
        }
        return false
    }

    /// The bottom edge of the front navigation bar, from the bars' frames and whether each is hittable. A bar under a
    /// sheet is covered, so it is not hittable; of the hittable bars the one that starts lowest is the sheet's own (a
    /// sheet sits below the screen's top). With none hittable the lowest-starting of all; with no bar, 0 (pklnx/dokumentum-legacy#287, N1).
    static func frontBarBottom(_ bars: [(frame: CGRect, hittable: Bool)]) -> CGFloat {
        let candidates = bars.filter { $0.hittable && !$0.frame.isEmpty }
        let pool = candidates.isEmpty ? bars.filter { !$0.frame.isEmpty } : candidates
        return pool.max { $0.frame.minY < $1.frame.minY }?.frame.maxY ?? 0
    }

    /// What an audit does with an issue on the element with this identifier (pklnx/dokumentum-legacy#280).
    enum AuditCoverage: Equatable {
        /// Not one of the app's identifiers (a system control, an element without one): listed, never failing.
        case notTheApps
        /// One of the app's, but outside the audit's `scope`: listed as `OUT OF SCOPE`, never failing.
        case outOfScope
        /// One of the app's and in scope (every one without a `scope`): it fails unless it is accepted.
        case counted
    }

    /// The scope filter of `auditAccessibility`, apart so that `TextContrastTests` can pin it.
    static func auditCoverage(ofIdentifier identifier: String, scope: [String]?) -> AuditCoverage {
        guard appIdentifierPrefixes.contains(where: { identifier.hasPrefix($0) }) else { return .notTheApps }
        if let scope, !scope.contains(where: { identifier.hasPrefix($0) }) { return .outOfScope }
        return .counted
    }

    /// Runs the system's accessibility audit on what is shown now (plan of pklnx/dokumentum-legacy#3, T12). An issue on an element with
    /// one of the app's own identifiers fails the test, unless it is one of `acceptedAuditIssues`; the others
    /// (system controls, elements without an identifier) are listed in a text attachment named `audit-<name>`, for
    /// the PR body, and do not fail it.
    ///
    /// - Parameters:
    ///   - scope: when given, only issues on elements whose identifier starts with one of these prefixes fail;
    ///   the app's other elements are listed as `OUT OF SCOPE`. For an audit of one section at the end of the iPhone's
    ///   settings (pklnx/dokumentum-legacy#270), where the audit also reports the sections above it, which their own tests audit in their own
    ///   positions ("Contrast failed" on the "Reminders" rows it measures under the translucent navigation bar).
    ///   - excluding: audit types that are left out. `ArchiveImportSmokeTests` leaves out `.contrast` (pklnx/dokumentum-legacy#283): in the
    ///     iPhone's settings in light the audit reported plain primary text on a white row, the section headings and
    ///     the accent's buttons "Contrast failed" or "Contrast nearly passed" in one run and not in the next, on
    ///     screens that were at rest and showed each element in full (the plan of pklnx/dokumentum-legacy#89 found the same of regular text
    ///     in light); `assertTextContrast` measures those elements instead.
    ///   - contentSize: the Dynamic Type size the screen is shown at, for the accepted issues that hold at one size
    ///     (`AcceptedAuditIssue.condition`). Default: the run's `contentSize`; a test that launches at a size of its
    ///     own passes it, so the audit reads it from the call and not from the environment. The appearance is read from
    ///     the device (`deviceAppearance`).
    func auditAccessibility(
        _ name: String, in testCase: XCTestCase, scope: [String]? = nil,
        excluding excluded: XCUIAccessibilityAuditType = [], contentSize: String? = UITestApp.contentSize,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let appearance = Self.deviceAppearance
        var listed: [String] = []
        var reported = Set<Int>()
        // The navigation bar's bottom edge as the audit leaves the screen, for the entries accepted only under it
        // (pklnx/dokumentum-legacy#285). The bar of what is in front, not the maximum over all bars (pklnx/dokumentum-legacy#287, N1): XCUI can expose the
        // library's bar under a sheet, and it may reach lower than the sheet's own.
        let bars = app.navigationBars.allElementsBoundByIndex.map { (frame: $0.frame, hittable: $0.isHittable) }
        let barBottom = Self.frontBarBottom(bars)
        listed.append(
            "navigation bars (frame, hittable), bottom used \(barBottom): "
                + bars.map { "\($0.frame) \($0.hittable)" }.joined(separator: "; "))
        do {
            try app.performAccessibilityAudit(for: XCUIAccessibilityAuditType.all.subtracting(excluded)) { issue in
                let identifier = issue.element?.identifier ?? ""
                let description =
                    "\(issue.auditType.rawValue) \(issue.compactDescription) | id: \(identifier) | label: \(issue.element?.label ?? "")"
                switch Self.auditCoverage(ofIdentifier: identifier, scope: scope) {
                case .notTheApps:
                    listed.append(description)
                    return true
                case .outOfScope:
                    listed.append("OUT OF SCOPE " + description)
                    return true
                case .counted:
                    break
                }
                if let index = Self.acceptedAuditIssues.firstIndex(where: {
                    $0.matches(issue, barBottom: barBottom, contentSize: contentSize, appearance: appearance)
                }) {
                    reported.insert(index)
                    let accepted = Self.acceptedAuditIssues[index]
                    // The frame of an element accepted by its position, to measure the margin from (pklnx/dokumentum-legacy#287).
                    let position = accepted.onlyUnderNavigationBar ? " | frame: \(issue.element?.frame ?? .zero)" : ""
                    listed.append("ACCEPTED (\(accepted.reason)) " + description + position)
                    return true
                }
                listed.append("FAIL " + description)
                // The test stops at this failure (`continueAfterFailure = false`), before the listing below is
                // attached, so the failing issue is attached here: its element, type and label (pklnx/dokumentum-legacy#285).
                let failure = XCTAttachment(
                    string: "FAIL " + description + " | frame: \(issue.element?.frame ?? .zero)")
                failure.name = Self.attachmentName("audit-" + name + "-FAIL")
                failure.lifetime = .keepAlways
                testCase.add(failure)
                return false
            }
        } catch {
            XCTFail("accessibility audit \(name): \(error)", file: file, line: line)
        }
        for (index, accepted) in Self.acceptedAuditIssues.enumerated() where !reported.contains(index) {
            let inForce = accepted.isInForce(contentSize: contentSize, appearance: appearance)
            let state = inForce ? "not reported" : "not in force here"
            listed.append(
                "ACCEPTED, \(state): \(accepted.auditType.rawValue) \(accepted.description) | id: \(accepted.identifier)"
            )
        }
        let attachment = XCTAttachment(string: listed.isEmpty ? "no issues" : listed.joined(separator: "\n"))
        attachment.name = Self.attachmentName("audit-" + name)
        attachment.lifetime = .keepAlways
        testCase.add(attachment)
    }

    /// Measures the text contrast of the element with this identifier on the element's own pixels (pklnx/dokumentum-legacy#276), from its
    /// own screenshot, never the screen's (pklnx/dokumentum-legacy#89). The audit cannot be this check: in light it fails regular-weight
    /// text whatever its colour (plan of pklnx/dokumentum-legacy#89, finding 2). The PNG is decoded at its native pixel size and drawn 1:1
    /// into sRGB, so a 2× display or a display profile does not blur or shift the stems (plan review N1).
    ///
    /// What is measured (`TextContrast`): the background is the most common pixel; the content is every pixel at
    /// 1.3:1 or more against it; content connected to the frame's edge is dropped, since it is not the element's —
    /// the desktop behind the window's rounded corner, the list around a capsule or a selection, a clipped
    /// neighbour; the text is the farthest pixel of what is kept. Four checks, each with its own message:
    /// - something is kept: with nothing clear of the edge there is nothing to measure, and the whole frame is
    ///   never the fallback;
    /// - the text's ratio reaches `minimum` (pklnx/dokumentum-legacy#193);
    /// - at least `minimumPixels` kept pixels reach it, so one stray pixel cannot pass (N2);
    /// - at least `minimumShare` of the kept components of 4 px or more hold a pixel that reaches it, so one dark
    ///   icon inside a label cannot carry faint text. A call site whose element legitimately holds weaker content
    ///   beside its text (a selected row's secondary lines) passes 0.
    ///
    /// What it does not see: text that touches the frame's edge is dropped with the edge (a tight frame loses
    /// those glyphs; the rest must carry the checks). When the surround, not the element's fill, is the most
    /// common pixel, the background is misread; a call site that knows its fill pins it (`TrashSmokeTests`).
    /// Dropped content is judged too (pklnx/dokumentum-legacy#287): the pixels in dropped components of at most `TextContrast.bulkFraction` of
    /// the frame (what could be text joined to the edge; a surround is bigger) against the kept pixels, but only the
    /// faint ones (pklnx/dokumentum-legacy#356): a component with `TextContrast.strongComponentPixels` or more pixels at `minimum`:1 is strong
    /// text that joined the edge and does not count. A share above `maximumDroppedShare` (default 0.5, pinned in
    /// `TextContrastTests`; exactly 0.5 passes) fails, so faint text joined to the edge cannot hide behind a dark inner
    /// icon. Measured on the iPhone before pklnx/dokumentum-legacy#356 (full `UISmoke`, iPhone 18 Pro, iOS 27.0, light, 2026-11-21): at most
    /// 0.37 in English (`archiveImport.progress`) and 0.30 in German (the same element), 0.88 and 0.89 for
    /// `documentList.swipe.restore`, whose call site turns the check off with 1 (the list around its capsule is
    /// dropped in pieces, so it is not a surround). The progress figures were the bar's fill, in the app's accent at
    /// 7.7 to 8.0:1: strong, so the rule exempts it (the track is 1.27:1 and is not content, the label is 21:1 and
    /// clear of the edge). Those elements now measure 0.00 in light. The iPhone's dark bar is measured too (iPhone
    /// 18 Pro, iOS 27.0, English, dark): the fill is 5.7 to 5.9:1, the track is 1.5:1 and joins the fill into one
    /// component larger than a tenth of the frame, so the bar counts as bulk and is never counted; the share is 0.00
    /// before and after pklnx/dokumentum-legacy#356. The
    /// Mac's shares are in `docs/development/ui-tests.md`. Faint text joined into a component larger than a tenth of
    /// the frame counts as bulk and is never counted, whatever its colour; a dropped component that mixes strong and
    /// faint pixels counts as strong. If every kept component is under 4 px the majority rule has no voter and
    /// passes; the ratio and the pixel count still apply.
    /// Inner content that is not text — an icon clear of the edge, a thumbnail — counts as one component and can
    /// supply the farthest pixel, so the ratio is an upper bound where such content is darker than the text.
    ///
    /// `excludingBottom` (pklnx/dokumentum-legacy#356) cuts that many points from the foot of the element's screenshot before measuring,
    /// scaled by the screenshot's width over the frame's width. For an element that holds something that is not text
    /// below its text: a `ProgressView`'s bar is one AX element with its label (no text child), its fill starts at the
    /// frame's edge and never reaches 4.5:1. A call site names the band and the gap it lies in. A band as tall as the
    /// frame or taller fails with a message. When the band is above 0, the check also fails if the last row left holds
    /// content (1.3:1 or more), which catches a band that slices the text or leaves the bar's top row; the guard is
    /// off at band 0, because a frame as tall as its text has content in its last row.
    ///
    /// The measurement is printed and attached as `contrast-<name>`, with the whole frame's old measure beside it
    /// for comparison only; on a failure the element's screenshot is attached too.
    @discardableResult
    func assertTextContrast(
        _ identifier: String, atLeast minimum: Double = 4.5, minimumPixels: Int = 10, minimumShare: Double = 0.5,
        maximumDroppedShare: Double = TextContrast.defaultMaximumDroppedShare, excludingBottom: Double = 0,
        in testCase: XCTestCase, file: StaticString = #filePath, line: UInt = #line
    ) -> TextContrast? {
        assertTextContrast(
            element(identifier), name: identifier, atLeast: minimum, minimumPixels: minimumPixels,
            minimumShare: minimumShare, maximumDroppedShare: maximumDroppedShare, excludingBottom: excludingBottom,
            in: testCase, file: file, line: line)
    }

    /// The element form of `assertTextContrast`: for an element found by something other than its identifier, such
    /// as a Markdown link inside a note (pklnx/dokumentum-legacy#258), whose run has no identifier of its own; `name` stands in for the
    /// identifier in the failure, the log line and the attachments. The element is waited for here as well, so a
    /// missing one fails the same "did not appear" path.
    @discardableResult
    func assertTextContrast(
        _ element: XCUIElement, name: String, atLeast minimum: Double = 4.5, minimumPixels: Int = 10,
        minimumShare: Double = 0.5, maximumDroppedShare: Double = TextContrast.defaultMaximumDroppedShare,
        excludingBottom: Double = 0, in testCase: XCTestCase, file: StaticString = #filePath, line: UInt = #line
    ) -> TextContrast? {
        guard
            let (contrast, screenshot) = measureTextContrast(
                element, name: name, atLeast: minimum, excludingBottom: excludingBottom, in: testCase, file: file,
                line: line)
        else { return nil }
        if let reason = contrast.failure(
            minimum: minimum, minimumPixels: minimumPixels, minimumShare: minimumShare,
            maximumDroppedShare: maximumDroppedShare)
        {
            let image = XCTAttachment(screenshot: screenshot)
            image.name = Self.attachmentName("contrast-failed-" + name)
            image.lifetime = .keepAlways
            testCase.add(image)
            XCTFail("\(name): \(contrast.description); \(reason)", file: file, line: line)
        }
        return contrast
    }

    /// The measuring half of `assertTextContrast` (#67): waits for the element, takes its own screenshot, measures it
    /// and prints and attaches the measurement (`contrast-<name>`), and judges nothing. It fails the test, and returns
    /// nil, only when the element did not appear, the band is not shorter than the frame, or the screenshot cannot be
    /// measured. A caller that does not gate the ratio (today's number in a date picker, whose cell moves with the day)
    /// still has to judge the measurement's guards (`TextContrast.guardFailure`), or it can pass on nothing.
    func measureTextContrast(
        _ element: XCUIElement, name: String, atLeast minimum: Double = 4.5, excludingBottom: Double = 0,
        in testCase: XCTestCase, file: StaticString = #filePath, line: UInt = #line
    ) -> (contrast: TextContrast, screenshot: XCUIScreenshot)? {
        guard element.waitForExistence(timeout: 20) else {
            XCTFail("\(name) did not appear", file: file, line: line)
            return nil
        }
        let frame = element.frame
        guard excludingBottom < frame.height else {
            XCTFail(
                "\(name): the band of \(excludingBottom) pt is not shorter than the frame's \(frame.height) pt",
                file: file, line: line)
            return nil
        }
        let screenshot = element.screenshot()
        guard
            let contrast = TextContrast(
                png: screenshot.pngRepresentation, minimum: minimum, excludingBottom: excludingBottom,
                frameWidth: frame.width)
        else {
            XCTFail("\(name): the screenshot could not be measured", file: file, line: line)
            return nil
        }
        let summary =
            "CONTRAST \(Self.attachmentName(name)): \(contrast.description), "
            + "\(contrast.pixelsReachingMinimum) px ≥ \(minimum):1; "
            + contrast.measurementDetail(minimum: minimum)
        print(summary)
        let measurement = XCTAttachment(string: summary)
        measurement.name = Self.attachmentName("contrast-" + name)
        measurement.lifetime = .keepAlways
        testCase.add(measurement)
        return (contrast, screenshot)
    }
}

extension UITestApp {
    /// The accent's fill (`AccentFill`, #2, P4): what white labels sit on.
    static let accentFill: UInt32 = 0x484AAA

    /// The destructive fill (`DestructiveFill`, pklnx/dokumentum-legacy#464): what white labels sit on in a destructive swipe action.
    static let destructiveFill: UInt32 = 0xD70015

    /// A swipe action's content sits white on its fill (pklnx/dokumentum-legacy#464; `look.md`): measured on the action's own screenshot, the
    /// background pinned to `fill` within `TextContrast.isClose`'s tolerance. What is in the fill depends on the row
    /// (iOS 27): on the document row (Move to Trash, Restore) the icon alone, its title drawn by the system below the
    /// capsule in grey on the list and not measured here (accepted as system-drawn, `look.md`); on the saved view's
    /// sidebar row the icon and the word. `minimumComponents` asks for more than the icon (1 component) where the word
    /// is in the fill. The dropped-share check is off: the frame also holds the list around the action
    /// (`TrashSmokeTests`).
    func assertSwipeActionFill(
        _ identifier: String, onFill fill: UInt32, minimumComponents: Int = 1, in testCase: XCTestCase,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard
            let contrast = assertTextContrast(
                identifier, maximumDroppedShare: 1, in: testCase, file: file, line: line)
        else { return }
        let fillText = String(format: "#%06x", fill)
        XCTAssertTrue(
            TextContrast.isClose(contrast.background, to: fill),
            "\(identifier): the swipe action is not the fill \(fillText): \(contrast)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(
            contrast.keptComponents, minimumComponents,
            "\(identifier): fewer components on the fill than the icon and the word (the icon is 1): \(contrast)",
            file: file, line: line)
    }

    /// A button whose white label sits on the accent's fill (pklnx/dokumentum-legacy#458; `look.md`): the label's contrast is measured on the
    /// button's own pixels and the background is pinned to the fill within `TextContrast.isClose`'s tolerance. The
    /// measured background is logged and attached (`FILL <name>: ...`) so a tolerance is never widened unseen, and the
    /// button's screenshot is attached as `fill-<name>`. Like the restore swipe action's pin (`TrashSmokeTests`), the
    /// dropped-share check is off: the frame also holds the window around the button's corners.
    @discardableResult
    func assertFilledButton(
        _ identifier: String, in testCase: XCTestCase, file: StaticString = #filePath, line: UInt = #line
    ) -> TextContrast? {
        let contrast = assertTextContrast(identifier, maximumDroppedShare: 1, in: testCase, file: file, line: line)
        let button = element(identifier)
        let image = XCTAttachment(screenshot: button.screenshot())
        image.name = Self.attachmentName("fill-" + identifier)
        image.lifetime = .keepAlways
        testCase.add(image)
        guard let contrast else { return nil }
        let background = String(contrast.background, radix: 16)
        let summary =
            "FILL \(Self.attachmentName(identifier)): background #\(background), "
            + "label #\(String(contrast.text, radix: 16)), \(contrast.description)"
        print(summary)
        let figure = XCTAttachment(string: summary)
        figure.name = Self.attachmentName("fill-figure-" + identifier)
        figure.lifetime = .keepAlways
        testCase.add(figure)
        XCTAssertTrue(
            TextContrast.isClose(contrast.background, to: Self.accentFill),
            "\(identifier) is not the accent's fill #484aaa: \(contrast)", file: file, line: line)
        return contrast
    }
}

extension UITestApp {
    /// The date picker's tint (`DatePickerTint`, #67; `look.md`): what the capsule's text, the popover's chevron and
    /// today's number are drawn in while the popover is open.
    static let datePickerTintDark: UInt32 = 0xD4D2F9
    static let datePickerTintLight: UInt32 = 0x484AAA

    /// The tint of this run's appearance: the simulator's setting (`deviceAppearance`). Nil when it is unspecified, so a
    /// test fails loudly instead of measuring against a guess.
    static var datePickerTint: UInt32? {
        switch deviceAppearance {
        case "dark": return datePickerTintDark
        case "light": return datePickerTintLight
        default: return nil
        }
    }

    /// The width in points of the compact date picker's popover button that holds the chevron (`DatePicker.Show`, the
    /// month title and the chevron beside it): the trailing strip of the button's screenshot holds the chevron and
    /// nothing else (#67; measured on iOS 27: the title ends before it). A wider strip reaches the white title, whose
    /// colour is not the tint, so the pin on the strip fails.
    static let datePickerChevronStrip = 17.0

    /// The chevron beside the month title of an open date picker (#67): cropped from the screenshot of the button
    /// `DatePicker.Show`, since the button's own text is white. The ratio is gated (`minimum`), and the strip's text
    /// must be close to `tint` (`TextContrast.isClose`), so the modifier is shown to reach the popover and a strip that
    /// reaches the title fails. The measurement is attached as `contrast-<name>`, the strip as `chevron-<name>`.
    @discardableResult
    func assertDatePickerChevron(
        _ button: XCUIElement, name: String, tint: UInt32, strip points: Double = UITestApp.datePickerChevronStrip,
        atLeast minimum: Double = 4.5, in testCase: XCTestCase, file: StaticString = #filePath, line: UInt = #line
    ) -> TextContrast? {
        guard button.waitForExistence(timeout: 20) else {
            XCTFail("\(name) did not appear", file: file, line: line)
            return nil
        }
        let frame = button.frame
        guard
            let strip = TextContrast.trailingStrip(
                png: button.screenshot().pngRepresentation, points: points, frameWidth: frame.width),
            let contrast = TextContrast(png: strip, minimum: minimum)
        else {
            XCTFail(
                "\(name): the chevron's strip of \(points) pt could not be cut from \(frame.width) pt and measured",
                file: file, line: line)
            return nil
        }
        let summary =
            "CONTRAST \(Self.attachmentName(name)): \(contrast.description), "
            + "\(contrast.pixelsReachingMinimum) px ≥ \(minimum):1; strip \(points) pt of \(frame.width) pt; "
            + contrast.measurementDetail(minimum: minimum)
        print(summary)
        let figure = XCTAttachment(string: summary)
        figure.name = Self.attachmentName("contrast-" + name)
        figure.lifetime = .keepAlways
        testCase.add(figure)
        let image = XCTAttachment(data: strip, uniformTypeIdentifier: "public.png")
        image.name = Self.attachmentName("chevron-" + name)
        image.lifetime = .keepAlways
        testCase.add(image)
        if let reason = contrast.failure(
            minimum: minimum, minimumPixels: 10, minimumShare: 0.5,
            maximumDroppedShare: TextContrast.defaultMaximumDroppedShare)
        {
            XCTFail("\(name): \(contrast.description); \(reason)", file: file, line: line)
        }
        XCTAssertTrue(
            TextContrast.isClose(contrast.text, to: tint),
            "\(name): the strip's text is #\(String(format: "%06x", contrast.text)), not the date picker's tint "
                + "#\(String(format: "%06x", tint)): \(contrast)",
            file: file, line: line)
        return contrast
    }

    /// Today's number in an open date picker (#67): pinned to the tint, not gated on its ratio. The number sits on a
    /// disc the system fills with the tint at a low alpha over the glass, and the glass follows what lies under the
    /// popover, so the ratio changes with the cell today falls in, which moves with the day (`look.md`). The test
    /// attaches it (`date-today-<name>`: the ratio, the disc, the text) and fails only on what is not the day's:
    /// the element missing, a screenshot that cannot be measured, nothing kept clear of the edge, too few kept pixels
    /// (`TextContrast.guardFailure`), or a text that is not close to `tint`.
    @discardableResult
    func measureDatePickerToday(
        _ today: XCUIElement, name: String, tint: UInt32, minimumPixels: Int = 10, in testCase: XCTestCase,
        file: StaticString = #filePath, line: UInt = #line
    ) -> TextContrast? {
        guard let (contrast, screenshot) = measureTextContrast(today, name: name, in: testCase, file: file, line: line)
        else { return nil }
        let figure =
            "DATE TODAY \(Self.attachmentName(name)): \(contrast.description); disc #\(String(format: "%06x", contrast.background)), "
            + "text #\(String(format: "%06x", contrast.text)), ratio \(String(format: "%.2f", contrast.ratio)):1 "
            + "(pinned to the tint, not gated)"
        print(figure)
        let attachment = XCTAttachment(string: figure)
        attachment.name = Self.attachmentName("date-today-" + name)
        attachment.lifetime = .keepAlways
        testCase.add(attachment)
        if let reason = contrast.guardFailure(minimumPixels: minimumPixels) {
            let image = XCTAttachment(screenshot: screenshot)
            image.name = Self.attachmentName("date-today-failed-" + name)
            image.lifetime = .keepAlways
            testCase.add(image)
            XCTFail("\(name): \(contrast.description); \(reason)", file: file, line: line)
            return contrast
        }
        XCTAssertTrue(
            TextContrast.isClose(contrast.text, to: tint),
            "\(name): today's number is #\(String(format: "%06x", contrast.text)), not the date picker's tint "
                + "#\(String(format: "%06x", tint)): \(contrast)",
            file: file, line: line)
        return contrast
    }
}

extension UITestApp {
    /// The band `assertTextContrast(excludingBottom:)` cuts from the foot of a list row that is followed by another
    /// row (#65): 2 pt on the iPhone, 0 on the Mac, whose calls stay as they were. The row's
    /// frame includes the separator below it. In dark it is `#404043` on the row's `#2c2c2e`, 1.3:1, 3 px high and 1014
    /// px wide at 3x (rows 153 to 155 of 156), so it counts as faint content that touches the edge: on
    /// `archiveImport.usedDocumentTypes.<invoice>` it measured 3042 dropped px against 1963 kept, a dropped share of
    /// 0.61, and failed an otherwise right row (white on `#2c2c2e`, 13.94:1). Only the row followed by another row has
    /// one; the last row of a section has none. In light it is under the 1.3 threshold. 2 pt are 6 px at 3x: rows 150
    /// to 152 are empty, so the guard on the last row left stays clean. The valid band is about 1 pt to 18 pt, up to
    /// the text's last row (97).
    #if os(iOS)
        static let rowSeparatorBand = 2.0
    #else
        static let rowSeparatorBand = 0.0
    #endif

    /// The band `assertTextContrast(excludingBottom:)` cuts from the foot of a progress element (pklnx/dokumentum-legacy#356): 17 pt on the
    /// Mac, 0 on the iPhone, whose calls stay as they were. A `ProgressView` is one AX progress indicator with no text
    /// child, so its screenshot holds the label and the bar, and the bar's fill starts at the frame's edge and never
    /// reaches 4.5:1 (4.02:1 in light, 3.65 to 3.75:1 in dark). On the Mac the frame is 35 pt high: the label ends at
    /// row 14, rows 15 to 20 are empty and the bar is rows 21 to 28 (measured on the 1× screenshots of the planner's
    /// runs, 480 and 520 pt wide). The valid band is 14 to 19 pt: below 14 the bar's top row stays, from 20 on the
    /// descender row is cut. 17 leaves 3 pt of margin on one side and 2 on the other. The layout is not measured
    /// for the indeterminate state; `assertTextContrast` fails loudly then (its guard on the last row left, or the
    /// ratio when the label is cut away), never silently.
    #if os(macOS)
        static let progressBarBand = 17.0
    #else
        static let progressBarBand = 0.0
    #endif

    /// Before the progress is measured on the Mac, waits until its value reads as a number, so the band is not
    /// applied to an indeterminate layout (pklnx/dokumentum-legacy#356). A number, not "above 0": a run can start at "0 of n". The export's
    /// value read 0.2222… in hold mode. If the indeterminate form also reports a number, the wait does nothing and the
    /// guard in `assertTextContrast` is the protection. On the iPhone it returns at once: its band is 0.
    func waitUntilProgressHasANumber(
        _ progress: XCUIElement, name: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        #if os(macOS)
            let isNumber = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    MainActor.assumeIsolated { Self.isNumber(progress.value) }
                }, object: nil)
            XCTAssertEqual(
                XCTWaiter.wait(for: [isNumber], timeout: 30), .completed, "\(name) has no numeric value",
                file: file, line: line)
        #endif
    }

    /// Whether an element's value is a number, as a number or as the text of one.
    static func isNumber(_ value: Any?) -> Bool {
        if value is NSNumber { return true }
        if let text = value as? String { return Double(text) != nil }
        return false
    }

    /// How many pixels of two rows' leading `width` × `height` pt differ by more than 0.15 in relative luminance
    /// (pklnx/dokumentum-legacy#6, part 4: a thumbnail against the placeholder), and the thumbnail's area in pixels at the screenshots'
    /// scale. Each PNG is drawn 1:1 into sRGB; `pointWidths` are the elements' widths in points, for the scale.
    static func leadingBandDifference(
        _ first: XCUIScreenshot, _ second: XCUIScreenshot, width: CGFloat, height: CGFloat,
        pointWidths: (CGFloat, CGFloat)
    ) -> (differing: Int, thumbnailArea: Int)? {
        guard let a = Pixels(png: first.pngRepresentation), let b = Pixels(png: second.pngRepresentation),
            pointWidths.0 > 0, pointWidths.1 > 0
        else { return nil }
        let scale = CGFloat(a.width) / pointWidths.0
        guard abs(CGFloat(b.width) / pointWidths.1 - scale) < 0.01 else { return nil }
        let bandWidth = min(Int(width * scale), a.width, b.width)
        let bandHeight = min(Int(height * scale), a.height, b.height)
        var differing = 0
        for y in 0..<bandHeight {
            for x in 0..<bandWidth where abs(a.luminance(x, y) - b.luminance(x, y)) > 0.15 {
                differing += 1
            }
        }
        // The thumbnail is 40 × 56 pt.
        return (differing, Int(40 * scale * 56 * scale))
    }

    /// A PNG's pixels in sRGB, top row first.
    struct Pixels {
        let width: Int
        let height: Int
        private let bytes: [UInt8]

        init?(png: Data) {
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                let sRGB = CGColorSpace(name: CGColorSpace.sRGB), image.width > 0, image.height > 0
            else { return nil }
            width = image.width
            height = image.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard
                    let context = CGContext(
                        data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                        bytesPerRow: image.width * 4, space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { return false }
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return true
            }
            guard drawn else { return nil }
            bytes = pixels
        }

        /// WCAG 2 relative luminance of the pixel at `x`, `y` (from the top left).
        func luminance(_ x: Int, _ y: Int) -> Double {
            let index = (y * width + x) * 4
            func linear(_ component: UInt8) -> Double {
                let value = Double(component) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(bytes[index]) + 0.7152 * linear(bytes[index + 1]) + 0.0722 * linear(bytes[index + 2])
        }
    }
}

#if os(macOS)
    /// The Settings window's toolbar tabs, in their order (`SettingsView`); shared by the macOS smoke tests, which
    /// open them with `openSettingsTab`.
    enum SettingsTab: Int {
        case suggestions, matching, reminders, spotlight
    }

    extension XCTestCase {
        /// Opens a tab of the Settings window by its position (tests read no localized text) and attaches the window's
        /// own screenshot, `mac-settings-<tab>`. Only the selected pane is in the accessibility tree (one pane per tab
        /// since pklnx/dokumentum-legacy#231), so a test that looks for an element of another pane opens that tab first; the click works from
        /// whatever pane the window starts on (the Settings scene persists its tab).
        @MainActor
        func openSettingsTab(
            _ tab: SettingsTab, _ ui: UITestApp, file: StaticString = #filePath, line: UInt = #line
        ) {
            let window = ui.app.windows.containing(.any, identifier: "settings").firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 20), "no Settings window", file: file, line: line)
            let buttons = window.toolbars.buttons
            let button =
                buttons.count > tab.rawValue
                ? buttons.element(boundBy: tab.rawValue)
                : window.toolbars
                    .radioButtons.element(boundBy: tab.rawValue)
            XCTAssertTrue(button.waitForExistence(timeout: 10), "no tab \(tab)", file: file, line: line)
            button.click()
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.name = UITestApp.attachmentName("mac-settings-\(tab)")
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    /// The Mac's File menu and the items the smoke tests click or check, as the catalog has them, in English and German
    /// (a UI test reads no localized text but a menu's titles).
    enum FileMenu {
        static let titles = ["File", "Ablage"]
        static let importDocuments = ["Import Documents…", "Dokumente importieren …"]
        static let importArchive = ["Import Archive…", "Archiv importieren …"]
        static let exportArchive = ["Export Archive…", "Archiv exportieren …"]
        /// The three items that open a panel (pklnx/dokumentum-legacy#368).
        static let panelItems = [importDocuments, importArchive, exportArchive]
    }

    extension UITestApp {
        /// Opens the File menu, waits for the item with one of `titles` to be enabled and clicks it. `whileOpen` is
        /// called with the File menu bar item once the item is enabled, before the click (a test attaches the open
        /// menu's pixels there: `fileMenu.menus.firstMatch`).
        func clickFileMenuItem(
            _ titles: [String], whileOpen: ((XCUIElement) -> Void)? = nil, file: StaticString = #filePath,
            line: UInt = #line
        ) {
            let fileMenu = openFileMenu(file: file, line: line)
            let item = fileMenuItem(titles, in: fileMenu, file: file, line: line)
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: item)
            XCTAssertEqual(
                XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "“\(titles[0])” is disabled", file: file,
                line: line)
            whileOpen?(fileMenu)
            item.click()
        }

        /// Opens the File menu and checks that each item of `items` (each by its titles) is enabled, or disabled, then
        /// closes the menu. The menu follows the focused values a moment after a sheet's change, so each check waits for
        /// the expected state; `when` names the moment in the failure.
        func assertFileMenuItems(
            _ items: [[String]], areOn expected: Bool, _ when: String, file: StaticString = #filePath,
            line: UInt = #line
        ) {
            let fileMenu = openFileMenu(file: file, line: line)
            for titles in items {
                let item = fileMenuItem(titles, in: fileMenu, file: file, line: line)
                let reached = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "isEnabled == %@", NSNumber(value: expected)), object: item)
                XCTAssertEqual(
                    XCTWaiter.wait(for: [reached], timeout: 10), .completed,
                    "“\(titles[0])” is \(expected ? "off" : "on") \(when)", file: file, line: line)
            }
            app.typeKey(.escape, modifierFlags: [])
        }

        /// Opens the File menu, with the app in front first: the items are off without a focused window.
        private func openFileMenu(file: StaticString, line: UInt) -> XCUIElement {
            app.activate()
            let fileMenu = app.menuBars.menuBarItems.matching(NSPredicate(format: "title IN %@", FileMenu.titles))
                .firstMatch
            XCTAssertTrue(fileMenu.waitForExistence(timeout: 10), "no File menu", file: file, line: line)
            fileMenu.click()
            return fileMenu
        }

        /// The item of the open File menu with one of `titles`.
        private func fileMenuItem(
            _ titles: [String], in fileMenu: XCUIElement, file: StaticString, line: UInt
        ) -> XCUIElement {
            let item = fileMenu.menuItems.matching(NSPredicate(format: "title IN %@", titles)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 10), "no “\(titles[0])” item", file: file, line: line)
            return item
        }
    }
#endif

/// The text contrast of a PNG of one text element (`UITestApp.assertTextContrast`), measured on the element's own
/// pixels (pklnx/dokumentum-legacy#276): the background is the most common pixel, the content every pixel at `contentThreshold`:1 or more
/// against it, and every 8-connected piece of content that touches the frame's edge is dropped — the desktop behind
/// a window's rounded corner, the list around a capsule or a selection, a clipped neighbour. The text is the
/// farthest pixel of what is kept.
struct TextContrast: CustomStringConvertible {
    /// A pixel is content from this ratio against the background. A material's noise stays under it (below 1.1:1
    /// on the Mac's sidebar in both appearances, plan of pklnx/dokumentum-legacy#276).
    static let contentThreshold = 1.3
    /// The majority rule counts kept components from this many pixels; smaller ones are dots and antialiasing.
    static let sizedComponentPixels = 4
    /// A dropped component larger than this share of the frame's area is bulk — a surround, a fill, the desktop
    /// behind a corner — and does not count as a dropped share (pklnx/dokumentum-legacy#287); a smaller one may be text joined to the edge.
    /// Faint text that is joined into a component over this size is bulk too and is never counted.
    static let bulkFraction = 0.1
    /// A dropped small component is judged strong, and not counted toward the dropped share, when at least this many
    /// of its pixels reach the minimum on their own (pklnx/dokumentum-legacy#356): strong text that joined the edge is not faint. The same
    /// floor as `minimumPixels` for kept text; the smallest strong dropped component measured had 16.
    static let strongComponentPixels = 10
    /// `assertTextContrast`'s default for the largest dropped share (pklnx/dokumentum-legacy#287): above the measured maximum of the
    /// iPhone's elements before pklnx/dokumentum-legacy#356 (0.37 in English, 0.30 in German; the progress bar's fill, now exempt), at
    /// 0.5 itself a frame still passes. Only faint dropped components count (`strongComponentPixels`).
    static let defaultMaximumDroppedShare = 0.5

    /// sRGB, 0xRRGGBB.
    let background: UInt32
    /// The kept pixel farthest from the background in relative luminance; the background when nothing is kept.
    let text: UInt32
    /// WCAG 2 contrast ratio of `text` on `background`.
    let ratio: Double
    /// The kept pixels whose ratio on the background reaches the minimum.
    let pixelsReachingMinimum: Int
    /// The content pixels clear of the frame's edge.
    let keptPixels: Int
    /// The content's components clear of the frame's edge.
    let keptComponents: Int
    /// The kept components of at least `sizedComponentPixels` pixels, and those of them with a pixel reaching the
    /// minimum: the majority rule's two numbers.
    let sizedComponents: Int
    let reachingComponents: Int
    /// The content pixels dropped with the components touching the edge.
    let droppedPixels: Int
    /// Of those, the pixels in dropped components no larger than `bulkFraction` of the frame, with fewer than
    /// `strongComponentPixels` pixels reaching the minimum: what could be faint text that joined the edge, as opposed
    /// to a surround (pklnx/dokumentum-legacy#287) or to strong text (pklnx/dokumentum-legacy#356).
    let droppedSmallPixels: Int
    /// The pixels in dropped components no larger than `bulkFraction` of the frame that are strong: at least
    /// `strongComponentPixels` of their pixels reach the minimum. They do not count toward the dropped share (pklnx/dokumentum-legacy#356).
    let droppedStrongPixels: Int
    /// The rows cut from the foot of the frame before measuring (`excludingBottom`), 0 for none.
    let cutRows: Int
    /// The content pixels in the last row left after the cut. With a cut, content there means the cut slices
    /// something or leaves the bar's top row, and the check fails (pklnx/dokumentum-legacy#356).
    let lastRowContentPixels: Int
    /// The measure before pklnx/dokumentum-legacy#276, over every pixel of the frame, for the log line only: it shows what the edge drop
    /// removed. Nothing is asserted on it.
    let frameRatio: Double
    let framePixelsReachingMinimum: Int

    var description: String {
        String(format: "#%06x on #%06x, %.2f:1", text, background, ratio)
    }

    /// The rest of the log line: what was kept, the majority rule's numbers, what the edge drop removed and the
    /// whole frame's measure.
    func measurementDetail(minimum: Double) -> String {
        String(
            format: "kept %d px in %d components, %d of %d components ≥ %d px reach %.2f:1; "
                + "dropped %d px at the edge, %d of them faint in small components and %d strong ones "
                + "not counted (dropped share %.2f); cut %d rows, %d content px in the last row left; "
                + "whole frame %.2f:1, %d px",
            keptPixels, keptComponents, reachingComponents, sizedComponents, Self.sizedComponentPixels, minimum,
            droppedPixels, droppedSmallPixels, droppedStrongPixels, droppedShare, cutRows, lastRowContentPixels,
            frameRatio, framePixelsReachingMinimum)
    }

    /// The share of the faint small dropped pixels among them and the kept ones: how much of what could be faint text
    /// was dropped at the edge and so did not vote (pklnx/dokumentum-legacy#287). Strong dropped components are not in it (pklnx/dokumentum-legacy#356). 0 when
    /// there is neither.
    var droppedShare: Double {
        let total = droppedSmallPixels + keptPixels
        return total == 0 ? 0 : Double(droppedSmallPixels) / Double(total)
    }

    /// Why this measurement fails `assertTextContrast`'s checks, in their order, or nil when it passes.
    func failure(
        minimum: Double, minimumPixels: Int, minimumShare: Double, maximumDroppedShare: Double = 1
    ) -> String? {
        if cutRows > 0, lastRowContentPixels > 0 {
            return "the cut of \(cutRows) rows leaves \(lastRowContentPixels) content px in its last row: "
                + "it slices the text or leaves the bar's top row"
        }
        if keptPixels == 0 {
            return "nothing in the frame is clear of its edge, so there is no text to measure"
        }
        if pixelsReachingMinimum < minimumPixels {
            return "only \(pixelsReachingMinimum) px reach \(minimum):1, \(minimumPixels) needed"
        }
        if ratio < minimum {
            return "the measured ratio is below \(minimum):1"
        }
        if !componentsReach(share: minimumShare) {
            return "only \(reachingComponents) of \(sizedComponents) components reach \(minimum):1, "
                + "a share of \(minimumShare) needed"
        }
        if droppedShare > maximumDroppedShare {
            return "\(droppedSmallPixels) px of faint small content were dropped at the frame's edge against "
                + "\(keptPixels) kept, a dropped share of \(droppedShare) above \(maximumDroppedShare): "
                + "text joined to the edge did not vote"
        }
        return nil
    }

    /// Why a measurement whose ratio is not gated is still empty (#67), or nil: nothing is kept clear of the frame's
    /// edge, or fewer than `minimumPixels` kept pixels. The ratio and the pixels reaching it are not asked for, so the
    /// call can pin the text's colour and attach the ratio without failing on it; but a missing glyph, a frame that
    /// holds only a fill or one that holds a stray pixel cannot pass.
    func guardFailure(minimumPixels: Int) -> String? {
        if keptPixels == 0 {
            return "nothing in the frame is clear of its edge, so there is no text to measure"
        }
        if keptPixels < minimumPixels {
            return "only \(keptPixels) kept px, \(minimumPixels) needed"
        }
        return nil
    }

    /// The PNG of the trailing `points` of a screenshot `frameWidth` pt wide, full height: the points scaled by the
    /// screenshot's width over the frame's, rounded (#67). Nil when the width is missing, the strip is empty or is not
    /// narrower than the screenshot, or the PNG cannot be read or written.
    static func trailingStrip(png: Data, points: Double, frameWidth: Double) -> Data? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            points > 0, frameWidth > 0
        else { return nil }
        let columns = Int((points * Double(image.width) / frameWidth).rounded())
        guard columns > 0, columns < image.width,
            let strip = image.cropping(
                to: CGRect(x: image.width - columns, y: 0, width: columns, height: image.height))
        else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, strip, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// Whether at least `share` of the sized kept components hold a pixel reaching the minimum.
    func componentsReach(share: Double) -> Bool {
        Double(reachingComponents) >= share * Double(sizedComponents)
    }

    /// The rows that `excludingBottom` points cut from a screenshot `pngWidth` px wide of a frame `frameWidth` pt
    /// wide: the points scaled by the screenshot's width over the frame's, rounded (pklnx/dokumentum-legacy#356).
    static func rowsCut(points: Double, pngWidth: Int, frameWidth: Double) -> Int? {
        guard points >= 0, frameWidth > 0, pngWidth > 0 else { return nil }
        return Int((points * Double(pngWidth) / frameWidth).rounded())
    }

    /// - Parameters:
    ///   - excludingBottom: points cut from the foot of the frame before measuring (pklnx/dokumentum-legacy#356), at the screenshot's scale
    ///     (`frameWidth`, the element's width in points, is needed for it). Nil when the frame's width is missing or
    ///     the cut is as tall as the frame or taller.
    init?(png: Data, minimum: Double, excludingBottom: Double = 0, frameWidth: Double = 0) {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let sRGB = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: sRGB,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let rows =
            excludingBottom == 0 ? 0 : Self.rowsCut(points: excludingBottom, pngWidth: width, frameWidth: frameWidth)
        guard let cut = rows else { return nil }
        var colours = [UInt32](repeating: 0, count: width * height)
        for index in colours.indices {
            let byte = index * 4
            colours[index] = UInt32(pixels[byte]) << 16 | UInt32(pixels[byte + 1]) << 8 | UInt32(pixels[byte + 2])
        }
        self.init(pixels: colours, width: width, minimum: minimum, excludingBottomRows: cut)
    }

    /// The measurement of sRGB pixels (0xRRGGBB), top row first, `width` to a row, after `excludingBottomRows` rows
    /// are cut from the foot (pklnx/dokumentum-legacy#356). Nil when the cut is negative or as tall as the frame or taller.
    init?(pixels allPixels: [UInt32], width: Int, minimum: Double, excludingBottomRows: Int = 0) {
        guard width > 0, !allPixels.isEmpty, allPixels.count.isMultiple(of: width) else { return nil }
        guard excludingBottomRows >= 0, excludingBottomRows < allPixels.count / width else { return nil }
        let height = allPixels.count / width - excludingBottomRows
        let pixels = Array(allPixels.prefix(height * width))
        var counts: [UInt32: Int] = [:]
        for rgb in pixels {
            counts[rgb, default: 0] += 1
        }
        // The most common colour; on a tie the lower value, so the result does not depend on the order.
        let mostCommon = counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }
        guard let background = mostCommon?.key else { return nil }
        let backgroundLuminance = Self.luminance(background)
        // Per colour: its distance from the background in luminance and its ratio on it.
        var measures: [UInt32: (distance: Double, ratio: Double)] = [:]
        var frameFarthest = 0.0
        var frameFarthestColour = background
        var frameRatio = 1.0
        var frameReaching = 0
        for (rgb, count) in counts {
            let luminance = Self.luminance(rgb)
            let measure = (abs(luminance - backgroundLuminance), Self.ratio(luminance, backgroundLuminance))
            measures[rgb] = measure
            // On a tie the lower value, so the log does not depend on the dictionary's order (pklnx/dokumentum-legacy#287).
            if measure.0 > frameFarthest || (measure.0 == frameFarthest && rgb < frameFarthestColour) {
                frameFarthest = measure.0
                frameFarthestColour = rgb
                frameRatio = measure.1
            }
            if measure.1 >= minimum {
                frameReaching += count
            }
        }

        var text = background
        var farthest = 0.0
        var reaching = 0
        var keptPixels = 0
        var keptComponents = 0
        var sizedComponents = 0
        var reachingComponents = 0
        var droppedPixels = 0
        var droppedSmallPixels = 0
        var droppedStrongPixels = 0
        let isContent = pixels.map { (measures[$0]?.ratio ?? 1) >= Self.contentThreshold }
        var visited = [Bool](repeating: false, count: pixels.count)
        var stack: [Int] = []
        for start in pixels.indices where isContent[start] && !visited[start] {
            // One 8-connected component of the content.
            var size = 0
            var componentReaching = 0
            var componentFarthest = 0.0
            var componentText = background
            var touchesEdge = false
            visited[start] = true
            stack.append(start)
            while let index = stack.popLast() {
                let x = index % width
                let y = index / width
                size += 1
                if let measure = measures[pixels[index]] {
                    if measure.ratio >= minimum {
                        componentReaching += 1
                    }
                    if measure.distance > componentFarthest {
                        componentFarthest = measure.distance
                        componentText = pixels[index]
                    }
                }
                if x == 0 || y == 0 || x == width - 1 || y == height - 1 {
                    touchesEdge = true
                }
                for neighbourY in max(y - 1, 0)...min(y + 1, height - 1) {
                    for neighbourX in max(x - 1, 0)...min(x + 1, width - 1) {
                        let neighbour = neighbourY * width + neighbourX
                        if isContent[neighbour] && !visited[neighbour] {
                            visited[neighbour] = true
                            stack.append(neighbour)
                        }
                    }
                }
            }
            guard !touchesEdge else {
                droppedPixels += size
                if Double(size) <= Self.bulkFraction * Double(pixels.count) {
                    if componentReaching >= Self.strongComponentPixels {
                        droppedStrongPixels += size
                    } else {
                        droppedSmallPixels += size
                    }
                }
                continue
            }
            keptComponents += 1
            keptPixels += size
            reaching += componentReaching
            if size >= Self.sizedComponentPixels {
                sizedComponents += 1
                if componentReaching > 0 {
                    reachingComponents += 1
                }
            }
            // On a tie the lower value, as for the background.
            if componentFarthest > farthest || (componentFarthest == farthest && componentText < text) {
                farthest = componentFarthest
                text = componentText
            }
        }
        self.background = background
        self.text = text
        self.ratio = Self.ratio(Self.luminance(text), backgroundLuminance)
        self.pixelsReachingMinimum = reaching
        self.keptPixels = keptPixels
        self.keptComponents = keptComponents
        self.sizedComponents = sizedComponents
        self.reachingComponents = reachingComponents
        self.droppedPixels = droppedPixels
        self.droppedSmallPixels = droppedSmallPixels
        self.droppedStrongPixels = droppedStrongPixels
        self.cutRows = excludingBottomRows
        self.lastRowContentPixels = isContent[((height - 1) * width)...].reduce(0) { $0 + ($1 ? 1 : 0) }
        self.frameRatio = frameRatio
        self.framePixelsReachingMinimum = frameReaching
    }

    /// WCAG 2 relative luminance of an sRGB colour.
    static func luminance(_ rgb: UInt32) -> Double {
        func linear(_ component: UInt32) -> Double {
            let value = Double(component & 0xff) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
    }

    /// Whether two sRGB colours differ by at most `tolerance` in every channel (rendering may shift a colour slightly).
    static func isClose(_ first: UInt32, to second: UInt32, tolerance: Int = 6) -> Bool {
        [16, 8, 0].allSatisfy { shift in
            abs(Int(first >> UInt32(shift) & 0xff) - Int(second >> UInt32(shift) & 0xff)) <= tolerance
        }
    }

    static func ratio(_ first: Double, _ second: Double) -> Double {
        (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}

/// The window's frame and the visible screen as pure functions (#65), so `TextContrastTests`
/// can pin them without a screen. AppKit's coordinates start at the bottom left of the primary screen, those of
/// `XCUIElement.frame` at its top left.
enum ScreenFrames {
    /// The size of a new window (the app's default, `ui-tests.md`).
    static let windowSize = CGSize(width: 1100, height: 720)

    /// A rect in AppKit's bottom-left coordinates as `XCUIElement.frame` shows it, top-left. `screenHeight` is the
    /// primary screen's height.
    static func topLeft(_ rect: CGRect, screenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: screenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// An `NSWindow Frame` value (`x y width height screenX screenY screenWidth screenHeight`, bottom-left) for a
    /// window of `size` centred across the visible frame, its top just under the menu bar, so its foot lies above the
    /// Dock for any height up to the visible frame's. A size larger than the visible frame is cut to it.
    static func windowFrameValue(size: CGSize = windowSize, visibleFrame: CGRect, screenFrame: CGRect) -> String {
        let width = min(size.width, visibleFrame.width)
        let height = min(size.height, visibleFrame.height)
        let x = (visibleFrame.minX + (visibleFrame.width - width) / 2).rounded(.down)
        let y = (visibleFrame.maxY - height).rounded(.down)
        return [x, y, width, height, screenFrame.minX, screenFrame.minY, screenFrame.width, screenFrame.height]
            .map { String(Int($0)) }.joined(separator: " ")
    }

    /// Whether the element's frame is not empty and lies in full inside the visible frame, both top-left.
    static func lies(_ frame: CGRect, inside visibleFrame: CGRect) -> Bool {
        !frame.isEmpty && visibleFrame.contains(frame)
    }

    #if os(macOS)
        /// The launch arguments that open the window in view: `-NSWindow Frame library-AppWindow-1 <value>`, in the
        /// argument domain, which overrides the saved frame the real app shares. Nil without a screen.
        static func windowFrameArgument() -> [String]? {
            guard let screen = NSScreen.screens.first else { return nil }
            return [
                "-NSWindow Frame library-AppWindow-1",
                windowFrameValue(visibleFrame: screen.visibleFrame, screenFrame: screen.frame),
            ]
        }

        /// The primary screen's visible frame (without menu bar and Dock) in `XCUIElement.frame`'s coordinates.
        static func visibleFrameTopLeft() -> CGRect? {
            guard let screen = NSScreen.screens.first else { return nil }
            return topLeft(screen.visibleFrame, screenHeight: screen.frame.height)
        }
    #endif
}

extension UITestApp {
    /// On the Mac, fails the test with the frames when the element is not hittable or does not lie inside the visible
    /// screen (#65). A click on an element under the Dock lands on the Dock and the test then
    /// waits 20 s for a result that never comes; this fails first, with the cause. Nothing on the iPhone.
    func assertOnVisibleScreen(
        _ identifier: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        #if os(macOS)
            let element = element(identifier)
            guard element.waitForExistence(timeout: 20) else {
                XCTFail("\(identifier) did not appear", file: file, line: line)
                return
            }
            guard let visible = ScreenFrames.visibleFrameTopLeft() else {
                XCTFail("no screen to check \(identifier) against", file: file, line: line)
                return
            }
            let window = app.windows.firstMatch.frame
            XCTAssertTrue(
                element.isHittable && ScreenFrames.lies(element.frame, inside: visible),
                "\(identifier) lies outside the visible screen: element \(element.frame), window \(window), "
                    + "visible frame \(visible), hittable \(element.isHittable)", file: file, line: line)
        #endif
    }
}
