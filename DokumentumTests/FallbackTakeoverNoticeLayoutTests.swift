#if os(macOS)
    import AppKit
    import DokumentumCore
    import DokumentumKit
    import DokumentumTestSupport
    import Foundation
    import SwiftUI
    import Testing

    @testable import Dokumentum

    /// The take-over bar never sets the Mac library window's minimum size (review B1 of pklnx/dokumentum-legacy#433). The list hosted in the
    /// content column of a `NavigationSplitView` in a 1100 × 720 window, as in the library window and
    /// `DocumentListViewTests`, with the bar's offer (all three lines) and its longest result, in German and English.
    /// With the bar's texts at their fixed vertical size, AppKit's question for the minimum size measured them at a
    /// width near zero and the window's `contentMinSize` rose to 2,703 pt (English) and 3,348 pt (German), so the
    /// window grew past the screen.
    @MainActor @Suite(.serialized)
    struct FallbackTakeoverNoticeLayoutTests {
        /// An empty library.
        @MainActor
        private final class EmptySource: LibrarySource {
            let changes = AsyncStream<Void> { _ in }
            func snapshot() -> LibrarySnapshot { LibrarySnapshot(documents: [], tags: []) }
            nonisolated func loadPDF(instanceID: UUID) async -> PDFLoadState { .noDocument }
        }

        /// The most the bar may add to the window's minimum height: its sentences as tall as they are at the column's
        /// width (at most `textShare` of the column), plus the button and the padding.
        static let bound: CGFloat = 300
        static let size = NSSize(width: 1100, height: 720)

        /// A model whose offer is on a syncing archive without an account (three lines), or whose run ended with every
        /// result line (failed with one taken over, one in the Trash, one fork, two not taken over).
        private func model(ended: Bool) async -> FallbackTakeoverModel {
            var report = FallbackTakeoverReport()
            report.end = .failed(code: "x")
            (report.imported, report.inTrash, report.forked, report.notTakenOver) = (1, 1, 1, 2)
            let result = report
            let model = FallbackTakeoverModel(
                inspect: {
                    FallbackTakeoverModel.Found(offered: 7, inTrash: 1, recordStatus: .valid) { _, _ in result }
                },
                inputs: FallbackTakeoverModel.Inputs(
                    syncs: true, syncOff: { ended ? nil : .noAccount }, gate: { .open }),
                allowsRelease: false)
            model.start()
            await model.task?.value
            if ended {
                model.takeOver()
                await model.task?.value
            }
            return model
        }

        /// The window's minimum content height and its content height once laid out.
        private func measure(_ takeover: FallbackTakeoverModel?, language: String) async throws -> (
            minimum: CGFloat, height: CGFloat
        ) {
            let library = LibraryModel(source: EmptySource())
            let view = NavigationSplitView {
                Text(verbatim: "Sidebar")
            } content: {
                DocumentListView(model: library)
            } detail: {
                Text(verbatim: "Detail")
            }
            .environment(takeover)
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
            // The hosting view sets the window's minimum size during layout; it is not zero once that ran.
            try await TestSupport.waitUntil("the window got no minimum size") {
                window.layoutIfNeeded()
                return window.contentMinSize.height > 0
            }
            window.layoutIfNeeded()
            return (window.contentMinSize.height, window.contentLayoutRect.height)
        }

        /// B1. With the bar's offer or its longest result, in German and English, the window's minimum content height
        /// stays within `bound` of the window without the bar, and the window keeps the height it has without the bar.
        /// Counter-proof: the bar's texts at their fixed vertical size, without the bounded scroll view → about 2,700
        /// and 3,350 pt.
        @Test(arguments: ["de", "en"])
        func theBarNeverRaisesTheWindowsMinimumHeight(language: String) async throws {
            let without = try await measure(nil, language: language)
            for ended in [false, true] {
                let with = try await measure(await model(ended: ended), language: language)
                let phase = ended ? "result" : "offer"
                #expect(
                    with.minimum <= without.minimum + Self.bound,
                    "\(language), \(phase): minimum \(with.minimum) pt, without the bar \(without.minimum) pt")
                #expect(
                    with.height == without.height,
                    "\(language), \(phase): the window's content is \(with.height) pt high, \(without.height) without the bar"
                )
            }
        }
    }
#endif
