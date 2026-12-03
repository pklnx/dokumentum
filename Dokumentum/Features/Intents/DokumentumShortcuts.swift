import AppIntents

/// The App Shortcuts (pklnx/dokumentum-legacy#13, part 3; maintainer decision Q4): Add File and Find Documents, with the English phrases here
/// and the German ones in `AppShortcuts.xcstrings`. **No phrase takes an entity parameter** (review N6), so the system
/// never asks `suggestedEntities()` for a phrase and the app never calls `updateAppShortcutParameters()`;
/// `check-project.py` keeps that call, and any donation, out of the sources.
struct DokumentumShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddFileIntent(),
            phrases: [
                "Add a file to \(.applicationName)",
                "Add to \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Add File", comment: "Shortcuts: the action that adds a file."),
            systemImageName: "doc.badge.plus")
        AppShortcut(
            intent: FindDocumentsIntent(),
            phrases: [
                "Find documents in \(.applicationName)",
                "Search \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Find Documents", comment: "Shortcuts: the action that searches."),
            systemImageName: "magnifyingglass")
    }
}
