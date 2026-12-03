import DokumentumCore
import SwiftUI

/// The refused-store screen (pklnx/dokumentum-legacy#54, item 1, PR B): shown in place of the library when the launch was refused, on the
/// iPhone and in the Mac's library and Settings windows. A symbol, a title, a body and, for an unreadable archive, a
/// button. No sidebar, no import, no toolbar. The texts keep the primary colour. The content scrolls, so that no text
/// is cut at the largest Dynamic Type sizes and the button stays reachable; a short content stays centred.
struct StoreRefusedView: View {
    let model: StoreRefusedModel

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var content: some View {
        VStack(spacing: 16) {
            Image(systemName: model.phase == .readyToClose ? "checkmark.circle" : "exclamationmark.triangle")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(model.phase == .readyToClose ? StoreRefusedText.readyTitle : StoreRefusedText.title(model.reason))
                .font(.title2.bold())
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(AccessibilityID.storeRefusedTitle)
            Text(model.phase == .readyToClose ? StoreRefusedText.readyBody : StoreRefusedText.body(model.reason))
                .foregroundStyle(.primary)
                .accessibilityIdentifier(AccessibilityID.storeRefusedBody)
            controls
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(24)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var controls: some View {
        switch model.phase {
        case .readyToClose:
            Button {
                model.close()
            } label: {
                Text(StoreRefusedText.close)
            }
            .buttonStyle(.borderedProminent)
            // White sits on the colour here, so the accent's fill role (#2, P4), not the tint (#9791f1 in dark: 2.75:1; pklnx/dokumentum-legacy#458).
            .tint(Color(.accentFill))
            .accessibilityIdentifier(AccessibilityID.storeRefusedClose)
        case .refused:
            if model.canTryAgain {
                if model.didRetryUnchanged {
                    Text(StoreRefusedText.stillUnreadable)
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier(AccessibilityID.storeRefusedStillUnreadable)
                }
                Button {
                    model.tryAgain()
                } label: {
                    Text(StoreRefusedText.tryAgain)
                }
                .buttonStyle(.borderedProminent)
                // White sits on the colour here, so the accent's fill role (#2, P4), not the tint (#9791f1 in dark: 2.75:1; pklnx/dokumentum-legacy#458).
                .tint(Color(.accentFill))
                .accessibilityIdentifier(AccessibilityID.storeRefusedTryAgain)
            }
        }
    }
}
