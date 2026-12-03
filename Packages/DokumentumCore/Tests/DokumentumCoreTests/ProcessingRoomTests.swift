import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import Synchronization
import Testing

@testable import DokumentumCore

/// A stage that counts its calls and hands the room on: the stage the room tests run.
final class CountingStage: ProcessingStage {
    let inner: DocumentStage
    private let calls = Mutex(0)

    init(_ inner: DocumentStage) {
        self.inner = inner
    }

    var count: Int { calls.withLock { $0 } }

    func process(pdfData: Data, progress: @escaping ProcessingProgress) async throws -> ProcessingResult {
        calls.withLock { $0 += 1 }
        return try await inner.process(pdfData: pdfData, progress: progress)
    }

    func availableRoom() -> Int64? { inner.availableRoom() }
}

/// A document without room for its layer (#44, part 1; the maintainer's option B, the addendum's tests 17 to 19, E1
/// of its review): deferred, `pending` again (or `failed`, as the claim write found it) with its claim released and
/// its attempts as before, and tried again only once a read found the room.
extension ProcessingQueueTests {
    static let roomLines = ["Fälligkeit: 15.12.2026", "80331 München"]

    /// The state a deferred document had before its claim write, in test 17.
    enum Before: String, CaseIterable, CustomTestStringConvertible {
        case pending, failed
        var testDescription: String { rawValue }
    }

    /// Test 17 (E1): a document with one earlier failed attempt on this device (counter 1, `lastAttemptAt` t0) whose
    /// stage throws the deferral: after the run it holds the state the claim write replaced (`pending`, or `failed`
    /// when another device gave it up) with no claim, the counter is still 1 with t0, nothing of the result is
    /// written, `report.deferred` is 1, and `nextRetry` and `nextWake` are 10 minutes on. *Counter-proofs:* handling
    /// the deferral as a thrown stage gives counter 2 and a backoff from now; leaving out the release write leaves
    /// `processing` with this device's claim; leaving out `nextRetry` gives `nextWake == nil`; writing `pending`
    /// always fails the `failed` case.
    @Test(arguments: Before.allCases)
    func aDocumentWithoutRoomIsPendingAgainAndKeepsItsAttempts(_ before: Before) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let t0 = clock.now
        let id = try store.insert(
            stateRaw: before.rawValue, device: before == .failed ? deviceB : "",
            claimedAt: before == .failed ? t0 : nil, pageCount: 2)
        let pdf = try store.pdfData(of: id)
        let failures = store.failures(deviceA)
        failures.fail(failures.begin(id, at: t0))
        clock.advance(by: 2 * 60)
        let stage = ClosureStage { _, progress in
            progress(0, 1)
            throw ProcessingDeferral.noRoom(need: 1 << 30)
        }

        let report = await store.queue(deviceA, failures: failures, stage: stage, clock: clock).run()

