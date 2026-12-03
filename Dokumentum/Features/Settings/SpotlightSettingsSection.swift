import SwiftUI

/// The settings' "Spotlight" section (pklnx/dokumentum-legacy#13, part 2; plan §2; maintainer decisions Q1, Q2), after "Reminders": this
/// device's "Show Documents in Spotlight" (on by default, never synced), a note under the disabled switch on a device
/// that cannot index, and the footnote: what Spotlight finds, that the index stays on this device, and that turning it
/// off removes the documents. As the other sections: the footnote in the footer on the Mac and in a row without a
/// background on the iPhone, primary text in callout medium.
struct SpotlightSettingsSection: View {
    let spotlight: Spotlight

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { spotlight.isEnabled }, set: { spotlight.setEnabled($0) })) {
                Text(SpotlightSettingsText.toggle)
            }
            .disabled(!spotlight.isAvailable)
            .accessibilityIdentifier(AccessibilityID.settingsSpotlightSwitch)
            if !spotlight.isAvailable {
                // Built as the "Suggestions" availability note: a decorative symbol, the identifier on the text alone.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .accessibilityHidden(true)
                    Text(SpotlightSettingsText.unavailable)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(AccessibilityID.settingsSpotlightUnavailable)
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
            }
        } header: {
            Text(SpotlightSettingsText.section)
        } footer: {
            #if os(macOS)
                about
            #endif
        }
        #if os(iOS)
            Section {
                about
                    .listRowBackground(Color.clear)
            }
        #endif
    }

    private var about: some View {
        Text(SpotlightSettingsText.footnote)
            .accessibilityIdentifier(AccessibilityID.settingsSpotlightFootnote)
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
