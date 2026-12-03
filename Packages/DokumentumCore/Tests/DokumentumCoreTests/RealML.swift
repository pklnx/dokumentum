import CoreGraphics
import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import Synchronization
import Testing

// The determinism of the real ML tests (pklnx/dokumentum-legacy#428). Three pre-merge gate runs of PR pklnx/dokumentum-legacy#423 (2026-11-23, each with the
// full Default plan under the gate's own parallel load, load average 50–80) failed in the ML-heavy Core tests,
// in a different test each time, with the code under test unchanged:
//
// - iOS, 20:13Z: both tests of `FoundationModelsRealModelTests` that call the model, running concurrently, each
//   read the model's context size while the whole plan ran; the framework's internal wait for the answer ended
//   first (the answers, `contextSize: 8192`, arrived 2.19 s after the requests began, the `.noRoom` was logged at
//   2.03 s), so `TextBudget.textTokens` computed 0 and `TextBudget.Failure.noRoom` was thrown — through the queue
//   one failed attempt (`failures: 1`, nothing written, the fixture's unchanged date and title), directly in the
//   cap test.
// - macOS, 20:22Z and 20:31Z: Vision's ML runtime operation `main__Op2_Cast` exceeded its internal deadline and
//   the completion handler failed with code 10 — thrown by the stage as `TextRecognition.CRImageReaderError 1`
//   (20:22Z, through the queue: `report.done == 0`) and raw as the runtime's own
//   `e5rtError("e5rt_stream_completion_handler call failed", 10)` (20:31Z, the direct stage test). In both runs the
//   model tests were running their own requests at the same time (33 s each, concurrent with the failing case).
//
// Neither is a wrong result or a product bug: the ML stack (the model's metadata daemon, Vision's runtime) holds
// deadlines of its own — about 2 s for the model's metadata answer, one async operation for Vision — and the gate's
// own parallel Default plan can starve them. The same head passed in the gate runs in between; a head that changes
// no ML code at all can redden a run. The product already recovers on its own schedule (the queue counts the
// attempt and backs off), so these are test determinism matters, not app changes.
//
// Two helpers make the tests deterministic, both pinned by `RealMLTests` with stubs:
//
// 1. **One real ML test at a time across suites** (`.realML`): `VisionRecognitionTests`, the two scanned-letter
//    tests of `DetectionLetterTests` and the two model tests of `FoundationModelsRealModelTests` share the lane,
//    so the model daemon never serves two tests' requests at once and Vision's runtime never runs against the
//    model's own work **in this process** — the app tests' own real-Vision case (`SyncLabGeneratorTests`, in
//    the `DokumentumTests` host) is a known residual outside the lane, named in testing.md. `.serialized` alone
//    cannot do this: it orders a suite's own cases only
//    (`docs/development/testing.md`, "Waiting in tests").
// 2. **A bounded retry for each observed transient error, and nothing else**: `RetryingVisionRecognizer` retries
//    the ML runtime's operation timeout (the `e5rt` stream-completion failure and Vision's `CRImageReaderError`
//    wrapper of it) and `NoRoomRetryingClassifier` retries `TextBudget.Failure.noRoom` (the metadata answer that
//    came too late), at most three attempts each. A failure that persists fails the test as before — a retry
//    absorbs only what the next attempt answers — and every other error is thrown on at the first attempt.

// MARK: The lane

/// One real ML test at a time across suites in this test process. `.serialized` alone only orders a suite's own
/// cases; the trait takes a shared lane around each case that runs the real Vision or model stack, so those cases
/// never compete with each other for the ML stack's internal deadlines. A queued case suspends on a signal and
/// holds no thread of the cooperative pool (pklnx/dokumentum-legacy#164). The lane's wait is the last-resort net against a predecessor
/// that never ends: every case ends sooner through its own waits and limits, and the sum of a legitimate queue
/// must stay below it — measured, one case's total of queue wait plus run reached 94 s under the full iOS plan of
/// a gate-faithful cycle, both model tests at 91–94 s (pklnx/dokumentum-legacy#428's runs), hence `MLTestLane.queueNet` (240 s); when
/// the net does fire it fails the queued case like every safety net of `DokumentumTestSupport` does.
struct RealML: SuiteTrait, TestTrait, TestScoping {
    private static let lane = MLTestLane()

    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        // The suite's own scope (no case) never queues: only a case holds the lane.
        guard testCase != nil else { return try await function() }
        try await Self.lane.run(function)
    }
}

extension Trait where Self == RealML {
    /// This case runs the real Vision or model stack: one at a time across all suites (`RealML`).
    static var realML: Self { RealML() }
}

/// The shared lane of `.realML`: one active case, the rest queued in order. A thrown error always releases its
/// own turn and is propagated unchanged. A queued case whose net expired withdraws early, without releasing the
/// active case's turn; a queued case whose task was **cancelled keeps its place** — the wait does not see the
/// task's cancellation — and at its turn runs nothing: `Task.checkCancellation()` throws, and the lane is
/// handed on at once (`RealMLTests.aCancelledQueuedCaseGivesTheLaneBack`).
final class MLTestLane: Sendable {
    struct Ticket: Sendable {
        let id = UUID()
        let ready = TestSignal()
    }

    private struct State {
        var active: UUID?
        var waiting: [Ticket] = []
    }

    private let state = Mutex(State())

