import Foundation
import PDFKit
import SwiftData
import Synchronization

/// The file an import hands to processing (#44, part 2), so that processing maps the PDF from a file instead of
/// reading the store's blob into memory (the store has no other way to give it, plan probe of #44).
///
/// **Where.** `<store folder>/ProcessingSource/<store file name>/`, derived from the store file's URL, so each store
/// file has its own folder (the main store and its local fallback share one store folder, plan review N14) and an
/// in-memory store has none. `ProcessingSource/` is excluded from backups (`isExcludedFromBackup`); the folder is this
/// device's own and never synced. A hand-off is named `<document instanceID>.<file instanceID>.pdf`; a PDF import's
/// file is `incoming-<UUID>.pdf` until its commit renames it.
///
/// **The invariant** (plan revision 1, N5): a hand-off holds the bytes its import stored, in the same save, for the
/// document and the file record named in it. The importer links the build file (an image import) or renames its
/// `incoming-` file (a PDF import) under the final name after the insert and before the save, and removes it when the
/// save fails or the commit finds a duplicate. A hand-off is never written after its link or rename, only removed:
/// `linkItem` and `moveItem` never replace an existing name. The stored `pdfData` changes only in the processing
/// result write, after which the queue removes the hand-off. **What the load checks:** the name (the document and its
/// file record), the size against `fileSize` and the page count (PDFKit, the reader `DocumentImporter` counted with)
/// against `pageCount`. Within one file record (a layer keeps the record's `instanceID` and its page count) only
/// `fileSize` tells the layer from its original; the page count catches a file that is not the stored PDF at all.
/// In the CloudKit window (another device's layer arrives in the file record before its document row's `fileSize`)
/// the hand-off still matches, and this device writes its own layer over the other's equivalent one
/// (`processing.md`, "The hand-off").
///
/// **File protection** (N6): a hard link shares the build file's inode, and with it its protection class; the
/// `incoming-` file gets the folder's default. The app has no data-protection entitlement, so both are "until first
/// unlock", which the mapped read relies on: a mapped file with complete protection would fail on its first read
/// after the device locks.
///
/// **Room** (first review of #60, B1; #61, N1 and N4): a PDF import's `incoming-` file, and an image import's copy when
/// its link fails, take the PDF's size on disk before the save, and the save then needs the PDF and its thumbnail for
/// the store's own copy. A save that finds the disk full ends the app (Core Data raises instead of throwing). So either
/// is written only when it leaves the import's save its room (`hasRoom`, `StoreRoom.fits`: both figures of the free
/// space, the margin, and the bytes other saves on this store have reserved):
/// - the `incoming-` file, written before the commit reserves: 2 × the PDF's size + the thumbnail;
/// - the copy, made inside the commit, whose reservation (the PDF and the thumbnail) is already held: its own size
///   beyond every reservation on the store, its commit's own included.
///
/// Both give the line combined ≥ 2 × size + thumbnail + `TextLayer.roomMargin` and plain ≥ 2 × size + thumbnail.
/// Otherwise the import goes on without a hand-off and processing reads the store. A hard link takes no room and is
/// always tried.
///
/// **The registry** (`inFlight`, N4, N11): the importer registers a name before it links, writes or renames under it,
/// and unregisters it after its save returned or after it removed the file. The cleanup pass (`cleanUp`) works in this
/// order: it **lists** the folder, **then** reads the registry, then asks which documents are open. It removes a listed
/// name only when it was not registered and its document is not open (`done`, trashed, gone, or `failed` and given up
/// on this device), or when the name is no document's. *Why the order is enough:* a listed name was linked before the
/// listing, so it was registered before the listing (registration comes first). If the registry read after the listing
/// no longer holds it, its import unregistered it in between: the save had returned, so the later fetch sees the
/// document, or the import removed the file itself. Read the other way round, an import could register and link between
/// the two reads, and its hand-off would be removed before its save.
public struct ProcessingHandOff: Sendable, Equatable {
    /// The folder's name next to the store files.
    public static let rootName = "ProcessingSource"

