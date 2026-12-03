import DokumentumCore
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCoreTestSupport

/// What an `SQLLog.Recording` keeps (pklnx/dokumentum-legacy#221). It reads the log by an activity of its own, so the read stays cheap
/// however long the log has grown; these tests are what notice if that loses or adds statements. A statement of the
/// recording's thread between its start and `statements()` is in it; one of that thread before the start, one of
/// another thread meanwhile, and one of work the recording thread dispatched to a queue (which carries the
/// activity) are not. Two recordings never overlap on one thread. `swift test` only (`SQLLog.isReadable`).
///
/// The log is on or off for a whole process (pklnx/dokumentum-legacy#275), so "off" cannot be shown next to these tests: the canary that
/// the first recording runs is tested for what it records here, and its verdict on an empty recording apart.
///
/// Each session runs its recordings on a thread of its own (`onRecordingThread` below): the session blocks that
/// thread while other threads fetch around it, which must not be a thread of the cooperative pool (pklnx/dokumentum-legacy#164), and it
/// stays on it across its one suspension — the read, which runs on a thread of its own again (pklnx/dokumentum-legacy#420), after which
/// the session returns to its executor's thread. The canary's two tests stay on `TestSupport.onOwnThread`: the
/// canary and `Recording.init()` are synchronous. The expectations come after the session, outside that thread.
///
/// Scope of what is recorded: synchronous work on one thread only (reads and writes); it does not record other
/// threads.
struct SQLLogTests {
    struct Timeout: Error {}

    /// Waits on the recording's own thread for work that does not wait for anything; the timeout is the safety
    /// net only.
    static func waitOnOwnThread(_ start: (@escaping @Sendable () -> Void) -> Void) throws {
        let done = DispatchSemaphore(value: 0)
        start { done.signal() }
        guard done.wait(timeout: .now() + 60 * TestSupport.timeoutScale) == .success else { throw Timeout() }
    }

    /// Runs a recording session on a thread of its own: a task executor's one thread, for the whole session
    /// (`OwnThreadExecutor`). The session blocks that thread (`waitOnOwnThread`), so the thread must not be one
    /// of the cooperative pool (pklnx/dokumentum-legacy#164), and the session keeps it across its one suspension: `statements()` awaits
    /// a read that runs on a thread of its own (pklnx/dokumentum-legacy#420), and a task with an executor preference returns to its
    /// executor when it resumes (pklnx/dokumentum-legacy#288). One executor per call — its thread lives as long as the process ("make
    /// one per test", `OwnThreadExecutor`) — and the caller suspends until the session ends.
    private static func onRecordingThread<T: Sendable>(
        _ session: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withTaskExecutorPreference(TestSupport.OwnThreadExecutor(name: "SQLLogTests.recording")) {
            try await session()
        }
    }

    static func names(_ statements: [String], _ table: String) -> Bool {
        statements.contains { SQLLog.statement($0, names: table) }
    }

    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func aRecordingKeepsOnlyItsThreadsStatementsFromItsStart() async throws {
        let container = try TestSupport.makeContainer()
        let statements = try await Self.onRecordingThread { () throws -> [String] in
            let context = ModelContext(container)
            _ = try context.fetch(FetchDescriptor<DokumentumCore.Tag>())  // before the start
            let recording = try SQLLog.Recording()
            try Self.waitOnOwnThread { done in
                Thread {
                    _ = try? ModelContext(container).fetch(FetchDescriptor<DocumentType>())
                    done()
                }.start()
            }
            _ = try context.fetch(FetchDescriptor<Correspondent>())
            return try await recording.statements()
        }

        #expect(Self.names(statements, "ZCORRESPONDENT"), "\(statements)")
        #expect(!Self.names(statements, "ZTAG"), "before the start: \(statements)")
        #expect(!Self.names(statements, "ZDOCUMENTTYPE"), "another thread: \(statements)")
    }

    /// Work dispatched from the recording thread carries the recording's activity (through the dispatch voucher),
    /// so only the thread check keeps its statements out (review B1 of pklnx/dokumentum-legacy#228).
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func workDispatchedFromTheRecordingThreadIsNotRecorded() async throws {
        let container = try TestSupport.makeContainer()
        let queue = DispatchQueue(label: "SQLLogTests.dispatched")
        let statements = try await Self.onRecordingThread { () throws -> [String] in
            let context = ModelContext(container)
            let recording = try SQLLog.Recording()
            try Self.waitOnOwnThread { done in
                queue.async {
                    _ = try? ModelContext(container).fetch(FetchDescriptor<DocumentType>())
                    done()
                }
            }
            _ = try context.fetch(FetchDescriptor<Correspondent>())
            return try await recording.statements()
        }

        #expect(Self.names(statements, "ZCORRESPONDENT"), "\(statements)")
        #expect(!Self.names(statements, "ZDOCUMENTTYPE"), "dispatched to a queue: \(statements)")
    }

