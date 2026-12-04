import DokumentumCore
import Foundation
import OSLog
import SwiftData
import Synchronization
import Testing
import os.activity

/// The SQL statements Core Data runs, read back from this process's unified log: the automated evidence that
/// a fetch does not touch a table (pklnx/dokumentum-legacy#2, DW4). Core Data logs each statement under the subsystem
/// `com.apple.coredata`, category `sql`, while the user default `com.apple.CoreData.SQLDebug` is at least 1.
///
/// **Core Data reads the setting once per process, when the first persistent container or store is created**
/// (measured on pklnx/dokumentum-legacy#275: an `NSPersistentContainer` created before `enable()`, even one that never loads a store,
/// leaves the log off for every later store; creating a managed object model alone does not). The container
/// helpers of `TestSupport` call `enable()` first; **a test that creates any Core Data container another way
/// calls `SQLLog.enable()` before it.** A recording cannot tell "the log is off" from "no SQL ran", so a
/// recording checks the log with a canary, until a check reaches a verdict, and throws
/// `RecordingError.logOff` if it is off (`LogCheck`).
///
/// Tests run in parallel, and other tests' stores log too. So a recording keeps only the statements of the
/// thread that started it: record synchronous work only — nothing awaited between `init()` and
/// `statements()` — so it stays on one thread. If the work ran on another thread, the recording is empty, and
/// a test that expects a statement fails instead of passing without evidence. **Scope: synchronous work on one
/// thread only (reads and writes); it does not record other threads.** A test must not rely on it for work
/// that another thread does.
///
///     let recording = try SQLLog.Recording()
///     _ = try DocumentListQuery.fetch(.all, in: context)
///     let statements = try await recording.statements()
public enum SQLLog {
    /// Whether this process can record Core Data's SQL. Measured on macOS 27.2 with Xcode 27.2 (pklnx/dokumentum-legacy#29): under
    /// `swift test` (`swiftpm-testing-helper`) the statements are in the process's log; in the `xctest` runner
    /// that `xcodebuild test` starts, Core Data logs no statement at all, even with
    /// `-com.apple.CoreData.SQLDebug 1` on its command line and the default reading 1. Tests that need the SQL
    /// are enabled only where it can be read, so they are evidence there and skipped, not passed, elsewhere.
    public static var isReadable: Bool {
        ProcessInfo.processInfo.processName == "swiftpm-testing-helper"
    }

