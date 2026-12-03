#if os(macOS)
    import AppKit
    import DokumentumTestSupport
    import Foundation
    import SwiftUI
    import Testing

    @testable import Dokumentum

    /// Presses the alert's own button as a click would (`performClick`), the way the app's alerts are
    /// answered: the button's action ends the alert's window-modal session from a main-actor job,
    /// outside the display cycle. A dismissal through the binding would end it inside the layout pass
    /// that saw the flip, the path whose close animation re-entered the update cycle and crashed the
    /// test host under load (pklnx/dokumentum-legacy#410). The alert's buttons clear the presented flag themselves.
    /// - Returns: whether `title`'s button was found on `sheet`.
    @MainActor private func pressAlertButton(_ title: String, of sheet: NSWindow?) -> Bool {
        func find(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title { return button }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        guard let content = sheet?.contentView, let button = find(content) else { return false }
        button.performClick(nil)
        return true
    }

    @MainActor @Observable private final class Shown {
        var outer = false
        var inner = false
        var alert = false
    }

    private struct SheetBody: View {
        let label: String
        var body: some View { Text(verbatim: label).frame(width: 200, height: 100) }
    }

    /// A sheet and an alert on an inner view, another sheet on an outer one: the inner sheet takes the outer one's
    /// place, as the photo cleanup takes the export sheet's (pklnx/dokumentum-legacy#350), and the alert is held under the outer sheet.
    private struct TwoLevels: View {
        @Bindable var shown: Shown
        var body: some View {
            Color.clear
                .sheet(isPresented: $shown.inner) { SheetBody(label: "inner") }
                .alert(Text(verbatim: "Alert"), isPresented: $shown.alert) { Button(String("OK")) {} }
                .frame(width: 600, height: 500)
                .sheet(isPresented: $shown.outer) { SheetBody(label: "outer") }
        }
    }

    /// A sheet in the inspector (where the notes editor sits) under a sheet outside it: the inner one is held.
    private struct InspectorLevels: View {
        @Bindable var shown: Shown
        var body: some View {
            Color.clear
                .inspector(isPresented: .constant(true)) {
                    Color.clear.sheet(isPresented: $shown.inner) { SheetBody(label: "inner") }
                }
                .frame(width: 600, height: 500)
                .sheet(isPresented: $shown.outer) { SheetBody(label: "outer") }
        }
    }

    /// A sheet on a sheet, as the notes editor's discard confirmation.
    private struct Nested: View {
        @Bindable var shown: Shown
        var body: some View {
            Color.clear
                .frame(width: 600, height: 500)
                .sheet(isPresented: $shown.outer) {
                    SheetBody(label: "outer").sheet(isPresented: $shown.inner) { SheetBody(label: "inner") }
                }
        }
    }

    /// `WindowSheetTracking` (pklnx/dokumentum-legacy#368): whether a window shows a sheet, an alert or a panel, counted from the window's
    /// sheet notifications, for the File menu items that open a panel. Hosted in windows as `ArchiveSheetClosingTests`
    /// hosts its views; each test reads the window's `WindowSheetState` and waits for the window's own state
    /// (`attachedSheet`, `sheets`), the signals of a sheet that is up, queued or gone. The cases are the ones the count
    /// relies on, measured in the plan review of pklnx/dokumentum-legacy#368: a sheet, an alert, a sheet on a sheet, a held inspector sheet
    /// and a held alert that are withdrawn, an inner sheet that takes an outer sheet's place, a sheet that is up before
    /// the view joins the window, and a view that moves to another window. A shown alert is answered
    /// through its own OK button, never through its binding: the binding's flip ends the alert's session
    /// inside the display cycle, and that close animation re-entered the update cycle and crashed the
    /// test host under load (pklnx/dokumentum-legacy#410); the app's alerts are answered by their buttons too.
    ///
    /// Counter-proofs: (a) without the `didEndSheet` observer → "still shows a sheet after it closed"; (b) without the
    /// `willBeginSheet` observer → "no sheet seen while the sheet is up"; (c) `reset(to:)` always to 0 → "the sheet
    /// that was up before is not seen"; (d) no `reset(to:)` on a window change → "the new window shows a sheet".
    @MainActor @Suite(.serialized)
    struct WindowSheetTrackingTests {
        private func window() throws -> NSWindow {
            let screen = try #require(NSScreen.screens.first, "the test host has a screen")
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 620, y: screen.visibleFrame.minY + 40))
            window.orderFrontRegardless()
            return window
        }

        private func host<Content: View>(_ view: Content, _ state: WindowSheetState) throws -> NSWindow {
            let window = try window()
            window.contentView = NSHostingView(rootView: view.modifier(WindowSheetTracking(state: state)))
            return window
        }

        /// A plain AppKit sheet window.
        private func panel() -> NSWindow {
            let panel = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            return panel
        }

        @Test func aSheetIsSeenWhileItIsUp() async throws {
            let shown = Shown()
            let state = WindowSheetState()
            let window = try host(TwoLevels(shown: shown), state)
            defer { window.close() }
            #expect(!state.showsSheet, "a sheet seen before any is up")

            shown.outer = true
            try await TestSupport.waitUntil("the sheet did not come up") { window.attachedSheet != nil }
            try await TestSupport.waitUntil("no sheet seen while the sheet is up") { state.showsSheet }
            shown.outer = false
            try await TestSupport.waitUntil("the sheet did not close") { window.attachedSheet == nil }
            try await TestSupport.waitUntil("still shows a sheet after it closed") { !state.showsSheet }
        }

        /// An alert is seen while it is up, like a sheet (pklnx/dokumentum-legacy#368), and its end brings the count back. The
        /// alert is answered through its own OK button, as the app's alerts are: the button's action ends
        /// the window-modal session outside the display cycle, and the close animation runs none of the
        /// path that re-entered the update cycle and crashed the test host under load (pklnx/dokumentum-legacy#410) — a
        /// binding's flip would end it inside the layout pass that saw the flip.
        @Test func anAlertIsSeenWhileItIsUp() async throws {
            let shown = Shown()
            let state = WindowSheetState()
            let window = try host(TwoLevels(shown: shown), state)
            defer { window.close() }

            shown.alert = true
            try await TestSupport.waitUntil("the alert did not come up") { window.attachedSheet != nil }
            try await TestSupport.waitUntil("no sheet seen while the alert is up") { state.showsSheet }
            #expect(pressAlertButton("OK", of: window.attachedSheet), "the alert shows no OK button")
            try await TestSupport.waitUntil("the alert did not close") { window.attachedSheet == nil }
            try await TestSupport.waitUntil("still shows a sheet after the alert closed") { !state.showsSheet }
            try await TestSupport.waitUntil("the alert's answer did not clear its flag") { !shown.alert }
        }

        /// The inner sheet belongs to the outer sheet's window: the main window counts once, and nothing after both.
        @Test func aSheetOnASheetCountsOnce() async throws {
            let shown = Shown()
            let state = WindowSheetState()
            let window = try host(Nested(shown: shown), state)
            defer { window.close() }

            shown.outer = true
            try await TestSupport.waitUntil("the outer sheet did not come up") { window.attachedSheet != nil }
            let outer = try #require(window.attachedSheet)
            shown.inner = true
            try await TestSupport.waitUntil("the inner sheet did not come up") { outer.attachedSheet != nil }
            #expect(state.count == 1, "the window counts \(state.count) sheets")
            shown.inner = false
            try await TestSupport.waitUntil("the inner sheet did not close") { outer.attachedSheet == nil }
            #expect(state.showsSheet, "the outer sheet is not seen after the inner one closed")
            shown.outer = false
            try await TestSupport.waitUntil("the outer sheet did not close") { window.attachedSheet == nil }
            try await TestSupport.waitUntil("still shows a sheet after both closed") { !state.showsSheet }
        }

        /// An inspector's sheet asked for under the outer sheet waits in the window's queue (`sheets`), and withdrawn it
        /// posts nothing: the count stays at the outer sheet's.
        @Test func aHeldInspectorSheetThatIsWithdrawnLeavesTheCount() async throws {
            let shown = Shown()
            let state = WindowSheetState()
            let window = try host(InspectorLevels(shown: shown), state)
            defer { window.close() }

            shown.outer = true
            try await TestSupport.waitUntil("the outer sheet did not come up") { window.attachedSheet != nil }
            let outer = try #require(window.attachedSheet)
            shown.inner = true
            try await TestSupport.waitUntil("the inner sheet was not queued") { window.sheets.count == 2 }
            shown.inner = false
            try await TestSupport.waitUntil("the inner sheet was not withdrawn") { window.sheets.count == 1 }
            #expect(window.attachedSheet === outer, "the outer sheet was replaced")
            #expect(state.count == 1, "the window counts \(state.count) sheets")
            shown.outer = false
            try await TestSupport.waitUntil("the outer sheet did not close") { window.attachedSheet == nil }
            try await TestSupport.waitUntil("still shows a sheet after the outer one closed") { !state.showsSheet }
        }

        /// An alert asked for under the outer sheet is held the same way, and withdrawn it posts nothing.
        @Test func aHeldAlertThatIsWithdrawnLeavesTheCount() async throws {
            let shown = Shown()
            let state = WindowSheetState()
            let window = try host(TwoLevels(shown: shown), state)
            defer { window.close() }

            shown.outer = true
            try await TestSupport.waitUntil("the outer sheet did not come up") { window.attachedSheet != nil }
            shown.alert = true
            try await TestSupport.waitUntil("the alert was not queued") { window.sheets.count == 2 }
            shown.alert = false
            try await TestSupport.waitUntil("the alert was not withdrawn") { window.sheets.count == 1 }
            #expect(state.count == 1, "the window counts \(state.count) sheets")
            shown.outer = false
            try await TestSupport.waitUntil("the outer sheet did not close") { window.attachedSheet == nil }
            try await TestSupport.waitUntil("still shows a sheet after the outer one closed") { !state.showsSheet }
        }

        /// An inner sheet takes the outer sheet's place: the outer one ends, then the inner one begins. The count is
        /// balanced, and when the outer sheet is back and closes, nothing is left.
        @Test func anInnerSheetThatTakesTheOuterOnesPlaceKeepsTheCount() async throws {
            let shown = Shown()
            let state = WindowSheetState()
            let window = try host(TwoLevels(shown: shown), state)
            defer { window.close() }

            shown.outer = true
            try await TestSupport.waitUntil("the outer sheet did not come up") { window.attachedSheet != nil }
            let outer = try #require(window.attachedSheet)
            shown.inner = true
            try await TestSupport.waitUntil("the inner sheet did not take the outer one's place") {
                window.attachedSheet != nil && window.attachedSheet !== outer
            }
            try await TestSupport.waitUntil("no sheet seen while the inner sheet is up") { state.showsSheet }
            #expect(state.count == 1, "the window counts \(state.count) sheets")
            let inner = try #require(window.attachedSheet)
            shown.inner = false
            try await TestSupport.waitUntil("the outer sheet did not come back") {
                window.attachedSheet != nil && window.attachedSheet !== inner
            }
            try await TestSupport.waitUntil("no sheet seen while the outer sheet is back") { state.showsSheet }
            #expect(state.count == 1, "the window counts \(state.count) sheets")
            shown.outer = false
            try await TestSupport.waitUntil("the outer sheet did not close") { window.attachedSheet == nil }
            try await TestSupport.waitUntil("still shows a sheet after both closed") { !state.showsSheet }
        }

        /// A view that joins a window with a sheet up starts from `attachedSheet`: no notification comes for that one.
        @Test func aSheetThatIsUpBeforeTheViewJoinsIsSeen() async throws {
            let window = try window()
            defer { window.close() }
            let sheet = panel()
            window.beginSheet(sheet, completionHandler: nil)
            try await TestSupport.waitUntil("the sheet did not come up") { window.attachedSheet === sheet }

            let state = WindowSheetState()
            window.contentView = NSHostingView(rootView: Color.clear.modifier(WindowSheetTracking(state: state)))
            try await TestSupport.waitUntil("the sheet that was up before is not seen") { state.showsSheet }
            window.endSheet(sheet)
            try await TestSupport.waitUntil("the sheet did not close") { window.attachedSheet == nil }
            try await TestSupport.waitUntil("still shows a sheet after it closed") { !state.showsSheet }
        }

        /// A view that moves to another window starts from that window's state and follows only that window's sheets.
        @Test func aViewThatMovesFollowsItsNewWindow() async throws {
            let first = try window()
            let second = try window()
            defer {
                first.close()
                second.close()
            }
            let state = WindowSheetState()
            let hosting = NSHostingView(rootView: Color.clear.modifier(WindowSheetTracking(state: state)))
            first.contentView = hosting
            let sheet = panel()
            first.beginSheet(sheet, completionHandler: nil)
            try await TestSupport.waitUntil("the first window's sheet is not seen") { state.showsSheet }

            first.contentView = NSView()
            second.contentView = hosting
            try await TestSupport.waitUntil("the view did not move") { hosting.window === second }
            #expect(!state.showsSheet, "the new window shows a sheet")
            first.endSheet(sheet)
            try await TestSupport.waitUntil("the first window's sheet did not close") { first.attachedSheet == nil }

            let other = panel()
            second.beginSheet(other, completionHandler: nil)
            try await TestSupport.waitUntil("the second window's sheet did not come up") {
                second.attachedSheet === other
            }
            try await TestSupport.waitUntil("the second window's sheet is not seen") { state.showsSheet }
            #expect(state.count == 1, "the window counts \(state.count) sheets")
            second.endSheet(other)
            try await TestSupport.waitUntil("the second window's sheet did not close") { second.attachedSheet == nil }
            try await TestSupport.waitUntil("still shows a sheet after it closed") { !state.showsSheet }
        }
    }
#endif
