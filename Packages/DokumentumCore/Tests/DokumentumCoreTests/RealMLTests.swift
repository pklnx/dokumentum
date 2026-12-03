import CoreGraphics
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import Synchronization
import Testing

@testable import DokumentumCore

// The counter-proofs of `RealML.swift` (pklnx/dokumentum-legacy#428), all with stubs — no real ML runs here:
//
// - The lane holds one case at a time: a case queued behind an active one does not enter until the active case
//   ended, and a cancelled queued case gives the lane back instead of wedging it.
// - Each retry retries exactly its own error family, at most three attempts, and nothing else: one transient
//   error is absorbed (the attempt that answers is the evidence), a persistent one is thrown unchanged after the
//   last attempt, and any other error is thrown at the first attempt.

/// A recognizer that runs a script: it is called with its own attempt number and returns or throws.
final class ScriptedRecognizer: TextRecognizing {
    private let script: @Sendable (Int) throws -> [RecognizedLine]
    private let calls = Mutex(0)

    init(_ script: @escaping @Sendable (Int) throws -> [RecognizedLine]) { self.script = script }

    var count: Int { calls.withLock { $0 } }

    func recognizeText(in image: CGImage) async throws -> [RecognizedLine] {
        try calls.withLock { calls in
            calls += 1
            return try script(calls)
        }
    }
}

/// A classifier that runs a script: it is called with its own attempt number and returns or throws.
final class ScriptedClassifier: DocumentClassifying {
    private let script: @Sendable (Int) throws -> ClassificationSuggestion
    private let calls = Mutex(0)

    init(_ script: @escaping @Sendable (Int) throws -> ClassificationSuggestion) { self.script = script }

    var count: Int { calls.withLock { $0 } }

    var availability: ClassifierAvailability { .available }

    func classify(text: String, known: KnownMetadata) async throws -> ClassificationSuggestion {
        try calls.withLock { calls in
            calls += 1
            return try script(calls)
        }
    }
}

/// An error whose description says what the test needs, in the shape the ML runtime's errors surface as.
struct FakedMLError: Error, CustomStringConvertible, Equatable {
    var description: String

    init(_ description: String) { self.description = description }

    /// The runtime's stream completion failure as the gate's 20:31Z run threw it (code 10).
    static let operationTimeout = FakedMLError("e5rtError(\"e5rt_stream_completion_handler call failed\", 10)")
}

struct RealMLTests {
    // MARK: The lane

    /// The lane's net, the number `docs/development/testing.md`, "The real ML tests" names and sizes: a change
    /// here must change that text with it.
    @Test func theLanesNetIsTheDocumented240Seconds() {
        #expect(MLTestLane.queueNet == .seconds(240), "docs/development/testing.md, \"The real ML tests\"")
    }

    /// A case queued behind an active one enters only after the active case ended, and hands the lane on in
    /// turn. Counter-proof of the pass-through: with the queue empty a second case enters at once.
    @Test func theLaneHoldsOneCaseAtATimeAndHandsItOverInOrder() async throws {
        let lane = MLTestLane()
        let log = Mutex<[String]>([])
        let active = TestSignal()
        let release = TestSignal()

        let first = Task {
            try await lane.run {
                log.withLock { $0.append("first enter") }
                active.fire()
                await release.wait(timeout: .seconds(30), "the active lane case was not released")
                log.withLock { $0.append("first exit") }
            }
        }
        try await active.wait()
        let queued = Task {
            try await lane.run {
                log.withLock { $0.append("queued enter") }
                log.withLock { $0.append("queued exit") }
            }
        }
        // The queued case stands in the lane's queue while the first holds it.
        try await TestSupport.waitUntil("the case was not queued behind the active one") { lane.waiting == 1 }
        release.fire()
        try await first.value
        try await queued.value
        #expect(
            log.withLock { $0 } == ["first enter", "first exit", "queued enter", "queued exit"],
            "\(log.withLock { $0 })")