    /// `<store folder>/ProcessingSource/`, excluded from backups.
    public let root: URL
    /// `<root>/<store file name>/`: this store file's hand-offs.
    public let folder: URL
    /// The store file, the key of its reservations (`StoreRoom`).
    public let store: URL

    /// The hand-off folder of the store file at `storeURL`.
    public init(storeURL: URL) {
        store = storeURL
        root = storeURL.deletingLastPathComponent().appending(path: Self.rootName, directoryHint: .isDirectory)
        folder = root.appending(path: storeURL.lastPathComponent, directoryHint: .isDirectory)
    }

    /// The hand-off folder of `container`'s store file; `nil` for a store in memory.
    public init?(container: ModelContainer) {
        guard let configuration = container.configurations.first, !configuration.isStoredInMemoryOnly else {
            return nil
        }
        self.init(storeURL: configuration.url)
    }

    /// The names of the importers that have not finished: process-wide, as the importer and the queue share it.
    public static let inFlight = Registry()

    /// The hand-off's name for a document and its file record.
    public static func name(document: UUID, file: UUID) -> String {
        "\(document.uuidString).\(file.uuidString).pdf"
    }

    /// The hand-off of a document and its file record.
    public func url(document: UUID, file: UUID) -> URL {
        folder.appending(path: Self.name(document: document, file: file), directoryHint: .notDirectory)
    }

    /// Creates the folder (and `root`) and excludes `root` from backups, each time: a folder someone removed comes
    /// back excluded. Throws when either cannot be made, for example when `root` is a file.
    func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    // MARK: - The importer's side

    /// Writes a hand-off's bytes; the importer's default writes to a new file (never over one).
    public typealias Writer = @Sendable (_ data: Data, _ url: URL) throws -> Void

    /// Writes to a new file: an existing name is never written over.
    public static let newFileWriter: Writer = { data, url in try data.write(to: url, options: .withoutOverwriting) }

    /// Links a hand-off to its source; the importer's default is `FileManager.linkItem` (never over a name).
    public typealias Linker = @Sendable (_ source: URL, _ url: URL) throws -> Void

    /// A hard link: the same inode, no copy.
    public static let hardLinker: Linker = { source, url in try FileManager.default.linkItem(at: source, to: url) }

    /// Whether a hand-off that takes room on disk leaves the import's save its room: `bytes` fit
    /// (`StoreRoom.fits`: both figures, the margin) beside the bytes reserved on this store, read with `free` on the
    /// hand-off folder. It checks and reserves nothing: the hand-off is an ordinary file, on disk (and so in the free
    /// space) before the commit reserves, or written while the commit's reservation is held. A free space that cannot
    /// be read lets the hand-off go on, as part 1's checks do. Logged when there is no room.
    ///
    /// **The order** (first review of #69, NB1): the reservations are read **before** the free space. A save that
    /// releases its reservation between the two reads has written its bytes, so they are in the figure read after; read
    /// the other way round, they would be in neither (the figure read before the save wrote, the reservation gone), and
    /// a hand-off could take room the save had used. In this order such bytes count twice, which only errs on refusing.
    func hasRoom(bytes: Int64, free: StoreRoom.Reader) -> Bool {
        let reserved = StoreRoom.reserved(store)
        let figures = free(folder)
        guard !StoreRoom.fits(bytes: bytes, free: figures, reserved: reserved) else { return true }
        StoreRoom.logRefusal("No hand-off", bytes: bytes, free: figures, reserved: reserved)
        return false
    }

    /// A PDF import's bytes as `incoming-<UUID>.pdf`: the name is registered first, then the file is written. The
    /// file is the import's own until its commit renames it (`File.rename`); a crash leaves an unregistered name that
    /// is no document, which the next cleanup pass removes. `nil` without room for it (`hasRoom` for 2 × the PDF + its
    /// `thumbnail`: the file and the commit's save; nothing is registered or written) or when the folder or the file
    /// cannot be made (logged; nothing is left and nothing stays registered): the import goes on without a hand-off.
    func writeIncoming(
        _ data: Data, thumbnail: Int, write: Writer = newFileWriter, free: StoreRoom.Reader = TextLayer.volumeFree
    ) -> File? {
        guard hasRoom(bytes: 2 * Int64(data.count) + Int64(thumbnail), free: free) else { return nil }
        let url = folder.appending(path: "incoming-\(UUID().uuidString).pdf", directoryHint: .notDirectory)
        let file = File(url: url)
        do {
            try makeFolder()
            try write(data, url)
            return file
        } catch {
            Log.processing.error("No hand-off: incoming not written: \(Log.code(of: error), privacy: .public)")
            file.end()
            return nil
        }
    }

