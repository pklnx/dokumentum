import DokumentumCore
import Foundation
import Synchronization

/// Sees how many photos' bytes are alive at once (pklnx/dokumentum-legacy#73, item 2): each read hands out a copy whose deallocator runs
/// when the last reference to those bytes goes, also one ImageIO keeps through its CFData bridge. The log records
/// `read(i)` when the bytes are handed out and `released(i)` when the deallocator runs. A copy of this helper is in
/// `DokumentumTests` (the app's test target does not see Core's test files).
final class ByteTracker: Sendable {
    enum Event: Equatable, Sendable {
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
    /// How often photo `index` was read.
    func reads(of index: Int) -> Int { log.filter { $0 == .read(index) }.count }

    /// A tracked copy of `data` (not empty: empty bytes have no storage to track).
    func tracked(_ data: Data, index: Int) -> Data {
        precondition(data.count > 16, "too small to track: Data keeps small bytes inline")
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

/// A source whose reads the tracker sees. `onRead(n)` runs before the `n`-th read (0-based) hands out its bytes;
/// it may throw.
struct TrackedImageBytes: ImageBytesSource {
    let index: Int
    let data: Data
    let tracker: ByteTracker
    var onRead: (@Sendable (_ read: Int) throws -> Void)?

    func read() throws -> Data {
        try onRead?(tracker.reads(of: index))
        return tracker.tracked(data, index: index)
    }
}
