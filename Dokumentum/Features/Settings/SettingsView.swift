import DokumentumKit
import SwiftUI

/// The app's settings (#1, part 3): the Mac's Settings window (⌘,) and, on the iPhone, a sheet from the sidebar's
/// toolbar (`SettingsButton`). Four sections: "Suggestions", "Matching" (pklnx/dokumentum-legacy#10, part 2, `MatchingSettingsSection`),
/// "Reminders" (pklnx/dokumentum-legacy#12, part 3, `ReminderSettingsSection`) and "Spotlight" (pklnx/dokumentum-legacy#13, part 2, `SpotlightSettingsSection`).
/// On the Mac each is a pane of its own behind a toolbar tab, in that order (maintainer decision on PR pklnx/dokumentum-legacy#231: the four
/// sections in one form ran under the Dock of a small display); on the iPhone they are one list, which ends with the
/// "Backup" section with the backup export and import (pklnx/dokumentum-legacy#17, part 2, and pklnx/dokumentum-legacy#268, part 2; `ArchiveExportSettingsSection`;
/// the Mac has both in its File menu).
///
/// Below the switch and its availability note come what suggestions do, the privacy statement and the per-device
/// consequence (`about`): on the Mac in the section's footer, on the iPhone in a row without a background below the
/// section. The note and these texts are primary text in callout medium: secondary text in a grouped form's footer is
/// below 4.5:1 in light mode on the Mac (the same measurement as the sidebar footer, pklnx/dokumentum-legacy#74), and the Mac audit fails
/// smaller text whatever its contrast.
struct SettingsView: View {
    let model: SuggestionSettings
    /// The app's one "Apply Matching Rules" run.
    let matching: MatchingRunModel
    /// The app's reminders; `nil` shows no "Reminders" section (unit tests that build the settings alone).
    var reminders: Reminders?
    /// The app's Spotlight index; `nil` shows no "Spotlight" section (unit tests that build the settings alone).
    var spotlight: Spotlight?
    /// The app's backup export (pklnx/dokumentum-legacy#17, part 2), the iPhone's last section; `nil` shows none (the Mac exports from its
    /// File menu, and unit tests that build the settings alone).
    var archiveExport: ArchiveExportModel?
    /// The backup import (pklnx/dokumentum-legacy#268, part 2): its rows in the "Backup" section, on the iPhone.
    var archiveImport: ArchiveImportModel?

    var body: some View {
        content
            .modifier(MatchingRunConfirmation(model: matching))
            // Read again on each appearance: the observation runs only while the view is shown.
            .task {
                model.refresh()
                // The permission may have changed in the system's settings meanwhile; reading it never asks.
                if let reminders { await reminders.authorization.refresh() }
                if let spotlight { await spotlight.refreshAvailability() }
                await model.observeAvailability()
            }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
            // The standard Settings tabs, one pane per section; the window takes each pane's own height.
            TabView {
                Tab(SuggestionSettingsText.section, systemImage: "sparkles") {
                    pane { suggestionsSection }
                }
                Tab(MatchingRuleText.section, systemImage: "arrow.triangle.branch") {
                    pane { MatchingSettingsSection(model: matching) }
                }
                if let reminders {
                    Tab(ReminderSettingsText.section, systemImage: "bell") {
                        pane { ReminderSettingsSection(reminders: reminders) }
                    }
                }
                if let spotlight {
                    Tab(SpotlightSettingsText.section, systemImage: "magnifyingglass") {
                        pane { SpotlightSettingsSection(spotlight: spotlight) }
                    }
                }
            }
        #else
            Form {
                suggestionsSection
                MatchingSettingsSection(model: matching)
                if let reminders {
                    ReminderSettingsSection(reminders: reminders)
                }
                if let spotlight {
                    SpotlightSettingsSection(spotlight: spotlight)
                }
                if let archiveExport {
                    ArchiveExportSettingsSection(model: archiveExport, importModel: archiveImport)
                }
            }
            .formStyle(.grouped)
            .accessibilityIdentifier(AccessibilityID.settings)
        #endif
    }

