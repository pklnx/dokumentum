import Foundation
import Testing

@testable import Dokumentum

/// The bound the take-over bar and the Deadlines notice share (pklnx/dokumentum-legacy#437), from the figures measured on the iPhone 18 Pro simulator in
/// portrait at AccessibilityXXXL: column 517 pt, one line 61 pt, one row 203 pt, the notice's stacked button 121 pt and
/// the take-over bar 258.3 pt high.
struct NoticeHeightLimitTests {
    private func limit(other: CGFloat = 0, button: CGFloat = 121) -> CGFloat {
        FallbackTakeoverNotice.textHeightLimit(
            columnHeight: 517, buttonHeight: button, lineHeight: 61, rowHeight: 203, otherHeight: other)
    }

    /// Alone the notice may take half the column; with the bar above it the bar's height comes off, and what is left
    /// holds no line, so the sentence keeps one line (its button stays reachable). Counter-proof: ignore `otherHeight`
    /// → the second expectation gets 113.5.
    @Test func theBarsHeightComesOffTheNoticesLimit() {
        #expect(abs(limit() - 113.5) < 0.01)
        #expect(limit(other: 258.3) == 61)
    }

    /// Where the bar leaves room for more than a line, the notice gets exactly that, so the two together stay within
    /// half the column.
    @Test func theTwoStayWithinHalfTheColumnWhereTheyFit() {
        let other: CGFloat = 40
        let notice = limit(other: other, button: 20) + 20 + FallbackTakeoverNotice.verticalChrome
        #expect(abs(other + notice - 258.5) < 0.01)
    }
}