        // An empty queue takes a case at once.
        let third = TestSignal()
        let next = Task { try await lane.run { third.fire() } }
        try await third.wait()
        _ = try await next.value
    }

    /// A queued case whose task was cancelled keeps its place until its turn — the lane's wait does not see the
    /// task's cancellation — and at its turn runs nothing: the cancellation is thrown, the lane is handed on,
    /// and the next case runs at once.
    @Test func aCancelledQueuedCaseGivesTheLaneBack() async throws {
        let lane = MLTestLane()
        let active = TestSignal()
        let release = TestSignal()

        let first = Task {
            try await lane.run {
                active.fire()
                await release.wait(timeout: .seconds(30), "the active lane case was not released")
            }
        }
        try await active.wait()
        let queued = Task { try await lane.run {} }
        try await TestSupport.waitUntil("the case was not queued behind the active one") { lane.waiting == 1 }
        queued.cancel()
        release.fire()
        _ = try await first.value
        await #expect(throws: CancellationError.self) { try await queued.value }

        // The lane went free: the next case runs at once.
        let third = TestSignal()
        let next = Task { try await lane.run { third.fire() } }
        try await third.wait()
        _ = try await next.value
    }

    // MARK: The vision retry

    /// One operation timeout of the ML runtime is retried and the next attempt answers; the wrapped recognizer
    /// was called exactly twice.
    @Test func oneVisionOperationTimeoutIsRetried() async throws {
        let lines = [RecognizedLine(text: "Erste Zeile")]
        let scripted = ScriptedRecognizer { attempt in
            if attempt == 1 { throw FakedMLError.operationTimeout }
            return lines
        }
        let recognized = try await RetryingVisionRecognizer(scripted).recognizeText(in: try probeImage())
        #expect(recognized == lines)
        #expect(scripted.count == 2)
    }

    /// Vision's own wrapper of the timeout (`TextRecognition.CRImageReaderError`, any locale) is retried too —
    /// the gate's 20:22Z run threw it where the 20:31Z run threw the runtime's raw error.
    @Test func visionsOwnWrapperOfTheTimeoutIsRetried() async throws {
        let lines = [RecognizedLine(text: "Erste Zeile")]
        let scripted = ScriptedRecognizer { attempt in
            if attempt == 1 { throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1) }
            return lines
        }
        let recognized = try await RetryingVisionRecognizer(scripted).recognizeText(in: try probeImage())
        #expect(recognized == lines)
        #expect(scripted.count == 2)
    }

    /// A timeout that persists is thrown unchanged after the third attempt, and nothing is retried beyond it.
    @Test func aVisionOperationTimeoutThatPersistsIsThrownAfterThreeAttempts() async throws {
        let scripted = ScriptedRecognizer { _ in throw FakedMLError.operationTimeout }
        await #expect(throws: FakedMLError.self) {
            try await RetryingVisionRecognizer(scripted).recognizeText(in: try probeImage())
        }
        #expect(scripted.count == RetryingVisionRecognizer.maximumAttempts)
    }

    /// Any other error of the recognition is thrown at the first attempt, whatever it is.
    @Test func anyOtherVisionErrorIsThrownAtTheFirstAttempt() async throws {
        let other = CocoaError(.fileReadUnknown)
        let scripted = ScriptedRecognizer { _ in throw other }
        await #expect(throws: CocoaError.self) {
            try await RetryingVisionRecognizer(scripted).recognizeText(in: try probeImage())
        }
        #expect(scripted.count == 1, "an error that is not the runtime's timeout is never retried")
    }

    /// The timeout's two observed shapes match, code included, and nothing else does: not another code of the
    /// same shapes, not another message, not a near-miss domain, not an unrelated error. Widening the matcher to
    /// any code fails this case and the retry cases below.
    @Test func theTimeoutMatcherMatchesExactlyTheTwoObservedShapes() {
        #expect(TransientMLFailure.isVisionOperationTimeout(FakedMLError.operationTimeout))
        #expect(
            TransientMLFailure.isVisionOperationTimeout(NSError(domain: "TextRecognition.CRImageReaderError", code: 1)))
        #expect(
            !TransientMLFailure.isVisionOperationTimeout(
                FakedMLError("e5rtError(\"e5rt_stream_completion_handler call failed\", 11)")),
            "another code of the runtime's failure is not the observed timeout")
        #expect(
            !TransientMLFailure.isVisionOperationTimeout(
                NSError(domain: "TextRecognition.CRImageReaderError", code: 2)),
            "another code of the reader's domain is not the observed timeout")
        #expect(!TransientMLFailure.isVisionOperationTimeout(FakedMLError("e5rtError(\"other call failed\", 10)")))
        #expect(!TransientMLFailure.isVisionOperationTimeout(FakedMLError("TextRecognition.CRImageReader")))
        #expect(!TransientMLFailure.isVisionOperationTimeout(CocoaError(.fileReadUnknown)))
        #expect(!TransientMLFailure.isVisionOperationTimeout(TextBudget.Failure.noRoom))
    }

    /// Another code of the same shapes is not the observed timeout: it is thrown at the first attempt, like
    /// every error the matchers do not name.
    @Test func anotherCodeOfTheSameShapesIsThrownAtTheFirstAttempt() async throws {
        let runtime = ScriptedRecognizer { _ in
            throw FakedMLError("e5rtError(\"e5rt_stream_completion_handler call failed\", 11)")
        }
        await #expect(throws: FakedMLError.self) {
            try await RetryingVisionRecognizer(runtime).recognizeText(in: try probeImage())
        }
        #expect(runtime.count == 1, "another code of the runtime's failure is never retried")

        let reader = ScriptedRecognizer { _ in
            throw NSError(domain: "TextRecognition.CRImageReaderError", code: 2)
        }
        await #expect(throws: NSError.self) {
            try await RetryingVisionRecognizer(reader).recognizeText(in: try probeImage())
        }
        #expect(reader.count == 1, "another code of the reader's domain is never retried")
    }

    // MARK: The classification retry

    /// One `noRoom` of a late context-size answer is retried and the next attempt classifies.
    @Test func oneNoRoomIsRetried() async throws {
        let suggestion = ClassificationSuggestion(title: "Jahresabrechnung")
        let scripted = ScriptedClassifier { attempt in
            if attempt == 1 { throw TextBudget.Failure.noRoom }
            return suggestion
        }
        let answer = try await NoRoomRetryingClassifier(scripted).classify(
            text: "Rechnung", known: KnownMetadata())
        #expect(answer == suggestion)
        #expect(scripted.count == 2)
    }

    /// A `noRoom` that persists — the fixed part of a request that really leaves no room — is thrown unchanged
    /// after the third attempt.
    @Test func aNoRoomThatPersistsIsThrownAfterThreeAttempts() async throws {
        let scripted = ScriptedClassifier { _ in throw TextBudget.Failure.noRoom }
        await #expect(throws: TextBudget.Failure.noRoom) {
            try await NoRoomRetryingClassifier(scripted).classify(text: "Rechnung", known: KnownMetadata())
        }
        #expect(scripted.count == NoRoomRetryingClassifier.maximumAttempts)
    }

    /// Any other error of a classification is thrown at the first attempt: not every failed attempt becomes a
    /// retry, only the late metadata answer does.
    @Test func anyOtherClassificationErrorIsThrownAtTheFirstAttempt() async throws {
        let other = CocoaError(.fileReadUnknown)
        let scripted = ScriptedClassifier { _ in throw other }
        await #expect(throws: CocoaError.self) {
            try await NoRoomRetryingClassifier(scripted).classify(text: "Rechnung", known: KnownMetadata())
        }
        #expect(scripted.count == 1, "an error that is not noRoom is never retried")
    }

    /// The page image both recognition counter-proofs recognise: small, rendered, never read by the stubs.
    private func probeImage() throws -> CGImage {
        try #require(TestPDF.pageImage(lines: ["Probe"]))
    }
}
