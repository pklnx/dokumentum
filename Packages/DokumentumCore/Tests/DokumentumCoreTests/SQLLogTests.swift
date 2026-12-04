import DokumentumCore
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing
import os.activity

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

    // MARK: A refused read is retried, and only that (#43)
    //
    // Synthetic: the reader is injected, so no logd is needed and these run in the Default plan too. The real
    // `nilError` cannot be created in Swift; the refusal is an `NSError` of its domain and code 0, thrown through
    // the one default classifier (`SQLLog.isLogdRefusal`, whose comment holds the probe of the real error). The
    // domain is spelled out here on purpose, not taken from `SQLLog.refusalDomain`: a changed constant must fail.
    // Their report lines go to a collecting closure, never to standard error, so a gate log's
    // `grep 'SQLLog: logd refused'` shows real refusals only (D1 of the plan's delta review).

    static let refusal = NSError(domain: "Foundation._GenericObjCError", code: 0)

    /// Stands for the pause between attempts: records the attempt that was refused and the thread it ran on,
    /// and returns at once, so no test sleeps.
    final class Pauses: @unchecked Sendable {
        private let lock = NSLock()
        private var attempts: [Int] = []
        private var threads: [String] = []
        func pause(_ attempt: Int) {
            lock.withLock {
                attempts.append(attempt)
                threads.append(Thread.current.name ?? "")
            }
        }
        var all: [Int] { lock.withLock { attempts } }
        var threadNames: [String] { lock.withLock { threads } }
    }

    struct OtherFailure: Error {}

    /// Counts a reader's calls and refuses its first `refusals` calls, then answers `entries`.
    final class Reader: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private var threads: [String] = []
        private let refusals: Int
        private let entries: [SQLLog.CapturedEntry]
        private let failure: (any Error)?

        init(refusals: Int, entries: [SQLLog.CapturedEntry] = [], failure: (any Error)? = nil) {
            self.refusals = refusals
            self.entries = entries
            self.failure = failure
        }

        var callCount: Int { lock.withLock { calls } }
        var threadNames: [String] { lock.withLock { threads } }

        func read(_ activity: os_activity_id_t) throws -> [SQLLog.CapturedEntry] {
            let call = lock.withLock {
                calls += 1
                threads.append(Thread.current.name ?? "")
                return calls
            }
            if let failure { throw failure }
            if call <= refusals { throw SQLLogTests.refusal }
            return entries
        }
    }

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: String) { lock.withLock { stored.append(line) } }
        var all: [String] { lock.withLock { stored } }
    }

    static func window(marker: String, thread: UInt64, statements: [String]) -> [SQLLog.CapturedEntry] {
        [SQLLog.CapturedEntry(subsystem: SQLLog.markerSubsystem, category: "sqllog", message: marker, thread: thread)]
            + statements.map {
                SQLLog.CapturedEntry(
                    subsystem: SQLLog.sqlSubsystem, category: "sql", message: "CoreData: sql: " + $0, thread: thread)
            }
    }

    @Test func aRefusedReadIsRetriedAndThenPasses() throws {
        let entries = Self.window(marker: "m", thread: 7, statements: ["SELECT 1"])
        let reader = Reader(refusals: 1, entries: entries)
        let lines = Lines()
        let pauses = Pauses()

        let result = try SQLLog.readRetryingRefusals(of: 1, report: lines.add, pause: pauses.pause, read: reader.read)

        #expect(result.map { $0.message } == entries.map { $0.message })
        #expect(reader.callCount == 2)
        #expect(pauses.all == [1], "one pause, after the first refusal: \(pauses.all)")
        #expect(lines.all.count == 1, "\(lines.all)")
        #expect(lines.all.first?.contains("SQLLog: logd refused a log read") == true, "\(lines.all)")
        #expect(lines.all.first?.contains("attempt 1 of 5") == true, "\(lines.all)")
        #expect(lines.all.first?.contains("reads in flight") == true, "\(lines.all)")
    }

    @Test func aReadRefusedOnEveryAttemptFailsNamingLogd() {
        let reader = Reader(refusals: .max)
        let lines = Lines()
        let pauses = Pauses()

        var thrown: (any Error)?
        do {
            _ = try SQLLog.readRetryingRefusals(of: 1, report: lines.add, pause: pauses.pause, read: reader.read)
        } catch { thrown = error }

        #expect(thrown as? SQLLog.RecordingError == .logRefused(attempts: 5), "\(String(describing: thrown))")
        #expect(thrown as? SQLLog.RecordingError != .markerNotFound)
        #expect(reader.callCount == 5)
        #expect(lines.all.count == 5, "\(lines.all)")
        #expect(pauses.all == [1, 2, 3, 4], "a pause after each refusal but the last: \(pauses.all)")
        let description = "\(String(describing: thrown))"
        #expect(description.contains("logd") && description.contains("nilError"), "\(description)")
    }

    /// A refusal retried, then a window that ran SQL but not the statement the test forbids or expects: the
    /// statements come back as they are, without it, so the test that expects it still fails. The retry
    /// invents nothing; a retry that ends without the marker is `markerNotFound`.
    @Test func aMissingStatementStillFails() async throws {
        let lines = Lines()
        let pauses = Pauses()
        let loss = Lines()
        let (statements, calls, noMarker, noMarkerCalls) = try await Self.onRecordingThread {
            () async throws -> ([String], Int, (any Error)?, Int) in
            let recording = try SQLLog.Recording(checkingLog: false)
            let marker = recording.marker
            let thread = recording.thread
            let reader = Reader(
                refusals: 1, entries: Self.window(marker: marker, thread: thread, statements: ["SELECT 0 FROM ZTAG t0"])
            )
            let statements = try await recording.statements(read: reader.read, report: lines.add, pause: pauses.pause)

            let other = try SQLLog.Recording(checkingLog: false)
            let bare = Reader(
                refusals: 1,
                entries: [
                    SQLLog.CapturedEntry(
                        subsystem: SQLLog.sqlSubsystem, category: "sql", message: "CoreData: sql: SELECT 1",
                        thread: other.thread)
                ])
            var thrown: (any Error)?
            do {
                _ = try await other.statements(
                    read: bare.read, report: lines.add, pause: pauses.pause, reportLoss: loss.add)
            } catch {
                thrown = error
            }
            return (statements, reader.callCount, thrown, bare.callCount)
        }

        #expect(!statements.contains { $0.contains("FROM ZDOCUMENT t0") }, "\(statements)")
        #expect(statements == ["SELECT 0 FROM ZTAG t0"], "\(statements)")
        #expect(calls == 2)
        #expect(noMarker as? SQLLog.RecordingError == .markerNotFound, "\(String(describing: noMarker))")
        #expect(noMarkerCalls == 2, "one refusal, then one read without the marker")
        #expect(lines.all.count == 2, "\(lines.all)")
    }

    @Test func markerNotFoundIsNeverRetried() async throws {
        let lines = Lines()
        let pauses = Pauses()
        let loss = Lines()
        let (error, calls) = try await Self.onRecordingThread { () async throws -> ((any Error)?, Int) in
            let recording = try SQLLog.Recording(checkingLog: false)
            let thread = recording.thread
            // Statements only: the entries carry no marker of any kind.
            let reader = Reader(
                refusals: 0,
                entries: Self.window(marker: "", thread: thread, statements: ["SELECT 1"]).dropFirst().map { $0 })
            var thrown: (any Error)?
            do {
                _ = try await recording.statements(
                    read: reader.read, report: lines.add, pause: pauses.pause, reportLoss: loss.add)
            } catch {
                thrown = error
            }
            return (thrown, reader.callCount)
        }

        #expect(error as? SQLLog.RecordingError == .markerNotFound, "\(String(describing: error))")
        #expect(calls == 1)
        #expect(lines.all.isEmpty, "\(lines.all)")
        #expect(pauses.all.isEmpty, "\(pauses.all)")
    }

    // The marker-loss line (pklnx/dokumentum#46). Its writer is injected (`reportLoss`), so these tests collect the
    // line and nothing reaches standard error: a gate log's `grep 'SQLLog: marker not found'` shows real losses only.

    /// Runs one recording whose reader gives `entries(marker, thread)` after `refusals` refusals; returns what the
    /// recording threw, the lines written for a lost marker and for a refusal, and the reader's calls.
    private static func lossRun(
        refusals: Int, refusesForever: Bool = false,
        entries: @escaping @Sendable (String, UInt64) -> [SQLLog.CapturedEntry]
    ) async throws -> (thrown: (any Error)?, loss: [String], refusals: [String], calls: Int, statements: [String]) {
        let loss = Lines()
        let refused = Lines()
        let pauses = Pauses()
        let result = try await onRecordingThread {
            () async throws -> ((any Error)?, Int, [String]) in
            let recording = try SQLLog.Recording(checkingLog: false)
            let reader = Reader(
                refusals: refusesForever ? .max : refusals,
                entries: entries(recording.marker, recording.thread))
            var thrown: (any Error)?
            var statements: [String] = []
            do {
                statements = try await recording.statements(
                    read: reader.read, report: refused.add, pause: pauses.pause, reportLoss: loss.add)
            } catch { thrown = error }
            return (thrown, reader.callCount, statements)
        }
        return (result.0, loss.all, refused.all, result.1, result.2)
    }

    @Test func aLostMarkerWritesOneLineWithEachField() async throws {
        let name = try #require(SQLLog.currentTestName, "a test of Swift Testing has a name")
        let run = try await Self.lossRun(refusals: 0) { _, thread in
            // Statements only: no marker.
            Self.window(marker: "", thread: thread, statements: ["SELECT 1"]).dropFirst().map { $0 }
        }

        #expect(run.thrown as? SQLLog.RecordingError == .markerNotFound, "\(String(describing: run.thrown))")
        #expect(run.loss.count == 1, "\(run.loss)")
        let pattern = "^SQLLog: marker not found, window_age_ms=\\d+ reads_in_flight=\\d+ attempt=1 test="
        let line = run.loss.first ?? ""
        #expect(line.range(of: pattern, options: .regularExpression) != nil, "\(line)")
        #expect(line.hasSuffix(" test=" + name), "\(line) / \(name)")
        #expect(name.contains("aLostMarkerWritesOneLineWithEachField"), "\(name)")
        #expect(run.refusals.isEmpty, "the refusal sink stays empty: \(run.refusals)")
    }

    /// The line belongs to the attempt whose entries lacked the marker: a read refused once and then without the
    /// marker is attempt 2. A synthetic window takes microseconds, so the age floors to 0 ms and only the attempt
    /// number tells the attempts apart; the age and the count are stored by the same statement.
    @Test func theLineBelongsToTheLastAttempt() async throws {
        let run = try await Self.lossRun(refusals: 1) { _, thread in
            Self.window(marker: "", thread: thread, statements: ["SELECT 1"]).dropFirst().map { $0 }
        }

        #expect(run.thrown as? SQLLog.RecordingError == .markerNotFound, "\(String(describing: run.thrown))")
        #expect(run.calls == 2)
        #expect(run.loss.count == 1, "\(run.loss)")
        #expect(run.loss.first?.contains(" attempt=2 ") == true, "\(run.loss)")
        #expect(run.refusals.count == 1, "the one refusal is reported on its own sink: \(run.refusals)")
    }

    @Test func markerLossLineFormat() {
        #expect(
            SQLLog.markerLossLine(ageMs: 66900, inFlight: 12, attempt: 3, test: "Suite.fn(label:)")
                == "SQLLog: marker not found, window_age_ms=66900 reads_in_flight=12 attempt=3 test=Suite.fn(label:)")
        #expect(
            SQLLog.markerLossLine(ageMs: 0, inFlight: 1, attempt: 1, test: nil)
                == "SQLLog: marker not found, window_age_ms=0 reads_in_flight=1 attempt=1 test=unknown")
        // A box never filled keeps the same field order (D2 of the plan's delta review).
        #expect(
            SQLLog.AttemptBox().lossLine(windowStart: ContinuousClock.now).hasPrefix(
                "SQLLog: marker not found, window_age_ms=0 reads_in_flight=0 attempt=0 test="))
    }

    @Test func noLineOnASuccessfulWindowOrARefusal() async throws {
        let ok = try await Self.lossRun(refusals: 0) { marker, thread in
            Self.window(marker: marker, thread: thread, statements: ["SELECT 1"])
        }
        #expect(ok.thrown == nil, "\(String(describing: ok.thrown))")
        #expect(ok.statements == ["SELECT 1"], "\(ok.statements)")
        #expect(ok.loss.isEmpty, "\(ok.loss)")

        let refused = try await Self.lossRun(refusals: 0, refusesForever: true) { _, _ in [] }
        #expect(
            refused.thrown as? SQLLog.RecordingError == .logRefused(attempts: 5),
            "\(String(describing: refused.thrown))"
        )
        #expect(refused.refusals.count == 5, "\(refused.refusals)")
        #expect(refused.loss.isEmpty, "\(refused.loss)")
    }

    @Test func aDifferentErrorIsNotRetried() {
        let others: [any Error] = [OtherFailure(), NSError(domain: NSCocoaErrorDomain, code: 0)]
        for other in others {
            let reader = Reader(refusals: 0, failure: other)
            let lines = Lines()
            let pauses = Pauses()
            var thrown: (any Error)?
            do {
                _ = try SQLLog.readRetryingRefusals(of: 1, report: lines.add, pause: pauses.pause, read: reader.read)
            } catch {
                thrown = error
            }

            #expect(reader.callCount == 1, "\(other)")
            #expect(
                thrown.map { ($0 as NSError).domain == (other as NSError).domain } == true,
                "propagated unchanged: \(String(describing: thrown))")
            #expect(lines.all.isEmpty, "\(lines.all)")
            #expect(pauses.all.isEmpty, "\(pauses.all)")
        }
    }

    @Test func theDefaultClassifierRecognisesOnlyTheBridgedNilError() {
        let accepted: [any Error] = [
            NSError(domain: "Foundation._GenericObjCError", code: 0),
            NSError(domain: "Foundation._GenericObjCError", code: 0, userInfo: [:]),
        ]
        for error in accepted { #expect(SQLLog.isLogdRefusal(error), "\(error)") }

        let rejected: [any Error] = [
            NSError(domain: "Foundation._GenericObjCError", code: 1),
            NSError(domain: "Foundation._GenericObjCError", code: 0, userInfo: [NSLocalizedDescriptionKey: "x"]),
            NSError(domain: NSCocoaErrorDomain, code: 0),
            OtherFailure(),
            CocoaError(.fileNoSuchFile),
        ]
        for error in rejected { #expect(!SQLLog.isLogdRefusal(error), "\(error)") }
    }

    /// The backoff, spelled out here on purpose (not taken from the constants: a changed schedule must fail):
    /// 0.5, 1, 2 and 4 s, each stretched by up to half, so 7.5 s plain and 11.25 s at most in all; it grows, it
    /// is never zero, and there is one more attempt than pauses.
    @Test func theBackoffGrowsAndIsBounded() {
        let plain = (1...4).map { SQLLog.refusalPause(afterAttempt: $0, jitter: 0) }
        let longest = (1...4).map { SQLLog.refusalPause(afterAttempt: $0, jitter: 1) }
        #expect(plain == [0.5, 1, 2, 4], "\(plain)")
        #expect(longest == [0.75, 1.5, 3, 6], "\(longest)")
        #expect(longest.reduce(0, +) == 11.25)
        #expect(SQLLog.maxRefusalWait == 11.25, "\(SQLLog.maxRefusalWait)")
        #expect(SQLLog.refusalAttempts == 5)
        // A jitter outside 0..<1 or an attempt outside the schedule stays inside the bound.
        #expect(SQLLog.refusalPause(afterAttempt: 99, jitter: 7) == 6)
        #expect(SQLLog.refusalPause(afterAttempt: 0, jitter: -3) == 0.5)
    }

    @Test func theRetryRunsOnTheReadsOwnThread() async throws {
        let entries = Self.window(marker: "m", thread: 7, statements: ["SELECT 1"])
        let reader = Reader(refusals: 1, entries: entries)
        let lines = Lines()
        let pauses = Pauses()

        let window = SQLLog.WindowRead(of: 1, read: reader.read, report: lines.add, pause: pauses.pause)
        let result = try await window.entries()

        #expect(result.count == entries.count)
        #expect(reader.threadNames == ["SQLLog.read", "SQLLog.read"], "\(reader.threadNames)")
        #expect(pauses.threadNames == ["SQLLog.read"], "the pause runs on the read's thread: \(pauses.threadNames)")
        #expect(lines.all.count == 1, "\(lines.all)")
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