    #if os(macOS)
        /// One Mac pane: a grouped form as wide as the window before the tabs, as tall as its section.
        private func pane(@ViewBuilder _ section: () -> some View) -> some View {
            Form {
                section()
            }
            .formStyle(.grouped)
            // A pane is as tall as its section and never scrolls: the window takes its height. A scroller left over
            // from the switch of panes would lie over the footnotes.
            .scrollDisabled(true)
            .scrollIndicators(.never)
            .frame(width: 480)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(AccessibilityID.settings)
        }
    #endif

    @ViewBuilder
    private var suggestionsSection: some View {
        Section {
            Toggle(isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) })) {
                Text(SuggestionSettingsText.toggle)
            }
            .disabled(!model.canChangeSwitch)
            .accessibilityIdentifier(AccessibilityID.settingsSuggestionsSwitch)
            if let note = SuggestionSettingsText.availabilityNote(model.availability) {
                // The symbol is decoration, hidden from VoiceOver; the identifier is on the text alone, like
                // `PlaceholderView`: as one combined element with the hourglass, the Mac audit failed the note in
                // light at a measured 14.13:1.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: SuggestionSettingsText.availabilitySymbol(model.availability))
                        .accessibilityHidden(true)
                    Text(note)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(AccessibilityID.settingsSuggestionsAvailability)
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
            }
        } header: {
            Text(SuggestionSettingsText.section)
        } footer: {
            #if os(macOS)
                about
            #endif
        }
        #if os(iOS)
            // On the iPhone the same texts are a row without a background, below the section: in the section's
            // footer the audit reported "Dynamic Type font sizes are partially unsupported" on them (pklnx/dokumentum-legacy#139), while
            // the availability note, a row in the same font, passes.
            Section {
                about
                    .listRowBackground(Color.clear)
            }
        #endif
    }

    /// What suggestions do, the privacy statement (P6) and the per-device consequence (N8).
    private var about: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SuggestionSettingsText.explanation)
            Text(SuggestionSettingsText.privacy)
                .accessibilityIdentifier(AccessibilityID.settingsSuggestionsPrivacy)
            Text(SuggestionSettingsText.perDevice)
        }
        // Callout, not footnote: the Mac audit reported "Contrast failed" on the footnote at 14.94:1
        // (measured from its pixels), and passes the callout medium of the note above.
        .font(.callout.weight(.medium))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if os(iOS)
    /// The sidebar's toolbar button that opens the settings in a sheet (iPhone). Nothing without the app's settings
    /// model (unit tests that build the sidebar alone).
    struct SettingsButton: View {
        @Environment(SuggestionSettings.self) private var model: SuggestionSettings?
        @Environment(MatchingRunModel.self) private var matching: MatchingRunModel?
        @Environment(Reminders.self) private var reminders: Reminders?
        @Environment(Spotlight.self) private var spotlight: Spotlight?
        @Environment(ArchiveExportModel.self) private var archiveExport: ArchiveExportModel?
        @Environment(ArchiveImportModel.self) private var archiveImport: ArchiveImportModel?
        @State private var isPresented = false

        var body: some View {
            if let model, let matching {
                Button {
                    isPresented = true
                } label: {
                    Label {
                        Text("Settings")
                    } icon: {
                        Image(systemName: "gear")
                    }
                }
                .accessibilityIdentifier(AccessibilityID.settingsOpen)
                .sheet(
                    isPresented: $isPresented, onDismiss: { archiveImport?.settingsClosed() },
                    content: {
                        NavigationStack {
                            SettingsView(
                                model: model, matching: matching, reminders: reminders, spotlight: spotlight,
                                archiveExport: archiveExport, archiveImport: archiveImport
                            )
                            .navigationTitle(Text("Settings"))
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { isPresented = false }
                                        .accessibilityIdentifier(AccessibilityID.settingsDone)
                                }
                            }
                        }
                    })
            }
        }
    }
#endif
