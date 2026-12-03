import Foundation

/// The texts of the "Spotlight" settings (pklnx/dokumentum-legacy#13, part 2; maintainer decisions Q1, Q2).
enum SpotlightSettingsText {
    static let section: LocalizedStringResource = LocalizedStringResource(
        "Spotlight", comment: "Settings: the section of the system's search (Spotlight).")
    static let toggle: LocalizedStringResource = LocalizedStringResource(
        "Show Documents in Spotlight",
        comment: "Settings: the switch that gives this device's documents to Spotlight or removes them.")
    static let unavailable: LocalizedStringResource = LocalizedStringResource(
        "Spotlight is not available on this device.",
        comment: "Settings: under the disabled Spotlight switch, on a device that cannot index.")
    /// What Spotlight finds, that the index stays on the device, and what turning it off does (Q1, Q2). It names the
    /// notes (pklnx/dokumentum-legacy#14, part 2) and the archive serial number (part 3), so someone who keeps private details in notes learns
    /// before turning Spotlight on that a note's words make the document findable.
    static let footnote: LocalizedStringResource = LocalizedStringResource(
        "Spotlight on this device finds your documents by title, correspondent, document type, tags, notes, archive serial number and their text. The index stays on this device and is not synced. Turning this off removes your documents from Spotlight.",
        comment: "Settings: what the Spotlight switch does (maintainer decisions Q1 and Q2).")
}
