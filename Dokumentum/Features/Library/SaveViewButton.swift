import SwiftUI

/// "Save View…" while a search is active (pklnx/dokumentum-legacy#15, part 4), on both devices (the Mac's toolbar, a bar over the iPhone's
/// results): the current search, its chips and text, becomes a saved view under "Views". Disabled where no view can hold the search: the scope "this
/// list" in the Trash or Deadlines, inside a view this build cannot use, or over a cap (`LibraryModel.canSaveView`).
struct SaveViewButton: View {
    let model: LibraryModel

    var body: some View {
        Button {
            model.beginSavingView()
        } label: {
            Label("Save View…", systemImage: savedViewSymbol)
                #if os(iOS)
                    // Outside the navigation bar the button gets no hit area of its own: 44 pt, as the audit asks.
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                #endif
        }
        .disabled(!model.canSaveView)
        .accessibilityIdentifier(AccessibilityID.saveView)
    }
}

/// The list's alerts for "Save View…": the name, prefilled (`LibraryModel.beginSavingView`), and "The view could not be
/// saved." after a failed save. On the list, not on the toolbar button, so they stay while the toolbar changes.
struct SaveViewAlerts: ViewModifier {
    @Bindable var model: LibraryModel

    func body(content: Content) -> some View {
        content
            .alert("Save View", isPresented: $model.isSavingView) {
                TextField("Name", text: $model.saveViewName)
                    .accessibilityIdentifier(AccessibilityID.savedViewName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { model.saveView() }
                    .accessibilityIdentifier(AccessibilityID.savedViewNameSave)
            }
            .alert("The view could not be saved.", isPresented: $model.savedViewSaveFailed) {
                Button("OK") {}
            }
    }
}