    /// An image import's build file (`size` bytes) as the hand-off of `document` and `file`: registered, then
    /// hard-linked (the same inode, no copy), or, when the link fails and the volume has room for a copy
    /// (`hasRoom` for `size` beyond the store's reservations, the commit's own included: the copy runs inside the
    /// commit), copied (a clone on APFS). `nil` when neither works (logged; nothing is left and nothing stays
    /// registered): the import goes on without a hand-off.
    func link(
        _ source: URL, size: Int, document: UUID, file: UUID, linker: Linker = hardLinker,
        free: StoreRoom.Reader = TextLayer.volumeFree
    ) -> File? {
        let url = url(document: document, file: file)
        let handOff = File(url: url)
        do {
            try makeFolder()
            do {
                try linker(source, url)
            } catch {
                guard hasRoom(bytes: Int64(size), free: free) else {
                    Log.processing.error("No hand-off: not linked: \(Log.code(of: error), privacy: .public)")
                    handOff.end()
                    return nil
                }
                Log.processing.notice("Hand-off not linked, copied: \(Log.code(of: error), privacy: .public)")
                try FileManager.default.copyItem(at: source, to: url)
            }
            return handOff
        } catch {
            Log.processing.error("No hand-off: not linked: \(Log.code(of: error), privacy: .public)")
            handOff.end()
            return nil
        }
    }

    /// One hand-off on the importer's side, from its registration to the end of its import: registered while it is
    /// made, renamed and saved. `end()` unregisters it, and removes the file unless its import saved, so every path
    /// that does not save (a duplicate, a refused save, any other end after the write) leaves nothing (D2 of #44).
    final class File: Sendable {
        private struct State {
            var url: URL
            var saved = false
            var ended = false
        }

        private let state: Mutex<State>

        /// Registers `url` (before anything is written under it).
        init(url: URL) {
            state = Mutex(State(url: url))
            ProcessingHandOff.inFlight.register(url)
        }

        var url: URL { state.withLock { $0.url } }

        /// Renames the file to `final` within its folder (atomic, no copy, never over an existing name): `final` is
        /// registered before the rename, the old name unregistered after it. `false` when the rename fails: the file
        /// is then removed and unregistered (logged).
        func rename(to final: URL) -> Bool {
            let current = url
            ProcessingHandOff.inFlight.register(final)
            do {
                try FileManager.default.moveItem(at: current, to: final)
            } catch {
                ProcessingHandOff.inFlight.unregister(final)
                Log.processing.error("No hand-off: not renamed: \(Log.code(of: error), privacy: .public)")
                end()
                return false
            }
            state.withLock { $0.url = final }
            ProcessingHandOff.inFlight.unregister(current)
            return true
        }

        /// The import saved: `end()` keeps the file.
        func markSaved() {
            state.withLock { $0.saved = true }
        }

        /// Unregisters the name, after removing the file unless its import saved. Once; later calls do nothing.
        func end() {
            let (url, saved, first) = state.withLock { state in
                defer { state.ended = true }
                return (state.url, state.saved, !state.ended)
            }
            guard first else { return }
            if !saved { ProcessingHandOff.remove(url) }
            ProcessingHandOff.inFlight.unregister(url)
        }
    }

    // MARK: - The queue's side

    /// What the load found for a document.
    enum Found {
        /// No hand-off (or one that could not be mapped): the store is read.
        case none
        /// A hand-off that does not match the document (size or page count): removed; the store is read.
        case mismatch
        /// The hand-off, mapped.
        case mapped(Data)
    }

