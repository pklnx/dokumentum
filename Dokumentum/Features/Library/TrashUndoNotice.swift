import DokumentumCore
import DokumentumKit
import SwiftUI

// The undo notice after a move to the trash (pklnx/dokumentum-legacy#16, part 2; plan §3; maintainer decisions Q3–Q5; plan review N5): a bar at
// the bottom of the list column with "“<title>” moved to the Trash", Undo and a close button, on the iPhone and the Mac.
// `LibraryTrash` holds the notice and its timer; this file has the value, the timing and the view.

extension AccessibilityID {
    /// The undo notice, its Undo and its close button.
    static let undoNotice = "trash.undoNotice"
    static let undoNoticeUndo = "trash.undoNotice.undo"
    static let undoNoticeClose = "trash.undoNotice.close"
    /// The number of days left in a trashed document's bar: its value is the number, so tests read no localized text.
    static let detailTrashedDaysLeft = "documentDetail.trashed.daysLeft"
}

/// One notice: the latest move to the trash of this window (Q4). A new move replaces it, with a new `id`.
struct TrashUndoNotice: Identifiable, Equatable {
    /// Per move: a second move of the same document after an Undo is a new notice, with a new timer.
    let id: UUID
    /// The document Undo restores.
    let instanceID: UUID
    /// The title the notice names, or "Untitled document".
    let title: String
    /// Whether the move closed the open document's detail: on the iPhone the stack pops back to the list, and the
    /// announcement waits for that (N5).
    let closedDetail: Bool

    /// "“Electricity bill” moved to the Trash".
    var message: String { String(localized: "“\(title)” moved to the Trash") }

    /// What VoiceOver hears when the notice appears.
    var announcement: String { String(localized: "“\(title)” moved to the Trash. Undo is available.") }
}

/// What keeps the notice's timer from running. Any one of them holds it; when the last one ends, a full period starts
/// again, so a user who tabbed to the notice and away still has the whole time to come back.
enum TrashUndoNoticeHold: Hashable {
    /// The notice's Undo or close button has the keyboard focus (Tab, Full Keyboard Access; N5).
    case focus
    /// The pointer is over the notice (N5).
    case hover
    /// VoiceOver or Switch Control runs: the notice stays until closed (Q3, WCAG 2.2.1).
    case assistiveTechnology
}

/// How long the notice shows, what it sleeps with, and how it is announced. Injected, so no test waits for real time.
struct TrashUndoNoticeTiming {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    /// The notice's time (Q3).
    static let standardDuration: Duration = .seconds(8)
    /// How long the announcement waits for the iPhone's pop from the detail back to the list: UIKit's pop takes about
    /// 0.35 s, and an announcement posted during it is cut off by the screen change that follows (N5).
    static let popDuration: Duration = .milliseconds(700)

    /// The time the notice shows before it ends by itself; `nil`: it stays until closed.
    var duration: Duration?
    /// What the timer sleeps with.
    var sleep: Sleep
    /// What the announcement waits with before it is posted after a pop (iPhone only).
    var afterPop: @Sendable () async throws -> Void
    /// Posts the announcement to VoiceOver.
    var announce: @MainActor (String) -> Void

    /// This launch's timing: 8 seconds. A unit test run gets no timer, and a `-UITest*` launch keeps the notice until
    /// it is closed unless `-UITestUndoNoticeSeconds <n>` sets a time (Debug builds), so the smoke never races a timer.
    static func launch(
        arguments: [String] = ProcessInfo.processInfo.arguments, isRunningTests: Bool = TestEnvironment.isRunningTests
    ) -> TrashUndoNoticeTiming {
        TrashUndoNoticeTiming(
            duration: launchDuration(arguments: arguments, isRunningTests: isRunningTests),
            sleep: { try await Task.sleep(for: $0) },
            afterPop: {
                #if os(iOS)
                    try await Task.sleep(for: popDuration)
                #endif
            },
            announce: { AccessibilityNotification.Announcement($0).post() })
    }

    static func launchDuration(arguments: [String], isRunningTests: Bool) -> Duration? {
        #if DEBUG
            if let seconds = UITestUndoNoticeSeconds.seconds(arguments: arguments) { return .seconds(seconds) }
            if UITestUndoNoticeSeconds.isUITestLaunch(arguments: arguments) { return nil }
        #endif
        return isRunningTests ? nil : standardDuration
    }
}

/// How the notice appears: sliding up from the bottom, or with Reduce Motion only fading in (N5).
enum TrashUndoNoticeMotion: Equatable {
    case slide
    case fade

    init(reduceMotion: Bool) {
        self = reduceMotion ? .fade : .slide
    }

    var transition: AnyTransition {
        switch self {
        case .slide: .move(edge: .bottom).combined(with: .opacity)
        case .fade: .opacity
        }
    }

    var animation: Animation {
        switch self {
        case .slide: .snappy(duration: 0.25)
        case .fade: .easeInOut(duration: 0.2)
        }
    }
}

/// The list column's bottom inset: the notice while there is one. Always present, so it tells the trash whether
/// VoiceOver or Switch Control runs before a notice appears. (`LibraryTrash` ends the notice when the sidebar's
/// selection changes.)
struct TrashUndoNoticeInset: View {
    @Environment(LibraryTrash.self) private var trash: LibraryTrash?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let trash {
            let motion = TrashUndoNoticeMotion(reduceMotion: reduceMotion)
            VStack(spacing: 0) {
                if let notice = trash.undoNotice {
                    TrashUndoNoticeBar(trash: trash, notice: notice)
                        .transition(motion.transition)
                }
            }
            .animation(motion.animation, value: trash.undoNotice?.id)
            .onChange(of: voiceOver || switchControl, initial: true) { _, running in
                trash.setUndoNoticeHold(.assistiveTechnology, running)
            }
        }
    }
}

/// The bar: the message, Undo and the close button. Its timer pauses while it has the focus or the pointer is over it,
/// and Esc closes it (the Mac's exit command; on the iPhone a hardware keyboard's Esc through the close button).
struct TrashUndoNoticeBar: View {
    let trash: LibraryTrash
    let notice: TrashUndoNotice

    private enum Field: Hashable {
        case undo
        case close
    }

    @FocusState private var focus: Field?

    var body: some View {
        // The buttons beside the message while it fits on one line; under it in a narrow column (the Mac's list
        // column at its minimum width cut the title off).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                message
                buttons
            }
            VStack(alignment: .leading, spacing: 6) {
                message
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    buttons
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.background)
        .overlay(alignment: .top) { Divider() }
        .onHover { trash.setUndoNoticeHold(.hover, $0) }
        .onChange(of: focus != nil) { _, focused in trash.setUndoNoticeHold(.focus, focused) }
        #if os(macOS)
            .onExitCommand { trash.closeUndoNotice() }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.undoNotice)
    }

    private var message: some View {
        Label {
            Text(verbatim: notice.message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "trash")
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var buttons: some View {
        Button("Undo") { trash.undo() }
            .focused($focus, equals: .undo)
            .accessibilityIdentifier(AccessibilityID.undoNoticeUndo)
        Button {
            trash.closeUndoNotice()
        } label: {
            Label("Close", systemImage: "xmark")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .focused($focus, equals: .close)
        #if os(iOS)
            .keyboardShortcut(.cancelAction)
        #endif
        .accessibilityIdentifier(AccessibilityID.undoNoticeClose)
    }
}
