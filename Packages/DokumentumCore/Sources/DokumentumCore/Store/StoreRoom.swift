import Foundation
import SwiftData
import Synchronization

/// The room check before every save the app makes that writes an external-storage blob (#61, part 1; `data-model.md`,
/// "Room before a save"): `DocumentFile.pdfData` and `DocumentThumbnail.imageData`. When such a save writes the blob as
/// an external file, Core Data first writes an interim file of the blob's size; on a full disk it raises
/// (`NSInternalInconsistencyException`) instead of throwing, and the app ends. So each of those saves (the import's
/// commit, the processing result write, the archive import's group save) reserves its bytes here first, and goes ahead
/// only when they fit.
///
/// **The rule** (`fits`): `free.combined − reserved ≥ bytes + TextLayer.roomMargin` **and** `free.plain − reserved ≥
/// bytes` (skipped when `plain` cannot be read): the margin covers the inline rows, the WAL growth of one save and
/// whatever the system needs right then; the plain condition makes sure the file itself fits without counting
/// purgeable space iOS may not free in time. A free space that cannot be read lets the save go on.
///
/// **Reservations.** A process-wide registry of reserved bytes per store file, behind one lock: `reserve` reads the
/// free space **under the lock** and grants only when the bytes fit beside every reservation already held on that
/// store, so two saves on different actors never both pass with the same free space, and a reservation released by a
/// save that just finished is never missing from both the registry and the figure. The save runs while its reservation
/// is held; `release()` follows when it returned, saved or not, when the written bytes count in the free space. Keyed by
/// store file, so tests with their own temporary stores never see each other's reservations.
public enum StoreRoom {
    /// Reads both figures of the free space for a folder (`TextLayer.volumeFree` in the app); `nil` when neither can
    /// be read.
    public typealias Reader = @Sendable (URL) -> TextLayer.Free?

    /// A reader from a reader of one figure: plain = important = that figure (the seams of part 1 and #60).
    public static func reader(from capacity: @escaping TextLayer.Capacity) -> Reader {
        { url in capacity(url).map { TextLayer.Free(important: $0, plain: $0) } }
    }

    /// Whether a save that writes `bytes` of external data fits in `free` beside `reserved` bytes of other saves on
    /// the same store: combined − reserved ≥ bytes + the margin, and plain − reserved ≥ bytes. `nil` fits.
    public static func fits(bytes: Int64, free: TextLayer.Free?, reserved: Int64) -> Bool {
        guard let free else { return true }
        guard free.combined - reserved >= bytes + TextLayer.roomMargin else { return false }
        if let plain = free.plain, plain - reserved < bytes { return false }
        return true
    }

    /// The store file of `container`; `nil` for a store in memory, which is not checked (it has no folder).
    public static func storeURL(of container: ModelContainer) -> URL? {
        guard let configuration = container.configurations.first, !configuration.isStoredInMemoryOnly else {
            return nil
        }
        return configuration.url
    }

    /// The folder the free space is read on for a store file: the store file's own folder.
    public static func folder(of store: URL) -> URL {
        store.deletingLastPathComponent()
    }

    /// The bytes reserved on `store` now.
    public static func reserved(_ store: URL) -> Int64 {
        registry.withLock { $0[key(store)] ?? 0 }
    }

    /// Reserves `bytes` on `store` when they fit (`fits`) beside the reservations held there, the free space read with
    /// `free` **under the registry's lock** (so `free` must not call into `StoreRoom`). `nil` when they do not fit:
    /// nothing is reserved, and the refusal is logged with both figures, the bytes and the reserved bytes (numbers
    /// only).
    public static func reserve(store: URL, bytes: Int64, free: () -> TextLayer.Free?) -> Reservation? {
        let key = key(store)
        let refused: (free: TextLayer.Free?, reserved: Int64)? = registry.withLock { registry in
            let reserved = registry[key] ?? 0
            let figures = free()
            guard fits(bytes: bytes, free: figures, reserved: reserved) else { return (figures, reserved) }
            registry[key] = reserved + bytes
            return nil
        }
        if let refused {
            logRefusal("Save refused", bytes: bytes, free: refused.free, reserved: refused.reserved)
            return nil
        }
        return Reservation(key: key, bytes: bytes)
    }

    /// Logs a refusal: both figures, the bytes and the reserved bytes, numbers only. The hand-off logs its own with
    /// this too.
    static func logRefusal(_ what: String, bytes: Int64, free: TextLayer.Free?, reserved: Int64) {
        Log.store.notice(
            """
            \(what, privacy: .public): no room: bytes \(bytes, privacy: .public), reserved \(reserved, privacy: .public), \
            important \(free?.important ?? -1, privacy: .public), plain \(free?.plain ?? -1, privacy: .public)
            """)
    }

    /// Bytes reserved on one store until `release()`, which runs once; later calls do nothing. The holder releases it
    /// explicitly (a `defer`), never by letting it go.
    public final class Reservation: Sendable {
        private let key: String
        public let bytes: Int64
        private let released = Mutex(false)

        fileprivate init(key: String, bytes: Int64) {
            self.key = key
            self.bytes = bytes
        }

        /// Gives the bytes back; once.
        public func release() {
            let first = released.withLock { released in
                defer { released = true }
                return !released
            }
            guard first else { return }
            StoreRoom.registry.withLock { registry in
                let left = (registry[key] ?? 0) - bytes
                registry[key] = left > 0 ? left : nil
            }
        }
    }

    private static let registry = Mutex<[String: Int64]>([:])

    private static func key(_ store: URL) -> String {
        store.standardizedFileURL.path(percentEncoded: false)
    }
}