    /// Turns on Core Data's SQL log for the rest of this process. The value goes into the volatile argument
    /// domain, as `-com.apple.CoreData.SQLDebug 1` on the command line would, and never into a preferences file.
    public static func enable() {
        let defaults = UserDefaults.standard
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["com.apple.CoreData.SQLDebug"] = 1
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// The statements of one thread while the recording runs: from `init()` to `statements()`.
    ///
    /// **Why an activity (pklnx/dokumentum-legacy#221), and where the read's cost is (pklnx/dokumentum-legacy#412).** A read of the process's
    /// whole log cost 5 to 6 s late in a `DokumentumCoreTests` run — every test's store logs its SQL,
    /// so the log holds about 130 000 entries there, and with the one-thread pool of the strict-pool
    /// step 40 such reads held the pool for 231 s of a 242 s run (measured on this Mac). The recording
    /// therefore runs in an `os_activity` of its own, and the read asks the log for that activity's
    /// entries only. That bounds what a read *returns* — the window's own entries — but not what it
    /// *costs*: the cost is the enumerator the store sets up over the log, and it grows with the log
    /// however the read is narrowed. Measured (pklnx/dokumentum-legacy#412, at 400 000 entries in a filtered run): the
    /// enumerator setup costs about 1 s at a few hundred entries and about 2.7 µs more per entry the
    /// log holds — the walk itself is 2 to 12 ms — and neither a start position, a subsystem or
    /// thread predicate, a fresh store, nor a reversed walk changes it. The 4 to 37 s of pklnx/dokumentum-legacy#411's
    /// review at a full run's about a million entries (pklnx/dokumentum-legacy#409 measured 5 to 22 s) is that setup; that
    /// the late-run outliers are a logd busy filing the run's own stream is a conjecture, not
    /// measured.
    ///
    /// **Where the read runs (pklnx/dokumentum-legacy#420).** The read blocks its thread for that whole cost, waiting for
    /// logd, so where it runs decides what it holds: on the cooperative pool, where every task of the
    /// test process runs, a thread held by a read is gone for all of them. The strict-pool run of
    /// pklnx/dokumentum-legacy#399's plan measured the one thread sitting in this read in all 14 samples, 48 reads turning
    /// the run into a serial tail: 426 s and 546 s of test phase, no test passing before 366 s and
    /// 471 s. Under the strict pool `statements()` therefore starts the read on a thread of its own
    /// (`WindowRead`) and suspends, the way `TestSupport.onOwnThread` runs blocking work: the one
    /// pool thread is free while logd answers, and the reads of tests running in parallel overlap.
    /// The read starts where the window ended, on the caller's thread and before the suspension, so
    /// no executor stands between them — a queued start would let the window's head age out of the
    /// log (pklnx/dokumentum-legacy#411's eviction). Elsewhere the read runs in place on the caller's own thread, where it
    /// always ran (`isCooperativePoolStrict`): a pool as wide as the CPUs was never the read's
    /// bottleneck, and its reads leaving the pool at once overloaded logd (`isCooperativePoolStrict`'s
    /// measurements). The one read always in place is the canary's (`LogCheck`): once per process,
    /// early, while the log is small. The window's own contract does not change: `init()` and the work
    /// before `statements()` stay synchronous on the recording's thread; this call is the window's
    /// first suspension, and what follows it needs no particular thread.
    ///
    /// **What pklnx/dokumentum-legacy#412 changed, and what it dropped.** The read keeps, of the activity's entries, only
    /// the subsystems a window consumes (`com.apple.coredata` and the marker's); the pure function
    /// filters the same pair, and every caller consumes only its result. A start position was tried
    /// and dropped: in the probes it did not narrow the enumeration — reads through positions that
    /// should have excluded older markers returned them (14 of 14, pklnx/dokumentum-legacy#419's review; the same held for
    /// a position half a second before the end reading a 15 s window) — and a position fed a clock
    /// of our own can land beyond the log's current end, which crashed the probe process at once
    /// (the log's "since boot" timeline is wall-based, not `mach_continuous_time`; the two run
    /// 2.34 s apart here). So the read uses none. It retries one thing only (#43): a read the store
    /// refuses with the empty `nilError` (`isLogdRefusal`) is repeated, up to 5 attempts in all, each after
    /// a pause (0.5, 1, 2 and 4 s, each stretched by up to half: at most 11.25 s in all), with a fresh store
    /// each time (`readRetryingRefusals`); the fifth refusal fails the recording as `logRefused`. The refusals
    /// come in bursts, with dozens of reads in flight: three immediate attempts failed 10 windows of one gate
    /// run, so an immediate repeat is no retry. A read that returns without its marker is never retried: what a
    /// second read could wait for — entries not yet filed — was not found (one read contained
    /// everything written before it, and entries written after it too), while a window's head lost to
    /// eviction, the one loss pklnx/dokumentum-legacy#409 and pklnx/dokumentum-legacy#411 measured, cannot be waited back; a read that misses its
    /// marker fails at once, and the strict rule stands (`statements(from:marker:thread:)`). A retry
    /// can still end in `markerNotFound`: a late attempt can lose the window's head (measured for late
    /// reads on the normal pool, `isCooperativePoolStrict`), which fails loudly as before; the report
    /// line of the refusal makes that traceable. A refusal costs up to 5 times the read's own cost
    /// (4 to 37 s at a full run's volume) and the pauses, on the read's thread under the strict pool and on
    /// the caller's own thread elsewhere, where the read blocks that thread the same way (a sleeping thread
    /// holds nothing a blocked one does not). The activity only
    /// narrows the read; the recording still keeps only the statements of its own thread, in
    /// order: work it dispatches to another queue carries the activity too, and the thread check
    /// keeps that out.
    ///
    /// **One recording per thread at a time.** An inner recording's entries carry its own activity, so an outer one
    /// on the same thread would miss them without notice. `init()` therefore throws `nested` while another
    /// recording of its thread has not ended, and ends that one, whose `statements()` then throws `nested` too.
    /// A recording that is never ended (its test threw before `statements()`) leaves its activity scope on the
    /// thread until the next recording there: harmless, since only a recording reads that activity, but that next
    /// recording throws `nested` once, and the thread is clean again after it.
    public struct Recording {
        let marker: String
        let thread: UInt64
        /// When the marker was logged: the point the window's head ages from (`markerLossLine`).
        let started: ContinuousClock.Instant
        private let activity: RecordingActivity

        /// Turns the log on and starts recording on the current thread. A recording checks that the log
        /// is on (`LogCheck`, until a check reaches a verdict) and throws `RecordingError.logOff` if it is not.
        public init() throws {
            try self.init(checkingLog: true)
        }

        /// `checkingLog: false` is for the canary itself, which is the check.
        init(checkingLog: Bool) throws {
            enable()
            thread = SQLLog.currentThread()
            if let active = RecordingActivity.active {
                active.end(superseded: true)
                throw RecordingError.nested
            }
            // Before this recording's activity starts: the canary is a recording of its own on this thread.
            if checkingLog, SQLLog.isReadable { try SQLLog.logCheck.verify() }
            activity = RecordingActivity()
            // Logged inside the activity, at the `info` level — the level of Core Data's own `sql`
            // entries — so the marker sits in the statements' buffer. The unified log evicts by level,
            // head first: a marker that is still there proves the window's head is (its own level's
            // head went with it if it did not), see `statements(from:marker:thread:)` (pklnx/dokumentum-legacy#409, B1 of
            // pklnx/dokumentum-legacy#411's review).
            let marker = "SQLLog recording \(UUID().uuidString)"
            self.marker = marker
            SQLLog.logger.info("\(marker, privacy: .public)")
            started = ContinuousClock.now
        }

        /// Ends the recording and returns the statements logged on its thread since it started, without the
        /// `CoreData: sql: ` prefix, in order. Call it once, on the thread that started the recording; the work
        /// between `init()` and this call was synchronous, so it ran on that thread — this call is the window's
        /// first suspension. The strict rule is where it was: a window without its marker throws
        /// `markerNotFound`, whatever its statements show (`statements(from:marker:thread:)`).
        ///
        /// `isolation` is the caller's (`#isolation`, as every wait of `DokumentumTestSupport` takes it): the
        /// thread check and `end()` run on the caller's actor, the one whose thread started the recording — a
        /// recording made in a `@MainActor` test is ended on the main thread, not on a pool thread the async
        /// call would otherwise start on.
        ///
        /// Where the read runs (pklnx/dokumentum-legacy#420): off the pool under the strict one-thread pool, where a read on the
        /// caller's thread held the only thread there is — `WindowRead` starts it here, before the first
        /// suspension, and the caller is resumed through a continuation from the read's own thread, so the
        /// run goes on testing while logd answers (measured: the reads turned the one-thread run into a
        /// serial tail of 426 s and 546 s before). In place on the caller's own thread elsewhere, where it
        /// always ran (`isCooperativePoolStrict`): the pool there is as wide as the CPUs, the reads were never
        /// its bottleneck (pklnx/dokumentum-legacy#228, pklnx/dokumentum-legacy#419), and reads that all left the pool at once overloaded logd when the
        /// suite's reads piled up — measured in full runs, during the Vision and model suites' compilation.
        /// A read the store refuses is retried, with pauses (`refusalPauses`), on the thread that reads (#43).
        public func statements(isolation: isolated (any Actor)? = #isolation) async throws -> [String] {
            try await statements(
                read: SQLLog.defaultReader, report: SQLLog.reportRefusal, pause: SQLLog.sleepAfterRefusal,
                isolation: isolation)
        }

        /// The same with the reader, the report of a refusal and the pause between attempts injected, so a test
        /// can run the whole path (the window's end, the retry, the strict-pool `WindowRead`, the marker rule)
        /// on synthetic entries, without sleeping.
        func statements(
            read: @escaping SQLLog.EntryReader, report: @escaping @Sendable (String) -> Void,
            pause: @escaping @Sendable (Int) -> Void = SQLLog.sleepAfterRefusal,
            reportLoss: @escaping @Sendable (String) -> Void = SQLLog.reportRefusal,
            isolation: isolated (any Actor)? = #isolation
        ) async throws -> [String] {
            let ended = try endWindow()
            // Each attempt's start is noted by the wrapped reader; the last one is the attempt whose entries
            // lacked the marker (`markerLossLine`).
            let attempts = SQLLog.AttemptBox()
            let noted: SQLLog.EntryReader = { activity in
                attempts.start()
                return try read(activity)
            }
            let entries: [SQLLog.CapturedEntry]
            if SQLLog.isCooperativePoolStrict {
                let window = SQLLog.WindowRead(of: ended, read: noted, report: report, pause: pause)
                entries = try await window.entries()
            } else {
                entries = try SQLLog.readRetryingRefusals(of: ended, report: report, pause: pause, read: noted)
            }
            do {
                return try SQLLog.statements(from: entries, marker: marker, thread: thread)
            } catch RecordingError.markerNotFound {
                reportLoss(attempts.lossLine(windowStart: started))
                throw RecordingError.markerNotFound
            }
        }

        /// The same read in place, on the caller's thread: for the canary's one read per process (`LogCheck`),
        /// which runs early, while the log is small. Not for a window's read: on a thread of the cooperative
        /// pool this holds the pool for the enumerator's whole setup, the state pklnx/dokumentum-legacy#420 took off the pool.
        func statementsInPlace() throws -> [String] {
            let ended = try endWindow()
            return try SQLLog.statements(from: try SQLLog.readEntries(of: ended), marker: marker, thread: thread)
        }

        /// Ends the window on the caller's thread — the recording's own, or the read cannot run — and hands
        /// the read the activity to ask the log for.
        private func endWindow() throws -> os_activity_id_t {
            guard SQLLog.currentThread() == thread else { throw RecordingError.otherThread }
            if activity.isSuperseded { throw RecordingError.nested }
            activity.end()
            return activity.identifier
        }
    }

    /// One entry of a recording's read, kept as the fields the statements of a window filter on.
    struct CapturedEntry {
        let subsystem: String
        let category: String
        let message: String
        let thread: UInt64
    }

    /// One read of the log: what the store returns for an activity, as entries.
    typealias EntryReader = @Sendable (os_activity_id_t) throws -> [CapturedEntry]

    /// The domain of the error `OSLogStore` throws when logd answers nothing. `_GenericObjCError` has one case,
    /// `nilError`, which Swift gives an Objective-C method that returns `nil` without setting its error; the
    /// type cannot be named in Swift (`swiftc`: "module 'Foundation' has no member named
    /// '_GenericObjCError'"), so the classifier matches its NSError bridge.
    static let refusalDomain = "Foundation._GenericObjCError"

    /// Whether `error` is logd's refusal: the bridged `nilError`, which is that domain, code 0 and no user info.
    /// Probed on macOS 27.0.1 (#43): an Objective-C method returning `nil` without setting its error, called
    /// from Swift, throws `Foundation._GenericObjCError` (`String(reflecting:)`), described as `nilError`, and
    /// its `NSError` has domain `Foundation._GenericObjCError`, code 0 and an empty `userInfo`. Swift cannot
    /// create the real type, so that probe is the only place the real error is covered; the tests throw an
    /// `NSError` of the same domain and code. A Swift error enum's first case also has code 0 but bridges to
    /// its own module's domain; a `CocoaError` has `NSCocoaErrorDomain`: both are rejected. Window reads run
    /// only under `swift test` on macOS (`isReadable`), so there is no iOS runtime to probe.
    static func isLogdRefusal(_ error: any Error) -> Bool {
        let bridged = error as NSError
        return bridged.domain == refusalDomain && bridged.code == 0 && bridged.userInfo.isEmpty
    }

    /// The reads in flight, for the report of a refusal (the evidence for later: do refusals correlate with
    /// overlapping reads?).
    private static let readsInFlight = Mutex(0)

    /// The reads in flight now, including the one that asks if it is itself counted (`readRetryingRefusals`).
    static var readsInFlightNow: Int { readsInFlight.withLock { $0 } }

    /// What the start of the latest read attempt of one window looked like: the attempt's number, the clock and
    /// the reads in flight (this attempt's own included). The wrapped reader of `Recording.statements` calls
    /// `start()` at the start of every attempt, so after the read returns the box holds the attempt whose entries
    /// lacked the marker (pklnx/dokumentum#46). The clock and the count are read before the lock is taken.
    final class AttemptBox: @unchecked Sendable {
        struct Sample {
            var attempt = 0
            var at: ContinuousClock.Instant?
            var inFlight = 0
        }
        private let sample = Mutex(Sample())

        func start() {
            let at = ContinuousClock.now
            let inFlight = SQLLog.readsInFlightNow
            sample.withLock {
                $0.attempt += 1
                $0.at = at
                $0.inFlight = inFlight
            }
        }

        var latest: Sample { sample.withLock { $0 } }

        /// The line for a window that lost its marker: the latest attempt's figures, or zeros if no attempt
        /// was noted (cannot happen after a read that returned entries). One field order, `markerLossLine`.
        func lossLine(windowStart: ContinuousClock.Instant) -> String {
            let latest = latest
            return SQLLog.markerLossLine(
                ageMs: latest.at.map { SQLLog.milliseconds(from: windowStart, to: $0) } ?? 0,
                inFlight: latest.inFlight, attempt: latest.attempt, test: SQLLog.currentTestName)
        }
    }

    /// Whole milliseconds from `start` to `end`, never negative.
    static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        let parts = (end - start).components
        return max(0, Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000))
    }

    /// The name of the running test, `Suite.function(labels)`; `nil` outside Swift Testing.
    static var currentTestName: String? {
        Test.current?.id.nameComponents.joined(separator: ".")
    }

    /// The line of a window that lost its marker (`RecordingError.markerNotFound`), one per failure, on standard
    /// error like the refusal line: `grep 'SQLLog: marker not found' <the step's log>`. `ageMs`: the window's
    /// start (its marker) to the start of the last read attempt; `inFlight`: the reads under way at that start,
    /// that attempt included; `attempt`: which attempt that was; `test`: the failing test, `unknown` without one.
    static func markerLossLine(ageMs: Int, inFlight: Int, attempt: Int, test: String?) -> String {
        "SQLLog: marker not found, window_age_ms=\(ageMs) reads_in_flight=\(inFlight) attempt=\(attempt) "
            + "test=\(test ?? "unknown")"
    }

    /// The report of one refusal: a line on standard error, not a `Logger` entry, so the report adds nothing
    /// to the log being read. To see a gate run's refusals: `grep 'SQLLog: logd refused' <the step's log>`.
    static let reportRefusal: @Sendable (String) -> Void = { line in
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// The pauses between the attempts of a refused read, in seconds: the pause after the first refusal, after
    /// the second, and so on, so one more attempt than pauses. Measured with 44 reads in flight, as in the gate
    /// run that refused 10 windows three times in a row (see `testing.md`, "The strict-pool step"): a repeat
    /// at once was answered in 1 of 5 cases, after 0.25 to 1 s in 23 of 34, after 2 s or more in 21 of 21.
    static let refusalPauses: [TimeInterval] = [0.5, 1, 2, 4]

    /// The attempts in all: the first read and one after each pause.
    static let refusalAttempts = refusalPauses.count + 1

    /// A pause is stretched by up to this share, a different one for each read, so the reads that were refused
    /// together do not come back together.
    static let refusalJitter = 0.5

    /// The longest a refused read waits in all, over every pause and every jitter: the bound of the backoff.
    static let maxRefusalWait: TimeInterval = refusalPauses.reduce(0, +) * (1 + refusalJitter)

    /// The pause after the `attempt`th refusal (counted from 1). `jitter` is in `0..<1`: the share of
    /// `refusalJitter` the pause is stretched by.
    static func refusalPause(afterAttempt attempt: Int, jitter: Double) -> TimeInterval {
        refusalPauses[min(max(attempt, 1), refusalPauses.count) - 1] * (1 + refusalJitter * min(max(jitter, 0), 1))
    }

    /// The pause of a read, in earnest: a sleep on the calling thread. Test support, not a test that waits for
    /// time; the tests inject their own `pause`, so they never sleep.
    static let sleepAfterRefusal: @Sendable (Int) -> Void = { attempt in
        // allow-wait: the backoff of a refused read, on the read's own thread; no test waits for it (they inject `pause`)
        Thread.sleep(forTimeInterval: refusalPause(afterAttempt: attempt, jitter: .random(in: 0..<1)))
    }

    /// The read of one window, with a refusal retried (#43): a read the store refuses with `isLogdRefusal`
    /// is repeated, after a pause (`pause`, by default `sleepAfterRefusal`: `refusalPauses`, stretched by a
    /// jitter, `maxRefusalWait` in all), up to `attempts` in all, each by `read` (the default opens a fresh
    /// store). The refusals come in bursts, with dozens of reads in flight (44 in the gate run that failed 10
    /// windows with three immediate attempts each), so an immediate repeat meets the burst again. The pause is
    /// a sleep on the calling thread, which in a `WindowRead` is the read's own, so the strict pool's one
    /// thread is never held by it. A refusal means the log was not read, so it says nothing about the SQL.
    /// Every other error propagates at once, and so does a result without the marker later
    /// (`statements(from:marker:thread:)`: not retried). After `attempts` refusals it throws
    /// `RecordingError.logRefused`: it never skips and never returns an empty window.
    static func readRetryingRefusals(
        of activity: os_activity_id_t, attempts: Int = SQLLog.refusalAttempts,
        report: (String) -> Void = SQLLog.reportRefusal, pause: (Int) -> Void = SQLLog.sleepAfterRefusal,
        read: EntryReader
    ) throws -> [CapturedEntry] {
        for attempt in 1...attempts {
            readsInFlight.withLock { $0 += 1 }
            do {
                let entries = try read(activity)
                readsInFlight.withLock { $0 -= 1 }
                return entries
            } catch {
                // This read is still counted: the report says how many were in flight with it.
                let inFlight = readsInFlight.withLock { count -> Int in
                    defer { count -= 1 }
                    return count
                }
                guard isLogdRefusal(error) else { throw error }
                report(
                    "SQLLog: logd refused a log read (\(refusalDomain).nilError), attempt \(attempt) of "
                        + "\(attempts), \(inFlight) reads in flight"
                        + (attempt < attempts ? "; retrying after a pause" : "; giving up"))
                if attempt < attempts { pause(attempt) }
            }
        }
        throw RecordingError.logRefused(attempts: attempts)
    }

    /// The store's read of one window, with a refusal retried (`readRetryingRefusals`): for the in-place read
    /// of a window on the normal pool and for the canary. The read blocks its thread for the enumerator's
    /// setup, seconds at a full run's volume (see `Recording`, "Why an activity"), so where it runs decides
    /// what it holds: under the strict pool a window reads off the pool (`WindowRead`), elsewhere in place on
    /// the caller's own thread (`isCooperativePoolStrict`), and the canary always reads in place, once per
    /// process, early (`LogCheck`).
    static func readEntries(of activity: os_activity_id_t) throws -> [CapturedEntry] {
        try readRetryingRefusals(of: activity, read: defaultReader)
    }

    /// One attempt: the activity's entries of the process's log, kept to the subsystems a window consumes —
    /// `com.apple.coredata` and the marker's, the same pair the pure function filters. One read, no
    /// position (see `Recording`, "What pklnx/dokumentum-legacy#412 changed, and what it dropped"); a fresh store per attempt,
    /// which pklnx/dokumentum-legacy#419's review measured to change nothing for a window's own read.
    static let defaultReader: EntryReader = { activity in
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        var entries: [SQLLog.CapturedEntry] = []
        for entry in try store.getEntries(
            matching: NSPredicate(
                format: "activityIdentifier == %llu AND subsystem IN %@",
                activity, [SQLLog.sqlSubsystem, SQLLog.markerSubsystem]))
        {
            guard let log = entry as? OSLogEntryLog else { continue }
            entries.append(
                SQLLog.CapturedEntry(
                    subsystem: log.subsystem, category: log.category,
                    message: log.composedMessage, thread: log.threadIdentifier))
        }
        return entries
    }

    /// Whether this test process runs on the strict one-thread pool (`LIBDISPATCH_COOPERATIVE_POOL_STRICT`,
    /// the strict-pool step of testing.md, read as libdispatch reads it — `isStrictPoolValue`; the step
    /// itself sets `1`): every task of the process shares one thread there, so a read that blocks it blocks
    /// the run — the state pklnx/dokumentum-legacy#420 takes the read off the pool for (`WindowRead`). On a pool as wide as
    /// the CPUs the read stays where it always ran, on the caller's own thread: there the reads were
    /// never the run's bottleneck (pklnx/dokumentum-legacy#228 brought them to about a second each, pklnx/dokumentum-legacy#419 to the subsystems a window
    /// consumes), while reads that all left the pool at once overloaded logd when the suite's windows piled up
    /// — measured in full runs on the normal pool, always while the Vision and model suites compiled their
    /// models: bursts of 37 concurrent reads, 8 to 11 answered with an empty error at a stroke
    /// (`Foundation._GenericObjCError`, code 0, no user info; #43 retries exactly that refusal, 5 attempts
    /// in all, with pauses), and the windows whose retried reads started
    /// late lost their heads to the log's eviction, 2 to 3 `markerNotFound` a run against none before. A
    /// ceiling on the reads is no answer there either: reads waiting for a slot age their windows' heads the
    /// same way (measured: 22 `markerNotFound` in a one-thread run whose reads queued ten wide).
    static let isCooperativePoolStrict =
        isStrictPoolValue(ProcessInfo.processInfo.environment["LIBDISPATCH_COOPERATIVE_POOL_STRICT"])

    /// What libdispatch itself accepts for `LIBDISPATCH_COOPERATIVE_POOL_STRICT`, measured value by value on
    /// this OS (a probe counted how many cooperative threads run at once under each value; ~50 values): the
    /// exact words `YES`, `TRUE` and `Y` in any case mix — `  YES  ` with its spaces stays wide, and `T` alone
    /// is no `TRUE` — and any number a C `strtoll` would read: optional whitespace, one optional sign, ASCII
    /// digits, trailing junk ignored, the value zero in every spelling (`0`, `00`, `-0`, `+0`, `0x1`, `0abc`)
    /// and anything that parses no digit at all leaving the pool wide. Only `== "1"` was checked before, so
    /// `YES` from a shell fell back to the in-place read: correct, but the step meant to be narrow (pklnx/dokumentum-legacy#423, N4).
    static func isStrictPoolValue(_ value: String?) -> Bool {
        guard let value else { return false }
        let word = value.lowercased()
        if word == "yes" || word == "true" || word == "y" { return true }
        // The number of a strtoll: whitespace, one sign, ASCII digits; the first digit run decides
        // (a parse of no digit is not a number; a run with a non-zero digit is, whatever follows it).
        let afterSpace = value.drop(while: { " \t\n\u{0B}\u{0C}\r".contains($0) })
        let afterSign =
            afterSpace.first == "+" || afterSpace.first == "-"
            ? afterSpace.dropFirst()
            : afterSpace
        let digits = afterSign.prefix { $0.isASCII && $0.isNumber }
        return !digits.isEmpty && digits.contains { $0 != "0" }
    }

    /// One window's read, on a thread of its own (pklnx/dokumentum-legacy#420, see `Recording`, "Where the read runs"): `init`
    /// starts the thread where the window ended — on the caller's thread, before any suspension — and
    /// `entries()` suspends the caller until it ends. Starting synchronously is half the point: an async hop
    /// through the cooperative pool first would let a busy pool stand between the window's end and its read,
    /// and the window's head ages out of the log while the read waits to start (pklnx/dokumentum-legacy#411's eviction; on the
    /// one-thread pool the whole suite queued in front of it, and 4 of 48 windows lost their markers in a
    /// measured run). Freeing the caller is the other half: the thread that called `statements()` — on the
    /// strict pool the only thread there is — is suspended while logd answers, so the rest of the test
    /// process goes on and the reads of tests running in parallel overlap instead of holding the pool in
    /// turn. A `Thread` per read, not a queue or a shared executor: the reads must overlap, and a pool
    /// blocked once kept even a `DispatchQueue.global()` timer from running (pklnx/dokumentum-legacy#164). A read the store
    /// refuses with the empty `nilError` is retried on this thread, 5 attempts in all with pauses (#43,
    /// `readRetryingRefusals`), so the strict pool's one thread stays free during the retries; the fifth
    /// refusal fails the one recording it belonged to as `logRefused`, like a store that does not open. Any
    /// other error is not retried, and neither is a read without its marker (pklnx/dokumentum-legacy#419's rule, `Recording`, "What
    /// pklnx/dokumentum-legacy#412 changed, and what it dropped"). The refusal was seen on this path in the gate: once in one run, then in 10 windows
    /// at once of the next (44 reads in flight, three immediate attempts each). It follows the overlap: a probe
    /// with 44 threads reading a 40,000-line log at once, 3 reads each, failed 67 of 528 reads with three
    /// immediate attempts and none of 396 with the pauses of `refusalPauses` (the longest wait 10.3 s). The caller resumes on its own executor when the read ends, with the
    /// entries in hand; what runs after them needs no particular thread.
    final class WindowRead: @unchecked Sendable {
        // Guarded by `lock`; `result` is set by the read's thread, `waiter` by the caller's.
        private let lock = NSLock()
        private var result: Result<[CapturedEntry], any Error>?
        private var waiter: CheckedContinuation<[CapturedEntry], any Error>?

        init(
            of activity: os_activity_id_t, read: @escaping EntryReader = SQLLog.defaultReader,
            report: @escaping @Sendable (String) -> Void = SQLLog.reportRefusal,
            pause: @escaping @Sendable (Int) -> Void = SQLLog.sleepAfterRefusal
        ) {
            let thread = Thread {
                let outcome = Result {
                    try SQLLog.readRetryingRefusals(of: activity, report: report, pause: pause, read: read)
                }
                self.lock.lock()
                if let waiter = self.waiter {
                    self.waiter = nil
                    self.lock.unlock()
                    waiter.resume(with: outcome)
                } else {
                    self.result = outcome
                    self.lock.unlock()
                }
            }
            thread.name = "SQLLog.read"
            thread.start()
        }

        /// The read's result; the caller suspends until the thread ends, and the entries are kept for it if
        /// it comes later (the read never waits for the caller: its result is whatever logd held when it
        /// ran, which is the evidence — `Recording.statements`).
        func entries(isolation: isolated (any Actor)? = #isolation) async throws -> [CapturedEntry] {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result {
                    lock.unlock()
                    continuation.resume(with: result)
                    return
                }
                waiter = continuation
                lock.unlock()
            }
        }
    }

    /// The statements of one recording's window, from the entries its read kept, and the rule that makes
    /// them evidence (pklnx/dokumentum-legacy#409, with B1 of pklnx/dokumentum-legacy#411's review):
    ///
    /// **A window without its marker is incomplete.** In the 49 probe windows measured (pklnx/dokumentum-legacy#411's review) the
    /// log did not lose entries at write time; it evicted them by log level, and within a level **head
    /// first**: what a read kept of a level was a contiguous suffix. Core Data logs its `sql` statements at
    /// `info` and its `annotation` lines at `notice`, and the recording's marker is written at `info` too
    /// (`Recording.init`), so it sits in the statements' own buffer. Head first means a marker that is
    /// present proves every later entry of its level is present: the head of the window is there, and the
    /// statements are complete. A marker that is gone means the head was evicted: the statements that
    /// survive are a window cut open at an unknown point, and a test that asserts a statement does not
    /// run — most of what this helper is for (pklnx/dokumentum-legacy#2, DW4) — could pass without the statement it forbids. Such
    /// a window throws `markerNotFound`, whatever its statements show.
    ///
    /// **Measured** (probe windows of 40 numbered entries plus one fetch each, inside full suite runs,
    /// pklnx/dokumentum-legacy#411's review): at the marker's old `notice` level, 23 of 33 windows lost the marker and a prefix
    /// of the notice probes while all 40 statements survived — the flake of pklnx/dokumentum-legacy#409, one evicted marker
    /// failing a test whose evidence was intact. But with the read delayed 15 to 40 s — a real read
    /// takes 4 to 37 s at a full run's volume — 3 of 16 windows lost the statements' head (8, 0 and 0 of
    /// 40) while the notice marker survived: a rule that accepts statements without the marker accepts
    /// those windows, and so did pklnx/dokumentum-legacy#409's first fix. The `info` marker was gone in exactly those 3 windows
    /// and present, with 40 of 40 statements, in the other 13; 6 of 6 full runs at this rule had no
    /// `markerNotFound`.
    ///
    /// The thread filter runs here, once, on purpose (N3 of pklnx/dokumentum-legacy#411's review): the read keeps every entry of
    /// the activity — work dispatched from the recording's thread carries the activity too — and this is
    /// the filter the synthetic tests of `SQLLogTests` pin. A quiet window, marker present and no SQL, is
    /// healthy: a test that asserts nothing runs has its evidence.
    static func statements(
        from entries: some Sequence<CapturedEntry>, marker: String, thread: UInt64
    ) throws -> [String] {
        var markerFound = false
        var statements: [String] = []
        for entry in entries where entry.thread == thread {
            if entry.subsystem == markerSubsystem {
                markerFound = markerFound || entry.message == marker
                continue
            }
            guard entry.subsystem == sqlSubsystem, entry.category == "sql" else { continue }
            let prefix = "CoreData: sql: "
            statements.append(
                entry.message.hasPrefix(prefix) ? String(entry.message.dropFirst(prefix.count)) : entry.message)
        }
        if !markerFound { throw RecordingError.markerNotFound }
        return statements
    }

    /// The recording's `os_activity`, entered on the recording's thread when it is made and left by `end()`.
    /// Every entry that thread logs meanwhile carries the activity's identifier.
    final class RecordingActivity: @unchecked Sendable {
        // Only touched on the recording's thread (`Recording.statements()` checks it).
        private var scope = os_activity_scope_state_s()
        private var ended = false
        private(set) var isSuperseded = false
        private let activity: os_activity_t
        let identifier: os_activity_id_t

        init() {
            // `os_activity_create` and `OS_ACTIVITY_NONE` are C macros that Swift does not import: the first is
            // `_os_activity_create` with the image's handle, the second the address of `_os_activity_none`.
            // A detached activity does not nest under the thread's current one.
            // -2 is `RTLD_DEFAULT`: every image of the process.
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_os_activity_none") else {
                preconditionFailure("_os_activity_none is not in this process")
            }
            let none = unsafeBitCast(symbol, to: os_activity_t.self)
            activity = _os_activity_create(
                UnsafeMutableRawPointer(mutating: #dsohandle),
                UnsafeRawPointer(SQLLog.activityName.utf8Start).assumingMemoryBound(to: CChar.self), none,
                OS_ACTIVITY_FLAG_DETACHED)
            var parent: os_activity_id_t = 0
            identifier = os_activity_get_identifier(activity, &parent)
            os_activity_scope_enter(activity, &scope)
            Self.active = self
        }

        /// The recording of the current thread that has not ended, if any.
        static var active: RecordingActivity? {
            get { Thread.current.threadDictionary[activeKey] as? RecordingActivity }
            set { Thread.current.threadDictionary[activeKey] = newValue }
        }
        private static let activeKey = "SQLLog.RecordingActivity.active"

        /// Leaves the activity; later calls do nothing. `superseded`: a newer recording on the thread ended it.
        func end(superseded: Bool = false) {
            guard !ended else { return }
            ended = true
            isSuperseded = superseded
            os_activity_scope_leave(&scope)
            if Self.active === self { Self.active = nil }
        }
    }

    /// The activity's name: a static string, since the activity keeps the pointer.
    static let activityName: StaticString = "SQLLog recording"

    /// The check of the first recording (pklnx/dokumentum-legacy#275): whether Core Data's SQL log is on in this process. The setting is
    /// read once per process, so the verdict holds for all of it; the check costs one in-memory store and one
    /// read of the log. That read is the one pklnx/dokumentum-legacy#420 left in place, on the caller's thread
    /// (`Recording.statementsInPlace`): the check is synchronous — a recording's `init` awaits nothing — and its
    /// cost is the enumerator's setup like any other read (see `Recording`, "Why an activity"): about 1 s while
    /// the log is small — the first check runs early, so that is its usual case — and 4 to 37 s at a full run's
    /// about a million entries (measured in pklnx/dokumentum-legacy#411's review; pklnx/dokumentum-legacy#409 had measured 5 to 22 s; pklnx/dokumentum-legacy#412 traced both to the
    /// setup, which no parameter of the read changes). A check that fails with anything but `logOff` runs again
    /// at the next recording, which may come late in the run; only such a late re-run can hold a pool thread,
    /// and it holds the one it runs on once. Only where the log can be read at all (`isReadable`). A test can
    /// put its own check on its thread (`LogCheck.withCheck`) to see that `Recording.init()` consults it.
    static var logCheck: LogCheck {
        Thread.current.threadDictionary[LogCheck.overrideKey] as? LogCheck ?? LogCheck.shared
    }

    /// Runs the canary and remembers a verdict: the log is on, or `logOff`. That holds for the whole process. Any
    /// other error of the canary (`markerNotFound`, a log store that does not open, a store that fails) is
    /// likely a one-off: it fails this one recording and is not remembered, so the next recording checks again.
    final class LogCheck: @unchecked Sendable {
        static let shared = LogCheck(canary: SQLLog.canaryStatements)
        static let overrideKey = "SQLLog.LogCheck.override"

        private let canary: () throws -> [String]
        private let lock = NSLock()
        private var verdict: Result<Void, RecordingError>?

        init(canary: @escaping () throws -> [String]) {
            self.canary = canary
        }

        func verify() throws {
            lock.lock()
            defer { lock.unlock() }
            if let verdict { return try verdict.get() }
            do {
                try SQLLog.check(try canary())
                verdict = .success(())
            } catch RecordingError.logOff {
                verdict = .failure(.logOff)
                throw RecordingError.logOff
            }
        }

        /// Runs `body` with `check` as the check of the recordings that start on the current thread.
        static func withCheck<T>(_ check: LogCheck, _ body: () throws -> T) rethrows -> T {
            let threadDictionary = Thread.current.threadDictionary
            let outer = threadDictionary[overrideKey]
            threadDictionary[overrideKey] = check
            defer {
                if let outer {
                    threadDictionary[overrideKey] = outer
                } else {
                    threadDictionary.removeObject(forKey: overrideKey)
                }
            }
            return try body()
        }
    }

    /// The canary: the statements of one fetch on a throwaway in-memory store. The fetch always runs SQL, so
    /// none recorded means the log is off. Its read runs in place on the caller's thread
    /// (`Recording.statementsInPlace`): once per process, early, while the log is small — see `logCheck`.
    static func canaryStatements() throws -> [String] {
        enable()
        let container = try ArchiveStore.open(ArchiveStore.configuration(for: .inMemory(seed: false)))
        let context = ModelContext(container)
        let recording = try Recording(checkingLog: false)
        _ = try context.fetch(FetchDescriptor<Correspondent>())
        return try recording.statementsInPlace()
    }

    /// Throws `RecordingError.logOff` if the canary recorded nothing.
    static func check(_ canaryStatements: [String]) throws {
        if canaryStatements.isEmpty { throw RecordingError.logOff }
    }

    public enum RecordingError: Error, Equatable, CustomStringConvertible {
        /// The recording's marker is not in the read: the window's head was evicted from the unified log
        /// (a level loses its head first), so the window is incomplete — its statements cannot show what
        /// ran before the cut (pklnx/dokumentum-legacy#409).
        case markerNotFound
        /// `statements()` was called on another thread than the one that started the recording.
        case otherThread
        /// Two recordings overlapped on one thread (`Recording`, "One recording per thread at a time").
        case nested
        /// Core Data's SQL log is off for this whole process: a Core Data container was created before
        /// `SQLLog.enable()`. Find the test that creates one without calling `enable()` first (pklnx/dokumentum-legacy#275).
        case logOff
        /// logd refused the read of the log `attempts` times in a row (#43): the log was not read, so no
        /// statement can be judged either way. Fails the one recording; not remembered by `LogCheck`.
        case logRefused(attempts: Int)

        public var description: String {
            switch self {
            case .markerNotFound:
                "markerNotFound: the marker is gone, so the window's head was evicted: an incomplete window"
            case .otherThread: "otherThread: statements() was called on another thread than the recording's"
            case .nested: "nested: two recordings overlapped on one thread"
            case .logOff:
                "logOff: Core Data's SQL log is off for this process, because a Core Data container was created "
                    + "before SQLLog.enable(); the test that creates it must call SQLLog.enable() first"
            case .logRefused(let attempts):
                "logRefused: logd refused the read of the SQL log \(attempts) times in a row "
                    + "(\(SQLLog.refusalDomain).nilError); the log was not read, so no statement can be judged "
                    + "either way"
            }
        }
    }

    /// The marker's logger. Test support only: the app's loggers are in `Log` (`check-logging.py` checks app code).
    static let markerSubsystem = "space.pklnx.Dokumentum.tests"
    static let logger = Logger(subsystem: markerSubsystem, category: "sqllog")

    /// Core Data's SQL subsystem: the one other than the marker's whose entries a window's read consumes.
    static let sqlSubsystem = "com.apple.coredata"

    static func currentThread() -> UInt64 {
        var id: UInt64 = 0
        pthread_threadid_np(nil, &id)
        return id
    }

    /// Whether `statement` names `table` as a whole word (`ZDOCUMENT` is a prefix of `ZDOCUMENTFILE`).
    public static func statement(_ statement: String, names table: String) -> Bool {
        statement.range(of: "\\b\(table)\\b", options: .regularExpression) != nil
    }
}
