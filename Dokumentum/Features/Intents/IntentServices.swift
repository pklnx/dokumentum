import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData

/// What the App Intents use (pklnx/dokumentum-legacy#13, part 3; plan §6, B3, T6, T10): the app's one container, its one importer and search
/// index, and its router. The intents run in the app process, never in an extension (T6): the store is opened only by
/// the app, so they import through the app's `DocumentImporter` actor (imports stay serialised) and search its
/// `SearchIndexer`.
///
/// **Where the services come from.** `current` is `override ?? launched`:
/// - `launched` is set once in `DokumentumApp.init`. The system calls `perform()` on a task of its own, never inside a
///   `withValue`, so this is what real intents read (B3).
/// - `override` is a task-local, `nil` unless a test binds it: tests run `IntentServices.$override.withValue(services)
///   { try await intent.perform() }` against an in-memory container, side by side without sharing state.
///
/// Both are read on the main actor (review N1 of Revision 1: `launched` is main-actor state), so an intent awaits
/// `current`. An intent that finds no services throws `IntentServicesError.notReady` and never traps.
///
/// **A refused launch** (pklnx/dokumentum-legacy#54, PR B) carries its `refusal`: its container is a throwaway one, so `require` throws
/// `IntentServicesError.storeRefused` before an intent touches the container, the importer, the searcher or the router.
struct IntentServices: Sendable {
    let container: ModelContainer
    let importer: any DocumentImporting
    let searcher: any DocumentSearching
    let router: DocumentRouter
    /// Why the launch was refused; `nil` when a store opened.
    var refusal: StoreRefused?

    /// The services of the launch; `nil` before `DokumentumApp.init` set them.
    @MainActor static var launched: IntentServices?
    /// A test's services; `nil` outside a `withValue`.
    @TaskLocal static var override: IntentServices? = nil

    /// The services an intent uses now: a test's, else the launch's.
    @MainActor static var current: IntentServices? { override ?? launched }

    /// The services, or the error an intent shows when there are none ("Dokumentum is not ready.") or the launch was
    /// refused ("Dokumentum can't open your archive.").
    static func require(_ services: IntentServices?) throws -> IntentServices {
        guard let services else { throw IntentServicesError.notReady }
        guard services.refusal == nil else { throw IntentServicesError.storeRefused }
        return services
    }
}

/// An intent that cannot run: the app has not finished launching, or the launch was refused.
enum IntentServicesError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case notReady
    /// The archive was refused at launch (`StoreRefused`); the app shows why.
    case storeRefused

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady:
            LocalizedStringResource(
                "Dokumentum is not ready.", comment: "Shortcuts: an action ran before the app had opened its archive.")
        case .storeRefused:
            LocalizedStringResource(
                "Dokumentum can't open your archive. Open Dokumentum to see why.",
                comment: "Shortcuts: an action ran while the app refused to open its archive; the app shows the reason."
            )
        }
    }
}

extension LocalizedStringResource {
    /// A text shown as it is, such as a document's title or a sentence already localized: it is looked up in a table
    /// that does not exist, so a title that happens to be a key of the catalog ("Inbox") is never translated, and a `%`
    /// in it is never read as a format.
    static func verbatim(_ text: String) -> LocalizedStringResource {
        LocalizedStringResource("\(text)", table: "Verbatim", comment: "A text shown as it is; never translated.")
    }
}
