import DokumentumCore
import DokumentumKit
import SwiftUI

/// The sidebar (PQ2): Library (Inbox, All Documents, Favorites (pklnx/dokumentum-legacy#14, part 3), Deadlines), the saved views under "Views" (pklnx/dokumentum-legacy#15, part 4) when there
/// are any, then Tags, Correspondents and Document Types,
/// each row with its count, and Trash at the bottom (part 4 of pklnx/dokumentum-legacy#3). The Deadlines row (pklnx/dokumentum-legacy#12, part 2a) counts the open
/// deadlines that are overdue or due within the lead time (Q7), not every one it lists.
struct SidebarView: View {
    @Bindable var model: LibraryModel
    /// Where the footer's sync line comes from (pklnx/dokumentum-legacy#31); no footer for `nil`.
    var syncStatus: SyncStatusSource?

    var body: some View {
        List(selection: $model.selection) {
            Section("Library") {
                row(.inbox, title: Text("Inbox"), symbol: "tray")
                row(.all, title: Text("All Documents"), symbol: "doc.on.doc")
                row(.favorites, title: Text("Favorites"), symbol: "star")
                row(.upcoming, title: Text("Deadlines"), symbol: "calendar.badge.clock")
            }
            if !model.snapshot.savedViews.isEmpty {
                Section("Views") {
                    SavedViewRows(model: model)
                }
            }
            if !model.tree.roots.isEmpty {
                Section("Tags") {
                    TagTreeRows(model: model)
                }
            }
            if !model.snapshot.correspondents.isEmpty {
                Section("Correspondents") {
                    ForEach(sortedByName(model.snapshot.correspondents), id: \.instanceID) { correspondent in
                        row(
                            .correspondent(correspondent.instanceID), title: Text(verbatim: correspondent.name),
                            symbol: "person"
                        )
                        .modifier(
                            MatchingRuleActions(
                                model: model, kind: .correspondent, instanceID: correspondent.instanceID,
                                name: correspondent.name))
                    }
                }
            }
            if !model.snapshot.documentTypes.isEmpty {
                Section("Document Types") {
                    ForEach(sortedByName(model.snapshot.documentTypes), id: \.instanceID) { type in
                        row(.documentType(type.instanceID), title: Text(verbatim: type.name), symbol: "doc.text")
                            .modifier(
                                MatchingRuleActions(
                                    model: model, kind: .documentType, instanceID: type.instanceID, name: type.name))
                    }
                }
            }
            Section {
                row(.trash, title: Text("Trash"), symbol: "trash")
            }
        }
        // The rule sheet of a tag, correspondent or type (pklnx/dokumentum-legacy#10, part 2).
        .sheet(item: $model.matchingRuleDraft) { draft in
            MatchingRuleSheet(draft: draft)
        }
        .modifier(SavedViewAlerts(model: model))
        // On the list itself, before the footer: an identifier after it would also replace the footer's
        // own (measured on macOS, pklnx/dokumentum-legacy#44).
        .accessibilityIdentifier(AccessibilityID.sidebar)
        .safeAreaInset(edge: .bottom) {
            if let syncStatus {
                SyncStatusFooter(source: syncStatus)
            }
        }
        #if os(iOS)
            // The settings (#1, part 3); the Mac has its Settings window (⌘,).
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    SettingsButton()
                }
            }
        #endif
        #if DEBUG && os(iOS)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    DebugToolbarMenu()
                }
            }
        #endif
        .navigationTitle("Dokumentum")
        #if os(macOS)
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        #endif
    }

    // On the Mac not a `NavigationLink`, as the tag rows (`TagTreeRows`): a link becomes a button there that
    // exposes the title but not the count to VoiceOver (measured on pklnx/dokumentum-legacy#46 and pklnx/dokumentum-legacy#53, also with the value on the link).
    // The tagged label keeps its own value ("3 documents"), and the sidebar's `List(selection:)` selects it the
    // same way. On the iPhone the link stays, for the row's disclosure indicator; it exposes the value.
    // The label is a button to VoiceOver, so it needs the button's action: activating it selects the row, as a
    // click does (the Mac audit's "Action is missing", review of pklnx/dokumentum-legacy#74, finding 2).
    @ViewBuilder
    private func row(_ selection: LibrarySelection, title: Text, symbol: String) -> some View {
        let count = model.counts.count(for: selection)
        // The Deadlines row counts only what is overdue or due soon (Q7), so VoiceOver says so instead of "documents".
        let value = selection == .upcoming ? Text("\(count) overdue or due soon") : nil
        let label = SidebarRowLabel(title: title, symbol: symbol, count: count, accessibilityCount: value)
        #if os(macOS)
            label
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.selection = selection }
                .accessibilityIdentifier(AccessibilityID.sidebarRow(selection))
                .tag(selection)
        #else
            NavigationLink(value: selection) {
                label
            }
            .accessibilityIdentifier(AccessibilityID.sidebarRow(selection))
        #endif
    }

    private func sortedByName(_ references: [LibraryDocument.Reference]) -> [LibraryDocument.Reference] {
        references.sorted { lhs, rhs in
            switch lhs.name.localizedStandardCompare(rhs.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.instanceID.uuidString < rhs.instanceID.uuidString
            }
        }
    }
}

/// A sidebar row's content: symbol, name and count. VoiceOver reads "Inbox, 3 documents".
struct SidebarRowLabel: View {
    let title: Text
    let symbol: String
    let count: Int
    var accessibilityTitle: Text?
    /// VoiceOver's value in place of "3 documents".
    var accessibilityCount: Text?

    var body: some View {
        HStack {
            Label {
                title.lineLimit(1)
            } icon: {
                Image(systemName: symbol)
            }
            Spacer(minLength: 4)
            if count > 0 {
                Text(count, format: .number)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityValue(accessibilityCount ?? Text("\(count) documents"))
    }
}

/// A tag's, correspondent's or type's sidebar row offers "Edit Matching…" (pklnx/dokumentum-legacy#10, part 2): in its context menu (a right
/// click on the Mac, a long press on the iPhone) and as a named accessibility action. Nothing for a source that saves
/// no rules.
struct MatchingRuleActions: ViewModifier {
    let model: LibraryModel
    let kind: MetadataKind
    let instanceID: UUID
    let name: String

    func body(content: Content) -> some View {
        if model.canEditMatching {
            content
                .contextMenu {
                    Button {
                        edit()
                    } label: {
                        Label {
                            Text(MatchingRuleText.edit)
                        } icon: {
                            Image(systemName: "text.magnifyingglass")
                        }
                    }
                    .accessibilityIdentifier(AccessibilityID.matchingEdit)
                }
                .accessibilityAction(named: Text(MatchingRuleText.edit)) { edit() }
        } else {
            content
        }
    }

    private func edit() {
        model.editMatching(kind, instanceID, name: name)
    }
}
