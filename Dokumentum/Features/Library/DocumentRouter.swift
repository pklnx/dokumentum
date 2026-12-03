import Foundation
import Observation

/// Opens a document from outside the library (pklnx/dokumentum-legacy#13, part 2; generalised from pklnx/dokumentum-legacy#12's `ReminderRouter`, plan §4, T9): a
/// tapped reminder, a Spotlight result, and part 3's Open Document shortcut. The library window that was active last
/// takes the request (`LibraryModel.open(_:for:)`); on the Mac, with no library window open, a new one opens and takes
/// it. On a cold start the request waits until the first library window registers.
///
/// Every library window registers when it appears and unregisters when it goes; it moves to the front of the order when
/// it becomes active. A request waits until the window it belongs to takes it (`take(for:)`).
@MainActor
@Observable
final class DocumentRouter {
    /// Where a request comes from: the window selects a list by it (`LibraryModel.open(_:for:)`).
    enum Reason: String, Sendable {
        case reminder, spotlight, shortcut
    }

    /// A request; a new one has a new `id`, so the same document can be opened twice.
    struct Request: Equatable {
        let id: Int
        let instanceID: UUID
        let reason: Reason
    }

    private(set) var request: Request?
    @ObservationIgnored private var count = 0
    /// The open library windows, the most recently active last.
    @ObservationIgnored private(set) var windows: [UUID] = []
    /// Opens a library window (`openWindow(id: "library")` of the first window that appeared). Called when a request
    /// arrives with no window open.
    @ObservationIgnored var openWindow: (@MainActor () -> Void)?

    /// Asks a library window to open the document.
    func open(_ instanceID: UUID, for reason: Reason) {
        count += 1
        request = Request(id: count, instanceID: instanceID, reason: reason)
        if windows.isEmpty { openWindow?() }
    }

    func register(_ window: UUID) {
        windows.removeAll { $0 == window }
        windows.append(window)
    }

    func windowBecameActive(_ window: UUID) {
        guard windows.contains(window) else { return }
        register(window)
    }

    func unregister(_ window: UUID) {
        windows.removeAll { $0 == window }
    }

    /// The request `window` opens now, if the waiting one is its: the window that was active last takes it.
    func take(for window: UUID) -> Request? {
        guard let request, windows.last == window else { return nil }
        self.request = nil
        return request
    }
}
