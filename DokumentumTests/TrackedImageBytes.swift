import DokumentumCore
import Foundation
import Synchronization

@testable import Dokumentum

/// Sees how many photos' bytes are alive at once (pklnx/dokumentum-legacy#73, item 2): each read hands out a copy whose deallocator runs
/// when the last reference to those bytes goes, also one ImageIO keeps through its CFData bridge. The log records
/// `read(i)` when the bytes are handed out, `released(i)` when the deallocator runs, and `loaded(i)` when a stub
/// photo's `loadData()` is called. A copy of Core's test helper (the app's test target does not see Core's test
/// files), with `loaded` added.
final class ByteTracker: Sendable {
    enum Event: Equatable, Sendable {
        case loaded(Int)
        case read(Int)
        case released(Int)
    }

    private struct State {
        var log: [Event] = []
        var live = 0
        var mostLive = 0
    }

    private let state = Mutex(State())

    var log: [Event] { state.withLock { $0.log } }
    var live: Int { state.withLock { $0.live } }
    var mostLive: Int { state.withLock { $0.mostLive } }
    /// The photos read, in order.
    var reads: [Int] {
        log.compactMap { if case .read(let index) = $0 { index } else { nil } }
    }

    func record(_ event: Event) { state.withLock { $0.log.append(event) } }

    /// A tracked copy of `data` (more than a few bytes: Data keeps small bytes inline, without storage to track).
    func tracked(_ data: Data, index: Int) -> Data {
        precondition(data.count > 16, "too small to track")
        let count = data.count
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16)
        data.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: count) }
        state.withLock { state in
            state.live += 1
            state.mostLive = max(state.mostLive, state.live)
            state.log.append(.read(index))
        }
        return Data(
            bytesNoCopy: pointer, count: count,
            deallocator: .custom { [self] pointer, _ in
                pointer.deallocate()
                state.withLock { state in
                    state.live -= 1
                    state.log.append(.released(index))
                }
            })
    }
}

/// A source whose reads the tracker sees; `afterRead` runs once the bytes were handed out, while they are alive
/// (a test blocks there).
struct TrackedImageBytes: ImageBytesSource {
    let index: Int
    let data: Data
    let tracker: ByteTracker
    var afterRead: (@Sendable () -> Void)?

    func read() throws -> Data {
        let bytes = tracker.tracked(data, index: index)
        afterRead?()
        return bytes
    }
}

/// A photo from the picker whose bytes the tracker sees; `onLoad` runs when `loadData()` is called, before the bytes
/// are handed out (a test holds a load there).
struct TrackedPhoto: ImportPhotoItem {
    let index: Int
    let data: Data
    let tracker: ByteTracker
    var onLoad: (@Sendable () async -> Void)?

    func loadData() async throws -> Data? {
        tracker.record(.loaded(index))
        await onLoad?()
        return tracker.tracked(data, index: index)
    }
}

/// A temporary staging root for a test that reaches `importPhotos` (pklnx/dokumentum-legacy#73, item 2): `<tmp>/DokumentumTests-<UUID>`,
/// never `<tmp>/PhotoImport`. The test removes it (`defer { root.remove() }`): the app's test target has no
/// `makeTemporaryDirectory()` (`testing.md`, "Temporary folders").
final class TestStagingRoot: Sendable {
    let url: URL
    private let made = Mutex<[URL]>([])
    private let writes = Mutex<[(index: Int, onMainThread: Bool)]>([])

    init() {
        url = FileManager.default.temporaryDirectory.appending(
            path: "DokumentumTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// Pick folders under this root (or under `root`), written with `write` after the write is recorded.
    func factory(
        root: URL? = nil, write: @escaping StagingFolder.Writer = StagingFolder.atomicWriter
    ) -> PhotoStaging.Factory {
        let root = root ?? url
        return { [self] in
            let folder = try StagingFolder(root: root) { data, file in
                self.writes.withLock { $0.append((Int(file.lastPathComponent) ?? -1, Thread.isMainThread)) }
                try write(data, file)
            }
            made.withLock { $0.append(folder.url) }
            return folder
        }
    }

    /// The pick folders made so far, in order.
    var madeFolders: [URL] { made.withLock { $0 } }
    /// The writes so far: the photo's index (its file name) and whether it ran on the main thread.
    var recordedWrites: [(index: Int, onMainThread: Bool)] { writes.withLock { $0 } }

    /// The names of the pick folders under the root now.
    var folderNames: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []).sorted()
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    func remove() { try? FileManager.default.removeItem(at: url) }

    /// The PDF build root of every `DocumentImporter` the app's tests make (pklnx/dokumentum-legacy#451), never `<tmp>/PDFBuild`. Each import
    /// removes its own build folder in it; the root itself goes when the test process exits, like the folders of
    /// Core's `makeTemporaryDirectory()`.
    static let build: TestStagingRoot = {
        let root = TestStagingRoot()
        atexit { TestStagingRoot.build.remove() }
        return root
    }()
}
