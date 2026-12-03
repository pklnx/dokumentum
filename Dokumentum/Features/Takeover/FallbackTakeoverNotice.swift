import DokumentumCore
import SwiftUI

/// The take-over bar at the top of the document list (pklnx/dokumentum-legacy#54 item 11, part 2; plan §3), in every library window and for
/// every sidebar selection, styled like the Deadlines' reminder notice. The app's one `FallbackTakeoverModel` drives it,
/// so a take-over started in one Mac window shows its progress in all. Nothing without the model (every launch that is
/// not eligible, and unit tests that build the list alone) and while the model shows nothing.
///
/// **Its height is bounded** (review B1 and B2 of pklnx/dokumentum-legacy#433 and their delta reviews). The phase's button sits at the
/// bar's foot and always shows; everything else scrolls above it in one scroll view: in an offer with "Take Over" off,
/// first the reason (never cut: it wraps in full, and scrolls with the rest if the room is short), then a divider, then
/// the notice and the second line. The scroll view's height (`textHeightLimit`), with the column measured outside
/// every inset, so the bar's own inset does not shrink it:
/// - **a tall column** (half the column leaves room for one line of the first sentence): the whole bar stays within
///   half the column;
/// - **a short column** (the iPhone in landscape, review B's delta 2, D2): the bar may take more than half, as long as
///   the list keeps one document row at the current text size (`rowHeight`);
/// - **if even that leaves no room for one line** (AccessibilityXXXL in landscape): the words come first, one full line
///   of the first sentence and the button, and the list scrolls in what is left.
///
/// So on the Mac the bar never sets the window's minimum size (with fixed-size texts it asked for about 2,700 pt in
/// English and 3,350 pt in German), and on the iPhone, at every text size and in both orientations, the button shows
/// with at least one full line of the first sentence.
struct FallbackTakeoverNotice: View {
    /// The list column's height, measured outside the column's insets.
    var columnHeight: CGFloat
    /// Told the bar's height each time it changes while the bar shows (pklnx/dokumentum-legacy#437). Nothing is reported when the bar goes: the
    /// last value stays, and the Deadlines notice, which shares the column with the bar, counts it only while the bar shows.
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @Environment(FallbackTakeoverModel.self) private var model: FallbackTakeoverModel?
    /// The height of the button at the bar's foot.
    @State private var buttonHeight: CGFloat = 0
    /// The height of one line of the bar's text at the current text size, measured.
    @State private var lineHeight: CGFloat = 0
    /// One document row of the list at the current text size: the room the list keeps in a short column. 72 pt is a
    /// row at the default size on the iPhone (thumbnail, title and date line); it grows with the body text style,
    /// as the row's text does (about 225 pt at AccessibilityXXXL).
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 72

    /// The share of the list column the whole bar takes at most in a tall column.
    static let barShare: CGFloat = 0.5
    /// The scroll view's limit while the column's height is not known yet.
    static let unmeasuredTextHeight: CGFloat = 60
    /// The bar's vertical padding and the spacing between the scroll view and the button.
    static let verticalChrome: CGFloat = 8 + 8 + 8

    /// The most the scroll view takes (see the type's comment): `barShare` of the column less the button and the
    /// padding when that holds one line; otherwise what leaves the list one row, but never less than one line;
    /// `unmeasuredTextHeight` before the column is measured. `otherHeight` is what another notice above the list already
    /// takes (pklnx/dokumentum-legacy#437: the Deadlines notice gets the take-over bar's height): the two share the one bound, so it comes off
    /// both the half and the room for the row, and the floor of one line keeps the button reachable.
    static func textHeightLimit(
        columnHeight: CGFloat, buttonHeight: CGFloat, lineHeight: CGFloat, rowHeight: CGFloat, otherHeight: CGFloat = 0
    ) -> CGFloat {
        guard columnHeight > 0 else { return unmeasuredTextHeight }
        let half = columnHeight * barShare - otherHeight - buttonHeight - verticalChrome
        if half >= lineHeight { return half }
        return max(lineHeight, columnHeight - otherHeight - rowHeight - buttonHeight - verticalChrome)
    }

