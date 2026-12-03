#if os(macOS)
    import AppKit
    import SwiftUI

    extension FocusedValues {
        /// Whether the focused window shows a sheet or an alert, for the File menu items that open a panel (pklnx/dokumentum-legacy#368).
        @Entry var windowShowsSheet: Bool?
    }

    /// Whether a library window shows a sheet, an alert or a panel of its own (pklnx/dokumentum-legacy#368): any of them, SwiftUI's or
    /// AppKit's. A files or folder panel that is asked for while the window shows one is lost, and the window's panel
    /// then stays stuck (measured under every sheet and alert of the window, the photo cleanup, the archive import's
    /// sheet, the matching rule, the notes editor and Empty Trash… among them). So File › Import Documents…, Import
    /// Archive… and Export Archive… are off while this is set.
    ///
    /// It counts the window's `willBeginSheet` and `didEndSheet` notifications; SwiftUI's sheets and alerts post them
    /// too. It counts, and does not read `attachedSheet` in the handlers: inside both notifications `attachedSheet` is
    /// still `nil` (measured in the plan review of pklnx/dokumentum-legacy#368). A sheet shown on a sheet belongs to the sheet's window, so it
    /// counts once. A sheet that is held behind another one and withdrawn posts nothing; one that takes another's place
    /// posts the end, then the begin. The count never goes below 0. At rest `attachedSheet` is right, so the count
    /// starts from it when the view joins a window, and starts again from the new window's when it moves.
    @MainActor @Observable final class WindowSheetState {
        /// The window's sheets as counted: begins less ends.
        private(set) var count = 0

        var showsSheet: Bool { count > 0 }

        func sheetBegan() { count += 1 }

        func sheetEnded() { count = max(0, count - 1) }

        /// The view joined `window`, or left its window (`nil`): the count starts from what it shows now.
        func reset(to window: NSWindow?) { count = window?.attachedSheet == nil ? 0 : 1 }
    }

    /// Publishes `WindowSheetState.showsSheet` of the window as `windowShowsSheet` (pklnx/dokumentum-legacy#368). Applied on the library
    /// window's content (`LibraryRootView`); the counting view sits in the background, with no size.
    struct WindowSheetTracking: ViewModifier {
        @State private var state: WindowSheetState

        /// `state` is the window's own; a hosted test passes one to read it.
        init(state: WindowSheetState = WindowSheetState()) {
            _state = State(initialValue: state)
        }

        func body(content: Content) -> some View {
            content
                .background(SheetCounter(state: state).frame(width: 0, height: 0).accessibilityHidden(true))
                .focusedSceneValue(\.windowShowsSheet, state.showsSheet)
        }
    }

    /// The view that watches its window's sheet notifications for `WindowSheetState`.
    private struct SheetCounter: NSViewRepresentable {
        let state: WindowSheetState

        func makeNSView(context: Context) -> SheetCounterView {
            let view = SheetCounterView()
            view.state = state
            return view
        }

        func updateNSView(_ view: SheetCounterView, context: Context) {
            view.state = state
        }
    }

    /// Observes only its own window, and moves its observers when the window changes. The observers are selector-based:
    /// the notification center drops them when the view goes away.
    final class SheetCounterView: NSView {
        weak var state: WindowSheetState?
        private weak var observed: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== observed else { return }
            let center = NotificationCenter.default
            if let observed {
                center.removeObserver(self, name: NSWindow.willBeginSheetNotification, object: observed)
                center.removeObserver(self, name: NSWindow.didEndSheetNotification, object: observed)
            }
            observed = window
            if let window {
                center.addObserver(
                    self, selector: #selector(sheetBegan), name: NSWindow.willBeginSheetNotification, object: window)
                center.addObserver(
                    self, selector: #selector(sheetEnded), name: NSWindow.didEndSheetNotification, object: window)
            }
            state?.reset(to: window)
        }

        @objc private func sheetBegan(_ notification: Notification) {
            state?.sheetBegan()
        }

        @objc private func sheetEnded(_ notification: Notification) {
            state?.sheetEnded()
        }
    }
#endif