    /// The hand-off of `document` and `file`, mapped (`.alwaysMapped`), when it exists, its size is `fileSize` and its
    /// page count by PDFKit (the document opened and let go at once) is `pageCount`. One that exists and does not match
    /// is removed (unless an import still holds its name).
    func mapped(document: UUID, file: UUID, fileSize: Int, pageCount: Int) -> Found {
        let url = url(document: document, file: file)
        let size: Int
        do {
            guard let found = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return .none }
            size = found
        } catch {
            return .none
        }
        guard size == fileSize, size > 0 else {
            removeUnlessInFlight(url)
            return .mismatch
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .alwaysMapped)
        } catch {
            Log.processing.error("Hand-off not mapped: \(Log.code(of: error), privacy: .public)")
            return .none
        }
        let pages = autoreleasepool { PDFDocument(data: data)?.pageCount }
        guard pages == pageCount, data.count == fileSize else {
            removeUnlessInFlight(url)
            return .mismatch
        }
        return .mapped(data)
    }

    /// Removes the hand-off of `document` and `file`, if there is one: after the result write or the `failed` write
    /// saved. The mapping of a stage that still holds it stays valid: the file is unlinked, never written.
    func remove(document: UUID, file: UUID) {
        Self.remove(url(document: document, file: file))
    }

    private func removeUnlessInFlight(_ url: URL) {
        guard !Self.inFlight.contains(url) else { return }
        Self.remove(url)
    }

    /// The cleanup pass, in the order the doc comment explains: **list** the folder, then `afterListing` (a test's
    /// seam), then **read the registry**, then `open` gives the documents among the listed ones that are still open
    /// (not `done`, not trashed, not gone, not `failed` and given up on this device). Removes every listed name that
    /// was not registered and is not the hand-off of an open document, `incoming-` leftovers and names that are no
    /// document's included.
    /// - Returns: the number of names removed.
    @discardableResult
    func cleanUp(afterListing: (() -> Void)? = nil, open: (Set<UUID>) throws -> Set<UUID>) throws -> Int {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        } catch {
            return 0
        }
        afterListing?()
        let registered = Self.inFlight.names(in: folder)
        let unregistered = names.filter { !registered.contains($0) }
        guard !unregistered.isEmpty else { return 0 }
        let documents = Set(unregistered.compactMap(Self.document(named:)))
        let stillOpen = documents.isEmpty ? [] : try open(documents)
        var removed = 0
        for name in unregistered {
            if let document = Self.document(named: name), stillOpen.contains(document) { continue }
            Self.remove(folder.appending(path: name, directoryHint: .notDirectory))
            removed += 1
        }
        if removed > 0 { Log.processing.notice("Hand-offs removed: \(removed, privacy: .public)") }
        return removed
    }

    /// The document of a hand-off's name, `nil` for any other name.
    static func document(named name: String) -> UUID? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "pdf", UUID(uuidString: String(parts[1])) != nil else { return nil }
        return UUID(uuidString: String(parts[0]))
    }

    static func remove(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // Gone already.
        } catch {
            Log.processing.error("Hand-off not removed: \(Log.code(of: error), privacy: .public)")
        }
    }

    /// The names under which imports are writing, linking, renaming or saving a hand-off, by their file's path.
    public final class Registry: Sendable {
        private let paths = Mutex<Set<String>>([])

        func register(_ url: URL) {
            _ = paths.withLock { $0.insert(Self.key(url)) }
        }

        func unregister(_ url: URL) {
            _ = paths.withLock { $0.remove(Self.key(url)) }
        }

        func contains(_ url: URL) -> Bool {
            paths.withLock { $0.contains(Self.key(url)) }
        }

        /// The registered names in `folder`.
        func names(in folder: URL) -> Set<String> {
            let prefix = Self.key(folder.appending(path: "x", directoryHint: .notDirectory)).dropLast()
            return paths.withLock { paths in
                Set(paths.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
                    .filter { !$0.contains("/") }
            }
        }

        /// Every registered name, for the tests.
        var all: Set<String> { paths.withLock { $0 } }

        private static func key(_ url: URL) -> String {
            url.standardizedFileURL.path(percentEncoded: false)
        }
    }
}