    var body: some View {
        if let model, model.phase.showsBar {
            VStack(alignment: .leading, spacing: 8) {
                BoundedScroll(
                    maximumHeight: Self.textHeightLimit(
                        columnHeight: columnHeight, buttonHeight: buttonHeight, lineHeight: lineHeight,
                        rowHeight: rowHeight)
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        sentences(model)
                    }
                }
                .background {
                    // One line of the bar's text, to measure its height at the current text size.
                    Text(verbatim: "Ag")
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            lineHeight = $0
                        }
                }
                .accessibilityIdentifier(AccessibilityID.fallbackTakeoverSentences)
                #if DEBUG
                    // The column, one row and one line as the bar measured them, for the UI tests' bounds (review A,
                    // delta 2, N1; review B, delta 2, D2).
                    .accessibilityValue(
                        Text(
                            verbatim:
                                "column \(Int(columnHeight.rounded())) row \(Int(rowHeight.rounded())) line \(Int(lineHeight.rounded()))"
                        ))
                #endif
                button(model)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        buttonHeight = $0
                    }
            }
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.background)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                onHeightChange($0)
            }
        }
    }

    @ViewBuilder
    private func sentences(_ model: FallbackTakeoverModel) -> some View {
        switch model.phase {
        case .offer(let offer):
            // The reason first, so it is in view as the bar appears, then a divider, so it does not read as one
            // sentence with the notice when the room is short (review A, delta 2, N2).
            if let reason = FallbackTakeoverText.availability(model.availability) {
                line(reason, id: AccessibilityID.fallbackTakeoverAvailability)
                Divider()
            }
            line(FallbackTakeoverText.notice(offer.count), id: AccessibilityID.fallbackTakeoverNotice)
            line(FallbackTakeoverText.about(syncs: model.syncs))
        case .preparing, .running:
            let progress: ArchiveImportProgress? =
                if case .running(let progress) = model.phase { progress } else { nil }
            line(FallbackTakeoverText.progress(progress), id: AccessibilityID.fallbackTakeoverProgress)
            if let progress, progress.total > 0 {
                // The line says the same; the bar is for the eye.
                ProgressView(value: Double(progress.done), total: Double(progress.total))
                    .accessibilityHidden(true)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .accessibilityHidden(true)
            }
        case .ended(let result):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(FallbackTakeoverText.result(result).enumerated()), id: \.offset) { _, sentence in
                    Text(sentence)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(AccessibilityID.fallbackTakeoverResult)
        case .inspecting, .hidden:
            EmptyView()
        }
    }

    /// The phase's one button, below the sentences, so it stays on the screen however far they scroll.
    @ViewBuilder
    private func button(_ model: FallbackTakeoverModel) -> some View {
        switch model.phase {
        case .offer:
            Button {
                model.takeOver()
            } label: {
                Text(FallbackTakeoverText.takeOver)
            }
            .buttonStyle(.borderedProminent)
            // White sits on the colour here, so the accent's fill role (#2, P4), not the tint (#9791f1 in dark: 2.75:1; pklnx/dokumentum-legacy#458).
            .tint(Color(.accentFill))
            .modifier(BarButtonSize())
            .disabled(model.availability != .on)
            .accessibilityIdentifier(AccessibilityID.fallbackTakeoverTakeOver)
        case .preparing, .running:
            Button {
                model.cancel()
            } label: {
                Text(FallbackTakeoverText.cancel)
            }
            .buttonStyle(.bordered)
            .modifier(BarButtonSize())
            .accessibilityIdentifier(AccessibilityID.fallbackTakeoverCancel)
        case .ended:
            Button {
                model.acknowledge()
            } label: {
                Text(FallbackTakeoverText.ok)
            }
            .buttonStyle(.bordered)
            .modifier(BarButtonSize())
            .accessibilityIdentifier(AccessibilityID.fallbackTakeoverOK)
        case .inspecting, .hidden:
            EmptyView()
        }
    }

    /// One sentence of the bar; the identifier on the text, before the frame, so the element is the text alone. No
    /// fixed size: it wraps to the bar's width and is as tall as it needs, and a size question at a narrow width
    /// cannot make it ask for more.
    @ViewBuilder
    private func line(_ resource: LocalizedStringResource, id: String? = nil) -> some View {
        let text = Text(resource).foregroundStyle(.primary)
        if let id {
            text.accessibilityIdentifier(id).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            text.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A vertical scroll view as tall as its content, up to `maximumHeight`; beyond it, the content scrolls. Its height is
/// set from the content's measured height, never from a size the content reports for another width, so it never asks
/// its window for more than `maximumHeight`.
struct BoundedScroll<Content: View>: View {
    let maximumHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView(.vertical) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    contentHeight = $0
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        // No soft edge: it faded the bar's last line (1.78:1 measured on the iPhone, against the line's 21:1).
        .scrollEdgeEffectHidden(true, for: .all)
        .frame(height: min(contentHeight, maximumHeight))
    }
}

/// The bar's buttons: on the iPhone large enough for a 44 pt hit area (the audit's "Hit area is too small" on the plain
/// buttons); the Mac keeps the regular size.
private struct BarButtonSize: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
            content.controlSize(.large)
        #else
            content
        #endif
    }
}

extension FallbackTakeoverModel.Phase {
    /// Whether the bar is on screen.
    var showsBar: Bool {
        switch self {
        case .inspecting, .hidden: false
        case .offer, .preparing, .running, .ended: true
        }
    }
}