        let row = try store.row(id)
        #expect(row.stateRaw == before.rawValue)
        #expect(row.deviceID == "")
        #expect(row.claimedAt == nil)
        #expect(row.pageCount == 2)
        #expect(failures.entry(for: id) == ProcessingFailures.Entry(attempts: 1, lastAttemptAt: t0))
        #expect(try store.text(of: id).source == TextSource.none)
        #expect(try store.pdfData(of: id) == pdf)
        #expect(try store.fileSize(of: id) == 0)
        #expect(report.deferred == 1)
        #expect(report.failures == 0)
        let wake = clock.now.addingTimeInterval(ProcessingQueue.roomRetry)
        #expect(report.nextRetry == wake)
        #expect(report.nextWake == wake)
    }

    /// Test 18: after a deferral (the real stage, no room before the text), a second run at once loads nothing,
    /// runs no stage and saves nothing, with the same `nextRetry`; 10 minutes on with the room still short, the same,
    /// and `nextRetry` 10 minutes after that read (never a wake in the past); with the room raised and 10 more
    /// minutes, the stage runs and the document is `done` with its layer. *Counter-proofs:* without the room wait,
    /// run 1 calls the stage and saves twice; not moving `retryAt` in run 2 gives a `nextRetry` that is not later
    /// than now; a wait that ignores the room calls the stage in run 2.
    @Test func aDocumentWaitingForRoomDoesNotSpin() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let source = TestPDF.makeImageOnly(pages: [Self.roomLines])
        let id = try store.insert(device: deviceA, claimedAt: clock.now, pdf: source)
        let need = 2 * Int64(source.count) + TextLayer.roomMargin
        let room = RoomSeam(free: need - 1)
        let recognizer = StubRecognizer.boxed(Self.roomLines)
        let stage = CountingStage(
            DocumentStage(
                recognizer: recognizer, textLayer: TextLayer(availableCapacity: room.capacity),
                workRoot: try TestSupport.makeTemporaryDirectory()))
        let loads = Mutex(0)
        let queue = store.queue(
            deviceA, stage: stage, clock: clock,
            hooks: ProcessingQueue.Hooks(willLoad: { _ in loads.withLock { $0 += 1 } }))

        let deferral = await queue.run()
        #expect(deferral.deferred == 1)
        #expect(recognizer.count == 0)
        let firstRetry = try #require(deferral.nextRetry)

        let atOnce = await queue.run()
        #expect(stage.count == 1)
        #expect(loads.withLock { $0 } == 1)
        #expect(atOnce.saves == 0)
        #expect(atOnce.nextRetry == firstRetry)

        clock.advance(by: ProcessingQueue.roomRetry)
        let stillShort = await queue.run()
        #expect(stage.count == 1)
        #expect(loads.withLock { $0 } == 1)
        #expect(stillShort.saves == 0)
        let nextRetry = try #require(stillShort.nextRetry)
        #expect(nextRetry > clock.now, "a wake in the past")
        #expect(nextRetry == clock.now.addingTimeInterval(ProcessingQueue.roomRetry))

        room.set(free: need)
        clock.advance(by: ProcessingQueue.roomRetry)
        let found = await queue.run()
        #expect(stage.count == 2)
        #expect(found.done == 1)
        #expect(found.layered == 1)
        #expect(try store.row(id).stateRaw == "done")
        #expect(queue.roomWaits.wait(for: id) == nil)
    }

    /// Test 19: the real stage, a 16-page image PDF (two chunks), the room failing after chunk 1 is drawn: the
    /// document is `pending` with no claim and its stored bytes, the recorded need is 2 × max(source, W × 16 ÷ 8)
    /// + 64 MiB (W the work folder's bytes at the stop), and another device's decision on the row is
    /// `.process(.claim)`. A second run here, with the room at 2 × the source + 64 MiB (below the need) and the clock
    /// past `retryAt`, runs no stage. *Counter-proofs:* keeping the claim makes the other device's decision
    /// `.wait(.claimedElsewhere)`; recording 2 × the source + 64 MiB as the need makes the second run call the stage.
    @Test func aStopWhileLayeringLetsTheOtherDeviceTakeIt() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let source = TestPDF.makeImageOnly(pages: (1...16).map { ["Seite \($0)"] })
        let id = try store.insert(device: deviceA, claimedAt: clock.now, pdf: source)
        let room = RoomSeam()
        let stopped = Mutex<Int64>(0)
        let workRoot = try TestSupport.makeTemporaryDirectory()
        let textLayer = TextLayer(
            availableCapacity: room.capacity,
            events: { event in
                guard case .contextClosed(0, let file) = event else { return }
                stopped.withLock { $0 = TextLayer.workBytes(in: file.deletingLastPathComponent()) }
                room.setLow()
            })
        let stage = CountingStage(
            DocumentStage(recognizer: StubRecognizer.boxed(Self.roomLines), textLayer: textLayer, workRoot: workRoot))
        let failures = store.failures(deviceA)
        let queue = store.queue(deviceA, failures: failures, stage: stage, clock: clock)

        let report = await queue.run()

        #expect(report.deferred == 1)
        let row = try store.row(id)
        #expect(row.stateRaw == "pending")
        #expect(row.deviceID == "")
        #expect(row.claimedAt == nil)
        #expect(try store.pdfData(of: id) == source)
        #expect(TestSupport.entries(in: workRoot) == [])
        let work = stopped.withLock { $0 }
        try #require(work > 0)
        let need = 2 * max(Int64(source.count), work * 16 / 8) + TextLayer.roomMargin
        let wait = try #require(queue.roomWaits.wait(for: id))
        #expect(wait.need == need)
        let input = ProcessingClaimInput(state: .pending, deviceID: row.deviceID, claimedAt: row.claimedAt)
        #expect(
            ProcessingClaimRules.decide(input, thisDevice: deviceB, failures: 0, now: clock.now) == .process(.claim))

        let short = 2 * Int64(source.count) + TextLayer.roomMargin
        try #require(short < need)
        let next = CountingStage(
            DocumentStage(
                recognizer: StubRecognizer.boxed(Self.roomLines),
                textLayer: TextLayer(availableCapacity: { _ in short }), workRoot: workRoot))
        clock.advance(by: ProcessingQueue.roomRetry)
        let second = await store.queue(deviceA, failures: failures, stage: next, clock: clock).run()
        #expect(next.count == 0, "the stage ran below the recorded need")
        #expect(second.waiting == 1)
        #expect(second.saves == 0)
        #expect(try store.row(id).stateRaw == "pending")
    }

    /// E3: a stored `retryAt` more than one wait ahead (this device's clock was set back) counts as one wait from
    /// now. The run loads nothing and runs no stage, `nextRetry` is now + `roomRetry`, and the stored wait moves
    /// to that time. *Counter-proof:* without the clamp `nextRetry` is the stored time an hour on.
    @Test func aRetryTimeFarAheadIsOneWaitFromNow() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try store.insert()
        let stage = CountingStage(DocumentStage(recognizer: StubRecognizer(), workRoot: testWorkRoot))
        let queue = store.queue(deviceA, stage: stage, clock: clock)
        queue.roomWaits.set(
            ProcessingRoomWaits.Wait(need: 1 << 30, retryAt: clock.now.addingTimeInterval(60 * 60)), for: id)

        let report = await queue.run()

        let oneWait = clock.now.addingTimeInterval(ProcessingQueue.roomRetry)
        #expect(stage.count == 0)
        #expect(report.waiting == 1)
        #expect(report.nextRetry == oneWait)
        #expect(queue.roomWaits.wait(for: id) == ProcessingRoomWaits.Wait(need: 1 << 30, retryAt: oneWait))
    }

    /// E3: the queue's run forgets the room waits of documents that are `done` or gone, and keeps the wait of an
    /// open one. *Counter-proof:* without `roomWaits?.forget(gone)` in `forgetCounters` the two waits stay.
    @Test func roomWaitsOfDoneAndGoneDocumentsAreForgotten() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let open = try store.insert()
        let done = try store.insert(stateRaw: "done")
        let gone = UUID()
        let stage = CountingStage(DocumentStage(recognizer: StubRecognizer(), workRoot: testWorkRoot))
        let queue = store.queue(deviceA, stage: stage, clock: clock)
        let wait = ProcessingRoomWaits.Wait(
            need: 1 << 30, retryAt: clock.now.addingTimeInterval(ProcessingQueue.roomRetry))
        for id in [open, done, gone] { queue.roomWaits.set(wait, for: id) }

        _ = await queue.run()

        #expect(Set(queue.roomWaits.documents) == [open])
        #expect(queue.roomWaits.wait(for: open) == wait)
        #expect(stage.count == 0)
    }
}