    /// The lane's queue net: the number `docs/development/testing.md`, "The real ML tests" names, and
    /// `RealMLTests.theLanesNetIsTheDocumented240Seconds` pins. The last resort below which a legitimate queue
    /// stays — a case's total of queue wait plus run measured up to 94 s, 104–108 s under one cycle whose load
    /// spiked to about 600 (pklnx/dokumentum-legacy#428's runs) — so the net must stay above that sum with room for a slower gate.
    static let queueNet: Duration = .seconds(240)

    /// How many cases are queued behind the active one (`RealMLTests` waits for one).
    var waiting: Int { state.withLock { $0.waiting.count } }

    func enqueue() -> Ticket {
        let ticket = Ticket()
        let starts = state.withLock { state in
            if state.active == nil {
                state.active = ticket.id
                return true
            }
            state.waiting.append(ticket)
            return false
        }
        if starts { ticket.ready.fire() }
        return ticket
    }

    func finish(_ ticket: Ticket) {
        let next = state.withLock { state -> Ticket? in
            guard state.active == ticket.id else {
                state.waiting.removeAll { $0.id == ticket.id }
                return nil
            }
            guard !state.waiting.isEmpty else {
                state.active = nil
                return nil
            }
            let next = state.waiting.removeFirst()
            state.active = next.id
            return next
        }
        next?.ready.fire()
    }

    func run(_ body: @Sendable () async throws -> Void) async throws {
        let ticket = enqueue()
        defer { finish(ticket) }
        guard await ticket.ready.wait(timeout: Self.queueNet, "The preceding real ML test did not finish")
        else { return }
        try Task.checkCancellation()
        try await body()
    }
}

// MARK: The transient errors

/// The two error families the gate's red runs showed to be transient under load (pklnx/dokumentum-legacy#428): the ML runtime's own
/// operation timeout, thrown by Vision's stack. Everything else — a wrong result, a refusal, a decoding failure,
/// a Vision that cannot run on this host at all — keeps its meaning and is never retried.
enum TransientMLFailure {
    /// Whether `error` is the ML runtime's operation timeout, exactly as the gate's runs threw it — code
    /// included, so another code of the same shapes is not this failure (`RealMLTests`):
    /// - the runtime's stream completion failing with its code, as the 20:31Z run and the reproduction's cycle
    ///   threw it raw: `.e5rtError("e5rt_stream_completion_handler call failed", 10)` (a private type surfaced
    ///   with that description; the leading dot of the test report's rendering is not part of the match);
    /// - Vision's wrapper of it, as the 20:22Z run threw it: `TextRecognition.CRImageReaderError`, code 1.
    ///
    /// The codes are what was observed; wider shapes were never seen, and a wider matcher fails
    /// `RealMLTests`'s narrowness cases.
    static func isVisionOperationTimeout(_ error: any Error) -> Bool {
        if String(describing: error).contains("e5rtError(\"e5rt_stream_completion_handler call failed\", 10)") {
            return true
        }
        let reader = error as NSError
        return reader.domain == "TextRecognition.CRImageReaderError" && reader.code == 1
    }
}

// MARK: The bounded retries

/// `base`'s recognition with the ML runtime's operation timeout retried, at most `maximumAttempts` attempts in
/// all (pklnx/dokumentum-legacy#428; `TransientMLFailure`): the runtime's deadline is internal, and the load of the parallel Default
/// plan can starve one operation while the next attempt answers at once (the gate's 20:31Z run failed a case
/// whose successor passed in 1.3 s). A timeout that persists through the last attempt is thrown unchanged, and
/// every other error is thrown at the first attempt.
struct RetryingVisionRecognizer: TextRecognizing {
    static let maximumAttempts = 3

    private let base: any TextRecognizing

    init(_ base: any TextRecognizing) { self.base = base }

    func recognizeText(in image: CGImage) async throws -> [RecognizedLine] {
        var attempt = 1
        while true {
            do {
                return try await base.recognizeText(in: image)
            } catch let error
                where attempt < Self.maximumAttempts && TransientMLFailure.isVisionOperationTimeout(error)
            {
                attempt += 1
            }
        }
    }
}

/// `base`'s classification with `TextBudget.Failure.noRoom` retried, at most `maximumAttempts` attempts in all
/// (pklnx/dokumentum-legacy#428): a `noRoom` from these tests means the model's context-size answer came too late under load (the
/// framework's internal wait ended first, so the budget computed 0 — the iOS run of 20:13Z), not that the
/// instructions and the schema really leave no room; on the next attempt the answer is there. A `noRoom` that
/// persists — a schema that really grew past the context — is thrown unchanged after the last attempt, and every
/// other error is thrown at the first attempt.
struct NoRoomRetryingClassifier: DocumentClassifying {
    static let maximumAttempts = 3

    private let base: any DocumentClassifying

    init(_ base: any DocumentClassifying) { self.base = base }

    var availability: ClassifierAvailability { base.availability }

    func availabilityChanges() -> AsyncStream<ClassifierAvailability> { base.availabilityChanges() }

    func classify(text: String, known: KnownMetadata) async throws -> ClassificationSuggestion {
        var attempt = 1
        while true {
            do {
                return try await base.classify(text: text, known: known)
            } catch let error where attempt < Self.maximumAttempts && error as? TextBudget.Failure == .noRoom {
                attempt += 1
            }
        }
    }
}
