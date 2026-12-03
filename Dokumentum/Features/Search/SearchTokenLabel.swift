import DokumentumKit
import SwiftUI

/// A chip of the search field and its suggestion (pklnx/dokumentum-legacy#7, part 3, P3): "Tag: Steuer › 2024", "Correspondent: Finanzamt",
/// "Type: Bescheid", "Inbox", "Favorites" (pklnx/dokumentum-legacy#14, part 3). VoiceOver reads the title; the symbol is decoration.
struct SearchTokenLabel: View {
    let token: SearchToken
    /// The tag's display path, the correspondent's or type's name; unused for the Inbox and the Favorites.
    let name: String

    var body: some View {
        label
            .accessibilityIdentifier(AccessibilityID.searchToken(token))
    }

    @ViewBuilder
    private var label: some View {
        switch token {
        case .tag: Label("Tag: \(name)", systemImage: "tag")
        case .correspondent: Label("Correspondent: \(name)", systemImage: "person")
        case .documentType: Label("Type: \(name)", systemImage: "doc.text")
        case .inbox: Label("Inbox", systemImage: "tray")
        case .favorites: Label("Favorites", systemImage: "star")
        }
    }
}
