import DokumentumKit
import SwiftUI

/// The Deadlines list's one-line notice (pklnx/dokumentum-legacy#12, part 3; plan §7, Q4): while the list shows open deadlines, reminders are
/// on and the system has not been asked yet, "Allow notifications so this Mac can remind you of these deadlines." with
/// "Allow Notifications". The Mac usually gets its deadlines by sync, so this tap is how it asks. Nothing without the
/// app's reminders (unit tests that build the list alone).
///
/// **Its height is bounded** (pklnx/dokumentum-legacy#434, as the take-over bar's in pklnx/dokumentum-legacy#433): the sentence sits in a bounded scroll view
/// (`BoundedScroll`, limited by `FallbackTakeoverNotice.textHeightLimit` to half the list column, or what leaves the list
/// one row in a short one), so the notice never sets the Mac window's minimum size (with the sentence at its fixed
/// vertical size it asked for 861 pt in English and 996 pt in German) and never covers the list on the iPhone (661 pt of
/// an 874 pt screen at AccessibilityXXXL). At the accessibility sizes the button sits below the sentence, at the notice's
/// foot, so it always shows; at the other sizes it stays beside it on the sentence's first line while the sentence
/// keeps `NoticeRowLayout.minimumSentenceWidth`, and below it otherwise (pklnx/dokumentum-legacy#439).
struct DeadlineReminderNotice: View {
    let model: LibraryModel
    /// The list column's height, measured outside the column's insets.
    var columnHeight: CGFloat = 0
    /// The height the take-over bar takes above the list, 0 without it: the notice shares the column's bound with it
    /// (pklnx/dokumentum-legacy#437).
    var takeoverBarHeight: CGFloat = 0
    @Environment(Reminders.self) private var reminders: Reminders?
    @Environment(FallbackTakeoverModel.self) private var takeover: FallbackTakeoverModel?
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The height of the button.
    @State private var buttonHeight: CGFloat = 0
    /// The height of one line of the notice's text at the current text size, measured.
    @State private var lineHeight: CGFloat = 0
    /// One document row of the list at the current text size: the room the list keeps in a short column.
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 72

    var body: some View {
        if let reminders, model.selection == .upcoming, !model.documents.isEmpty, reminders.offersPermission {
            let stacked = typeSize.isAccessibilitySize
            // The bar's height only counts while the bar shows (its last measure stays when it goes).
            let takeoverShows = takeover?.phase.showsBar ?? false
            NoticeRowLayout(alwaysStacked: stacked) {
                BoundedScroll(
                    maximumHeight: FallbackTakeoverNotice.textHeightLimit(
                        columnHeight: columnHeight, buttonHeight: buttonHeight, lineHeight: lineHeight,
                        rowHeight: rowHeight, otherHeight: takeoverShows ? takeoverBarHeight : 0)
                ) {
                    Text(ReminderSettingsText.notice)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier(AccessibilityID.deadlinesReminderNotice)
                }
                .accessibilityIdentifier(AccessibilityID.deadlinesReminderSentences)
                .background {
                    // One line of the notice's text, to measure its height at the current text size.
                    Text(verbatim: "Ag")
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            lineHeight = $0
                        }
                }
                Button {
                    reminders.allowTapped()
                } label: {
                    Text(ReminderSettingsText.allow)
                }
                // `NoticeRowLayout` proposes the button its ideal width, in full beside the sentence (pklnx/dokumentum-legacy#439: the Mac's
                // push button was given part of a narrow column and cut its label, "Allow Notifica…").
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    buttonHeight = $0
                }
                .accessibilityIdentifier(AccessibilityID.deadlinesReminderAllow)
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.background)
        }
    }
}

/// The notice's row (pklnx/dokumentum-legacy#439): the sentence and the button side by side, the button on the sentence's first line, as long
/// as the sentence keeps `minimumSentenceWidth` after the button has the width its label needs; below that, or when
/// `alwaysStacked` (the accessibility text sizes), the button sits below the sentence, leading-aligned. In the Mac's
/// narrow content column (from 260 pt, about 228 pt inside the notice) a button of 137 pt (English) or 156 pt (German) left the sentence 52 to 76 pt
/// wide: 150 pt high in German, and 358 pt of the Mac window's minimum height in the layout test.
/// The sentence is the first subview, the button the second.
private struct NoticeRowLayout: Layout {
    var alwaysStacked: Bool
    var minimumSentenceWidth: CGFloat = 160
    var spacing: CGFloat = 12
    var stackedSpacing: CGFloat = 8

    private func isBeside(_ width: CGFloat?, _ subviews: Subviews) -> Bool {
        guard !alwaysStacked, let width else { return !alwaysStacked }
        let button = subviews[1].sizeThatFits(.unspecified).width
        return width - spacing - button >= minimumSentenceWidth
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let button = subviews[1].sizeThatFits(.unspecified)
        let width = proposal.width ?? (button.width + spacing + minimumSentenceWidth)
        if isBeside(proposal.width, subviews) {
            let sentence = subviews[0].sizeThatFits(
                ProposedViewSize(width: width - spacing - button.width, height: nil))
            return CGSize(width: width, height: max(sentence.height, button.height))
        }
        let sentence = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        let stackedButton = subviews[1].sizeThatFits(ProposedViewSize(width: min(button.width, width), height: nil))
        return CGSize(width: width, height: sentence.height + stackedSpacing + stackedButton.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let button = subviews[1].sizeThatFits(.unspecified)
        if isBeside(bounds.width, subviews) {
            let width = bounds.width - spacing - button.width
            subviews[0].place(
                at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: width, height: nil))
            subviews[1].place(
                at: CGPoint(x: bounds.minX + width + spacing, y: bounds.minY), anchor: .topLeading,
                proposal: ProposedViewSize(button))
        } else {
            let sentence = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subviews[0].place(
                at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + sentence.height + stackedSpacing), anchor: .topLeading,
                proposal: ProposedViewSize(width: min(button.width, bounds.width), height: nil))
        }
    }
}
