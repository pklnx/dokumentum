#if os(macOS)
    import AppKit
    import DokumentumCore
    import DokumentumKit
    import DokumentumTestSupport
    import Foundation
    import SwiftData
    import SwiftUI
    import Testing

    @testable import Dokumentum

    /// The Deadlines notice never sets the Mac library window's minimum size (pklnx/dokumentum-legacy#434, as pklnx/dokumentum-legacy#433 B1 for the take-over bar).
    /// The Deadlines list hosted in the content column of a `NavigationSplitView` in a 1100 × 720 window, as in the
    /// library window and `FallbackTakeoverNoticeLayoutTests`, with the notice shown ("Allow Notifications" is on offer),
    /// in German and English. The notice's text is a single sentence beside its button, so it is measured here rather
    /// than assumed: a vertically fixed-size text in the top inset can ask AppKit for far more than the window has.
    @MainActor @Suite(.serialized)
    struct DeadlineReminderNoticeLayoutTests {
        /// A library with one open deadline, so the Deadlines list is not empty and shows the notice.
        @MainActor
        private final class DeadlineSource: LibrarySource {
            let changes = AsyncStream<Void> { _ in }
            func snapshot() -> LibrarySnapshot {
                let day = DeadlineDay(year: 2026, month: 12, day: 24)!
                let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
                let document = LibraryDocument(
                    instanceID: UUID(), title: "Water bill", documentDate: date, createdAt: date, isInbox: false,
                    deadline: DocumentDeadline(day: day))
                return LibrarySnapshot(documents: [document], tags: [])
            }
            nonisolated func loadPDF(instanceID: UUID) async -> PDFLoadState { .noDocument }
        }

        /// The most the notice may add to the window's minimum height: its sentence as tall as it is at the column's
        /// width (measured with the fix: 126 pt in German, less in English) plus the padding. Before the fix the
        /// minimum rose by 986 pt (German) and 851 pt (English).
        static let bound: CGFloat = 200
        static let size = NSSize(width: 1100, height: 720)

        /// Reminders on, the system not asked yet: the state in which the list offers "Allow Notifications".
        private func reminders(suite: String) throws -> Reminders {
            let environment = ReminderEnvironment(
                choice: .inMemory, center: InMemoryNotificationCenter(status: .notDetermined), settingsSuite: suite,
                scheduledSet: InMemoryScheduledSet())
            return Reminders(environment: environment, container: try makeInMemoryContainer(), storeChanges: nil)
        }

        /// The window's minimum content height and its content height once laid out; with the notice shown, or
        /// without it (no `Reminders` in the environment).
        private func measure(withNotice: Bool, language: String, suite: String) async throws -> (
            minimum: CGFloat, height: CGFloat
        ) {
            let library = LibraryModel(source: DeadlineSource())
            library.reload()
            library.selection = .upcoming
            let reminders: Reminders? = withNotice ? try reminders(suite: suite) : nil
            if let reminders { try #require(reminders.offersPermission) }
            try #require(!library.documents.isEmpty, "the Deadlines list has its document")
            let view = NavigationSplitView {
                Text(verbatim: "Sidebar")
            } content: {
                DocumentListView(model: library)
            } detail: {
                Text(verbatim: "Detail")
            }
            .environment(reminders)
            .environment(\.locale, Locale(identifier: language))
            let screen = try #require(NSScreen.screens.first, "the test host has a screen")
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view)
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.minY + 40))
            window.orderFrontRegardless()
            defer { window.close() }
            try await TestSupport.waitUntil("the window got no minimum size") {
                window.layoutIfNeeded()
                return window.contentMinSize.height > 0
            }
            window.layoutIfNeeded()
            return (window.contentMinSize.height, window.contentLayoutRect.height)
        }

        /// With the notice shown, in German and English, the window's minimum content height stays within `bound` of
        /// the window without it, and the window keeps the height it has without it.
        @Test(arguments: ["de", "en"])
        func theNoticeNeverRaisesTheWindowsMinimumHeight(language: String) async throws {
            let suite = TestDefaultsSuite(topic: "DeadlineNoticeLayout")
            defer { suite.remove() }
            let without = try await measure(withNotice: false, language: language, suite: suite.name)
            let with = try await measure(withNotice: true, language: language, suite: suite.name)
            #expect(
                with.minimum <= without.minimum + Self.bound,
                "\(language): minimum \(with.minimum) pt, without the notice \(without.minimum) pt")
            #expect(
                with.height == without.height,
                "\(language): the window's content is \(with.height) pt high, \(without.height) without the notice")
        }
    }
#endif