    /// A second recording while one runs on the same thread throws, and so does the first one's `statements()`:
    /// the first would miss the second's statements without notice (review N1 of pklnx/dokumentum-legacy#228). The next recording records
    /// as usual.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func twoRecordingsNeverOverlapOnOneThread() async throws {
        let container = try TestSupport.makeContainer()
        let (inner, outer, next) = try await Self.onRecordingThread {
            () throws -> ((any Error)?, (any Error)?, [String]) in
            let context = ModelContext(container)
            let outer = try SQLLog.Recording()
            var inner: (any Error)?
            do { _ = try SQLLog.Recording() } catch { inner = error }
            _ = try context.fetch(FetchDescriptor<DokumentumCore.Tag>())
            var outerError: (any Error)?
            do { _ = try await outer.statements() } catch { outerError = error }
            let next = try SQLLog.Recording()
            _ = try context.fetch(FetchDescriptor<Correspondent>())
            return (inner, outerError, try await next.statements())
        }

        #expect(inner as? SQLLog.RecordingError == .nested, "\(String(describing: inner))")
        #expect(outer as? SQLLog.RecordingError == .nested, "\(String(describing: outer))")
        #expect(Self.names(next, "ZCORRESPONDENT"), "\(next)")
    }

    /// A recording that is never ended (its test threw before `statements()`) costs the next recording on its
    /// thread, which throws, and no more: the one after records as usual.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func aRecordingNeverEndedFailsOnlyTheNextOneOnItsThread() async throws {
        let container = try TestSupport.makeContainer()
        let (afterTheLeak, later) = try await Self.onRecordingThread {
            () throws -> ((any Error)?, [String]) in
            _ = try SQLLog.Recording()  // never ended
            var afterTheLeak: (any Error)?
            do { _ = try SQLLog.Recording() } catch { afterTheLeak = error }
            let later = try SQLLog.Recording()
            _ = try ModelContext(container).fetch(FetchDescriptor<Correspondent>())
            return (afterTheLeak, try await later.statements())
        }

        #expect(afterTheLeak as? SQLLog.RecordingError == .nested, "\(String(describing: afterTheLeak))")
        #expect(Self.names(later, "ZCORRESPONDENT"), "\(later)")
    }

    /// The canary of the first recording (pklnx/dokumentum-legacy#275) records its fetch where the log is on: an empty canary would
    /// fail every recording of the process with `logOff`.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func theCanaryRecordsItsFetch() async throws {
        let statements = try await TestSupport.onOwnThread { try SQLLog.canaryStatements() }

        #expect(Self.names(statements, "ZCORRESPONDENT"), "\(statements)")
        #expect(throws: Never.self) { try SQLLog.check(statements) }
    }

    /// Only `logOff` is remembered for the process. Any other error of the canary fails that one recording, and
    /// the next recording checks again; a verdict of "on" is remembered, so the canary does not run again.
    @Test func onlyLogOffIsRememberedAndOtherErrorsAreCheckedAgain() throws {
        final class Calls: @unchecked Sendable {
            let lock = NSLock()
            var results: [Result<[String], any Error>]
            var count = 0
            init(_ results: [Result<[String], any Error>]) { self.results = results }
            func next() throws -> [String] {
                lock.lock()
                defer { lock.unlock() }
                count += 1
                guard !results.isEmpty else {
                    Issue.record("the canary ran more often than expected: \(count)")
                    return ["SELECT 1"]
                }
                return try results.removeFirst().get()
            }
        }

        let oneOff = Calls([.failure(SQLLog.RecordingError.markerNotFound), .success(["SELECT 1"])])
        let recovering = SQLLog.LogCheck(canary: oneOff.next)
        #expect(throws: SQLLog.RecordingError.markerNotFound) { try recovering.verify() }
        #expect(throws: Never.self) { try recovering.verify() }
        #expect(throws: Never.self) { try recovering.verify() }
        #expect(oneOff.count == 2, "failure, then success, then remembered: \(oneOff.count)")

        let off = Calls([.success([])])
        let disabled = SQLLog.LogCheck(canary: off.next)
        #expect(throws: SQLLog.RecordingError.logOff) { try disabled.verify() }
        #expect(throws: SQLLog.RecordingError.logOff) { try disabled.verify() }
        #expect(off.count == 1, "logOff is remembered: \(off.count)")
    }

    /// `Recording.init()` consults the check: with `logOff` as its verdict it throws and starts no recording.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func recordingInitConsultsTheCheck() async throws {
        let error = try await TestSupport.onOwnThread { () -> (any Error)? in
            let check = SQLLog.LogCheck(canary: { [] })
            return SQLLog.LogCheck.withCheck(check) {
                do { _ = try SQLLog.Recording() } catch { return error }
                return nil
            }
        }

        #expect(error as? SQLLog.RecordingError == .logOff, "\(String(describing: error))")
    }

    /// A nested `withCheck` puts the outer override back when it ends, and the thread has none after the outer one.
    @Test func nestedOverridesAreRestored() async throws {
        let (restored, cleared) = await TestSupport.onOwnThread { () -> (Bool, Bool) in
            let outer = SQLLog.LogCheck(canary: { [] })
            let inner = SQLLog.LogCheck(canary: { [] })
            let restored = SQLLog.LogCheck.withCheck(outer) {
                SQLLog.LogCheck.withCheck(inner) {}
                return SQLLog.logCheck === outer
            }
            return (restored, SQLLog.logCheck === SQLLog.LogCheck.shared)
        }

        #expect(restored, "the outer override is back after the inner one")
        #expect(cleared, "no override is left after the outer one")
    }

    /// A canary without a statement means the log is off for the process, and the error names the cause.
    @Test func anEmptyCanaryMeansTheLogIsOff() {
        #expect(throws: SQLLog.RecordingError.logOff) { try SQLLog.check([]) }
        #expect("\(SQLLog.RecordingError.logOff)".contains("before SQLLog.enable()"))
    }

    /// A window without its marker is incomplete, whatever its statements show. The unified log evicts a
    /// level head first, so a missing marker means the head is gone and a surviving statement cannot
    /// show what ran before the cut — a test that asserts a statement does not run could pass without
    /// it. The marker is written at the statements' own `info` level, so it goes exactly when the head
    /// goes (pklnx/dokumentum-legacy#409, B1 of pklnx/dokumentum-legacy#411's review). Synthetic entries, because the real channel cannot be made to
    /// evict one on purpose; the full-run proof is in pklnx/dokumentum-legacy#409 and pklnx/dokumentum-legacy#411.
    @Test func aWindowWithoutItsMarkerIsIncompleteEvenWithStatements() {
        #expect(throws: SQLLog.RecordingError.markerNotFound) {
            try SQLLog.statements(
                from: [
                    SQLLog.CapturedEntry(
                        subsystem: "com.apple.coredata", category: "sql",
                        message: "CoreData: sql: SELECT 0, t0.Z_PK FROM ZCORRESPONDENT t0", thread: 7)
                ],
                marker: "SQLLog recording evicted", thread: 7)
        }
    }

    /// A window that ran no SQL is healthy with its marker alone: a test that asserts nothing happens
    /// has its evidence (pklnx/dokumentum-legacy#409).
    @Test func aMarkerAloneIsAHealthyQuietWindow() throws {
        let statements = try SQLLog.statements(
            from: [
                SQLLog.CapturedEntry(
                    subsystem: SQLLog.markerSubsystem, category: "sqllog",
                    message: "SQLLog recording kept", thread: 7)
            ],
            marker: "SQLLog recording kept", thread: 7)

        #expect(statements.isEmpty)
    }

    /// The thread filter keeps another thread's statements out of this window: the read keeps every
    /// entry of the activity (work dispatched from the recording's thread carries the activity too),
    /// and this filter is the one that runs (N3 of pklnx/dokumentum-legacy#411's review).
    @Test func anotherThreadsStatementsAreNotThisWindows() throws {
        let statements = try SQLLog.statements(
            from: [
                SQLLog.CapturedEntry(
                    subsystem: SQLLog.markerSubsystem, category: "sqllog",
                    message: "SQLLog recording kept", thread: 7),
                SQLLog.CapturedEntry(
                    subsystem: "com.apple.coredata", category: "sql",
                    message: "CoreData: sql: SELECT 1", thread: 8),
            ],
            marker: "SQLLog recording kept", thread: 7)

        #expect(statements.isEmpty)
    }

    /// The detection of the strict pool accepts what libdispatch itself accepts, measured value by value
    /// on this OS (the probe of pklnx/dokumentum-legacy#423, N4 — a value turned the pool narrow or it did not; ~50 values). The
    /// exact words in any case mix, then the numbers a C `strtoll` would read; everything else, however
    /// plausible, leaves the pool wide.
    @Test func strictPoolValuesMatchWhatLibdispatchAccepts() {
        // The exact words: YES, TRUE and the bare Y, in any case mix.
        for value in ["1", "YES", "yes", "Yes", "yEs", "TRUE", "true", "True", "y", "Y"] {
            #expect(SQLLog.isStrictPoolValue(value), "[\(value)] should narrow the pool")
        }
        // Numbers: any non-zero value, however written — a sign, a leading zero, trailing junk, spaces,
        // digits past Int64's range (a strtoll clamps those, still non-zero).
        for value in ["2", "42", "-1", "+1", "01", "1.5", "-1.5", "1x", " 1", "1 ", "9999999999999999999999"] {
            #expect(SQLLog.isStrictPoolValue(value), "[\(value)] should narrow the pool")
        }
        // Zero in every spelling, and numbers that parse no digit at all.
        for value in ["0", "00", "-0", "+0", "0 ", " 0", "0abc", "0x1", "+-", "-", "+", "+-1"] {
            #expect(!SQLLog.isStrictPoolValue(value), "[\(value)] should leave the pool wide")
        }
        // Everything else: unset, empty, the off words, junk — even the on words with spaces around them
        // (the words are matched exactly) or a letter short (T alone is no TRUE, Y is).
        for value in [
            nil, "", "NO", "no", "FALSE", "false", "garbage", "on", "yes1", "true1", "  YES  ", "yes sir",
            "yellow", "y1", "t", "T", "n", "N", "f", "F",
        ] {
            #expect(!SQLLog.isStrictPoolValue(value), "[\(value ?? "unset")] should leave the pool wide")
        }
    }

    /// The counter-proof of the off-pool read (pklnx/dokumentum-legacy#420): while a window's read runs under the strict pool, the
    /// one cooperative thread is free — another task of the same pool gets its turn before the read ends. A
    /// read that ran on the caller's pool thread instead (the state before pklnx/dokumentum-legacy#420: 48 reads turned the strict
    /// pool's one thread into a serial tail, 426 s and 546 s of test phase) holds that thread, so nothing
    /// else runs until the read ends: the probe's turn comes after the read's, and this test fails there. The
    /// evidence is the order of two turns, pinned by a list, not a clock.
    ///
    /// The window's work runs in a task of the pool, as the suites that use `SQLLog` run it, and it fires the
    /// signal between the fetch and the read, so the probe wakes while the read is in flight. The probe is a
    /// task of the same pool waiting for that signal; its turn after it is the pool's freedom made visible.
    ///
    /// The test runs only under the strict pool (`enabled(if:)` below, pklnx/dokumentum-legacy#423 review N3). There the read runs
    /// off the pool (`SQLLog.isCooperativePoolStrict`), and the check discriminates: *with the conditional
    /// dropped — `statements()` reading in place (`readEntries(of:)`) instead of starting the off-pool
    /// `WindowRead` — this test fails, the probe after the read.* On a pool as wide as the CPUs the read
    /// runs in place on the caller's thread anyway, so the probe's turn proves nothing — and it is not even
    /// guaranteed: every other pool thread may be busy in its own in-place read, the probe waits for one,
    /// its turn comes after the window's read, and the order check fails on a healthy tree. That is a race,
    /// not evidence, so the test does not run there.
    ///
    /// The read's cost is the enumerator's setup, about 1 s even at a few hundred entries (pklnx/dokumentum-legacy#412), so the probe —
    /// one resumed continuation — has its turn well inside the read. `waitForEnd` bounds the window task: a read
    /// that never ends fails the test instead of hanging it, with a bound above the worst read measured in a full
    /// run (37 s, pklnx/dokumentum-legacy#411's review).
    @Test(
        .enabled(
            if: SQLLog.isReadable && SQLLog.isCooperativePoolStrict,
            """
            Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29); the probe needs the one-thread \
            pool: on a wide pool the read runs in place anyway, and the probe can wait behind every other \
            pool thread's in-place read — a race, not evidence (pklnx/dokumentum-legacy#423 N3)
            """))
    func aWindowReadLeavesTheCooperativePoolFree() async throws {
        let container = try TestSupport.makeContainer()
        let atRead = TestSignal()
        let turns = Mutex<[String]>([])

        // The probe: a task of the pool, waiting for the window's signal; its turn after the signal is the
        // evidence. Detached, so it runs on the pool whatever task the test function itself runs on.
        let probe = Task.detached { () async -> Bool in
            guard await atRead.wait(for: 1, timeout: .seconds(60)) else { return false }
            turns.withLock { $0.append("probe") }
            return true
        }
        // The window's work, as the suites that use `SQLLog` run it: one task on the pool, synchronous work on
        // one thread, then the awaited read.
        let window = Task.detached { () throws -> [String] in
            let context = ModelContext(container)
            let recording = try SQLLog.Recording()
            _ = try context.fetch(FetchDescriptor<Correspondent>())
            atRead.fire()  // the read is in flight from here
            let statements = try await recording.statements()
            turns.withLock { $0.append("read") }
            return statements
        }

        let readEnded = await TestSupport.waitForEnd(of: window, timeout: .seconds(120), "the read did not end")
        #expect(readEnded)
        let statements = try await window.value
        #expect(Self.names(statements, "ZCORRESPONDENT"), "\(statements)")
        #expect(await probe.value, "the probe did not run")
        let order = turns.withLock { $0 }
        #expect(order == ["probe", "read"], "\(order)")
    }
}
