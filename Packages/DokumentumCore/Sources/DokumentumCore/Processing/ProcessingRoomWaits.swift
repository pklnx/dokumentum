import Foundation
import Synchronization

/// This device's room waits (#44, part 1; the maintainer's option B, the addendum's section 2, review E3): a document
/// whose stage was deferred for lack of room waits until `retryAt`, and is tried again only when the free space is
/// at least `need` (`ProcessingQueue`). Kept in the per-device `UserDefaults`, next to `ProcessingFailures`, never
/// synced, so a relaunch (on iOS often, background launches included) neither claims and releases each waiting
/// document again nor repeats the OCR of a document that stopped while its layer was written. One dictionary under
/// `defaultsKey`, keyed by the document's `instanceID`, each value `need` (bytes) and `retryAt`. A key goes when the
/// queue finds the room and processes the document, and when it sees the document `done` or gone. All
/// read-modify-writes sit behind one lock; the queue is the only caller.
public final class ProcessingRoomWaits: Sendable {
    public static let defaultsKey = "processingRoomWaits"

    public struct Wait: Equatable, Sendable {
        /// The free bytes the next attempt needs.
        public var need: Int64
        /// Not before this time, by this device's clock.
        public var retryAt: Date

        public init(need: Int64, retryAt: Date) {
            self.need = need
            self.retryAt = retryAt
        }
    }

    /// The `UserDefaults` suite; `nil` is `UserDefaults.standard`.
    public let defaultsSuite: String?
    private let lock = Mutex(())

    public init(defaultsSuite: String?) {
        self.defaultsSuite = defaultsSuite
    }

    public func wait(for document: UUID) -> Wait? {
        lock.withLock { _ in entries[document.uuidString] }
    }

    public func set(_ wait: Wait, for document: UUID) {
        lock.withLock { _ in
            var all = entries
            all[document.uuidString] = wait
            entries = all
        }
    }

    /// The documents that wait.
    public var documents: [UUID] {
        lock.withLock { _ in entries.keys.compactMap(UUID.init(uuidString:)) }
    }

    public func forget(_ documents: [UUID]) {
        lock.withLock { _ in
            var all = entries
            var changed = false
            for document in documents where all.removeValue(forKey: document.uuidString) != nil { changed = true }
            if changed { entries = all }
        }
    }

    // MARK: Storage (only under the lock)

    private var defaults: UserDefaults {
        defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    private static let needKey = "need"
    private static let retryKey = "retryAt"

    private var entries: [String: Wait] {
        get {
            (defaults.dictionary(forKey: Self.defaultsKey) ?? [:]).compactMapValues { value in
                guard let fields = value as? [String: Any], let need = (fields[Self.needKey] as? NSNumber)?.int64Value,
                    let retryAt = fields[Self.retryKey] as? Date
                else { return nil }
                return Wait(need: need, retryAt: retryAt)
            }
        }
        set {
            // An empty dictionary, never a removal (pklnx/dokumentum-legacy#251, as `ProcessingFailures`).
            let stored = newValue.mapValues { wait -> [String: Any] in
                [Self.needKey: NSNumber(value: wait.need), Self.retryKey: wait.retryAt]
            }
            defaults.set(stored, forKey: Self.defaultsKey)
        }
    }
}
