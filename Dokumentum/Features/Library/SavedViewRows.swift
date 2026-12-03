import DokumentumCore
import DokumentumKit
import SwiftUI

/// The sidebar's "Views" section (pklnx/dokumentum-legacy#15, part 4): every saved view in the synced order, each with its name, one symbol and
/// no count (Q6). Its context menu (a right click on the Mac, a long press on the iPhone) and its named accessibility
/// actions offer "Rename…", "Move Up", "Move Down" and "Delete View…"; the iPhone also has a trailing swipe for Delete,
/// the Mac drag to reorder. A view this build cannot read is listed and offers the same actions.
struct SavedViewRows: View {
    @Bindable var model: LibraryModel

    var body: some View {
        ForEach(model.snapshot.savedViews) { view in
            SavedViewRow(model: model, view: view)
        }
        #if os(macOS)
            .onMove(
                perform: model.canEditSavedViews
                    ? { source, destination in model.moveSavedViews(fromOffsets: source, toOffset: destination) }
                    : nil)
        #endif
    }

    /// A view's name as the sidebar and the list's title show it: "Untitled view" for an empty one.
    static func title(of view: SavedViewRecord) -> Text {
        view.name.isEmpty ? Text("Untitled view") : Text(verbatim: view.name)
    }

    /// The name inside the delete alert's title.
    static func displayName(of view: SavedViewRecord) -> String {
        view.name.isEmpty ? String(localized: "Untitled view") : view.name
    }
}

/// The view's symbol, the same for every view (Q6).
let savedViewSymbol = "line.3.horizontal.decrease.circle"

private struct SavedViewRow: View {
    let model: LibraryModel
    let view: SavedViewRecord

    private var selection: LibrarySelection { .savedView(view.instanceID) }

    // As the other sidebar rows (`SidebarView.row`): tagged on the Mac, a link on the iPhone.
    var body: some View {
        #if os(macOS)
            label
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.selection = selection }
                .accessibilityIdentifier(AccessibilityID.sidebarRow(selection))
                .tag(selection)
                .modifier(SavedViewActions(model: model, view: view))
        #else
            NavigationLink(value: selection) {
                label
            }
            .accessibilityIdentifier(AccessibilityID.sidebarRow(selection))
            .modifier(SavedViewActions(model: model, view: view))
        #endif
    }

    private var label: some View {
        Label {
            SavedViewRows.title(of: view).lineLimit(1)
        } icon: {
            Image(systemName: savedViewSymbol)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SavedViewRows.title(of: view))
    }
}

/// A view row's menu, as a context menu and as named accessibility actions, and the iPhone's swipe. Nothing for a
/// source that cannot write views.
private struct SavedViewActions: ViewModifier {
    let model: LibraryModel
    let view: SavedViewRecord

    func body(content: Content) -> some View {
        if model.canEditSavedViews {
            content
                .contextMenu {
                    Button {
                        model.beginRenaming(view)
                    } label: {
                        Label("Rename…", systemImage: "pencil")
                    }
                    .accessibilityIdentifier(AccessibilityID.savedViewRename)
                    Button {
                        model.move(view, by: -1)
                    } label: {
                        Label("Move Up", systemImage: "arrow.up")
                    }
                    .disabled(!model.canMoveUp(view))
                    .accessibilityIdentifier(AccessibilityID.savedViewMoveUp)
                    Button {
                        model.move(view, by: 1)
                    } label: {
                        Label("Move Down", systemImage: "arrow.down")
                    }
                    .disabled(!model.canMoveDown(view))
                    .accessibilityIdentifier(AccessibilityID.savedViewMoveDown)
                    Button(role: .destructive) {
                        model.beginDeleting(view)
                    } label: {
                        Label("Delete View…", systemImage: "trash")
                    }
                    .accessibilityIdentifier(AccessibilityID.savedViewDelete)
                }
                .accessibilityActions {
                    Button("Rename…") { model.beginRenaming(view) }
                    if model.canMoveUp(view) {
                        Button("Move Up") { model.move(view, by: -1) }
                    }
                    if model.canMoveDown(view) {
                        Button("Move Down") { model.move(view, by: 1) }
                    }
                    Button("Delete View…") { model.beginDeleting(view) }
                }
                #if os(iOS)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            model.beginDeleting(view)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .accessibilityIdentifier(AccessibilityID.savedViewSwipeDelete)
                        // White sits on the colour here: the destructive fill, never the system red (pklnx/dokumentum-legacy#464).
                        .tint(Color(.destructiveFill))
                    }
                #endif
        } else {
            content
        }
    }
}

/// The sidebar's alerts for the views: "Rename View" with its name field, "Delete “…”?", and "The view could not be
/// saved." after a failed rename, move or deletion.
struct SavedViewAlerts: ViewModifier {
    @Bindable var model: LibraryModel

    func body(content: Content) -> some View {
        content
            .alert(
                "Rename View",
                isPresented: Binding(
                    get: { model.renamingView != nil }, set: { if !$0 { model.renamingView = nil } }),
                presenting: model.renamingView
            ) { view in
                TextField("Name", text: $model.renameViewName)
                    .accessibilityIdentifier(AccessibilityID.savedViewName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { model.rename(view, to: model.renameViewName) }
                    .accessibilityIdentifier(AccessibilityID.savedViewNameSave)
            }
            .alert(
                deleteTitle,
                isPresented: Binding(
                    get: { model.deletingView != nil }, set: { if !$0 { model.deletingView = nil } }),
                presenting: model.deletingView
            ) { view in
                Button("Delete", role: .destructive) { model.delete(view) }
                    .accessibilityIdentifier(AccessibilityID.savedViewDeleteConfirm)
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The documents in this view are not deleted.")
            }
            .alert("The view could not be saved.", isPresented: $model.savedViewEditFailed) {
                Button("OK") {}
            }
    }

    private var deleteTitle: Text {
        let name = model.deletingView.map(SavedViewRows.displayName(of:)) ?? ""
        return Text("Delete “\(name)”?")
    }
}
