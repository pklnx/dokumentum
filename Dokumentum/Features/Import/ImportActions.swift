import SwiftUI

/// Opens the window's files picker, its Photos picker or the document camera. Two are equal when they belong to the
/// same window: a window's actions never change, so a new closure must not invalidate the views and menus that read
/// it, but each window's closures call that window, so the Mac's menu must not take one window's for another's (pklnx/dokumentum-legacy#353).
/// The actions keep the window's controller itself, not its address, which can be reused once the window closes.
struct ImportActions: Equatable {
    /// The window's own `ImportController`, compared with `===`.
    let window: ImportController
    let pickFiles: @MainActor () -> Void
    let pickPhotos: @MainActor () -> Void
    /// Opens the document camera; `nil` where there is none (the Mac, a device VisionKit does not support).
    let scan: (@MainActor () -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.window === rhs.window }
}

extension EnvironmentValues {
    /// `nil` outside a library window.
    @Entry var importActions: ImportActions?
}

extension FocusedValues {
    /// The focused window's import actions, for File › Import Documents… (⌘O).
    @Entry var importActions: ImportActions?
}

/// The "+" menu in the list's toolbar, on both devices (PQ7): "Scan…" first where there is a document camera
/// (pklnx/dokumentum-legacy#5, part 2, P4), then "Files…" and "Photos…", disabled while the window's picked photos load.
struct ImportToolbarMenu: View {
    @Environment(\.importActions) private var actions

    var body: some View {
        Menu {
            if let scan = actions?.scan {
                Button {
                    scan()
                } label: {
                    Label("Scan…", systemImage: "doc.viewfinder")
                }
                .accessibilityIdentifier(AccessibilityID.importScan)
            }
            Button {
                actions?.pickFiles()
            } label: {
                Label("Files…", systemImage: "folder")
            }
            .accessibilityIdentifier(AccessibilityID.importFiles)
            .disabled(actions == nil)
            Button {
                actions?.pickPhotos()
            } label: {
                Label("Photos…", systemImage: "photo.on.rectangle")
            }
            .accessibilityIdentifier(AccessibilityID.importPhotos)
            // While picked photos load, a second pick would be refused (pklnx/dokumentum-legacy#73, item 2).
            .disabled(actions == nil || actions?.window.isLoadingPhotos == true)
        } label: {
            Label("Import", systemImage: "plus")
        }
        .accessibilityIdentifier(AccessibilityID.importMenu)
    }
}

#if os(macOS)
    /// File › Import Documents… (⌘O), after New Window, for the focused window (PQ7). Disabled without one, while the
    /// app's export is shown (pklnx/dokumentum-legacy#350), and while the window shows any sheet, alert or panel of its own (pklnx/dokumentum-legacy#368,
    /// `WindowSheetTracking`): a files panel asked for under one is lost and leaves the window's files panel stuck. The
    /// export's state is the focused window's (`ArchiveImportWindow`); without these values the item follows `actions`
    /// alone.
    struct ImportCommands: Commands {
        @FocusedValue(\.importActions) private var actions
        @FocusedValue(\.archiveTransfer) private var transfer
        @FocusedValue(\.windowShowsSheet) private var showsSheet

        var body: some Commands {
            CommandGroup(after: .newItem) {
                Button("Import Documents…") { actions?.pickFiles() }
                    .keyboardShortcut("o")
                    .disabled(actions == nil || transfer?.isExportShown == true || showsSheet == true)
            }
        }
    }
#endif
