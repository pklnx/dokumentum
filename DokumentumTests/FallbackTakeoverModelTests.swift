import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import Dokumentum

/// The take-over of the second fallback in the app (pklnx/dokumentum-legacy#54 item 11, part 2; plan §5, A1–A3, A5, A8–A10): which launches
/// get a model, its phases, its gate and availability, the session hide, the UI-test fixture and its availability
/// override. The model tests use a stub inspection and a stub run; the fixture and live tests use the real Core
/// inspection and take-over on stores in a temporary folder, never the archive's. The tests wait for the model's task,
/// a `Checkpoint` or a `TestSignal`; only the progress line, which has no signal, is polled.
@MainActor
struct FallbackTakeoverModelTests {
    typealias Model = FallbackTakeoverModel

    /// Inspections the stub returns, in order (`nil` once they are used up), and how often it was asked.
    final class Inspections: Sendable {
        private let queue: Mutex<[Model.Found?]>
        let calls = TestSignal()

        init(_ queue: [Model.Found?]) {
            self.queue = Mutex(queue)
        }

        func next() -> Model.Found? {
            calls.fire()
            return queue.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        }
    }

    /// The availability inputs, changed by the test; `gateReads` counts the reads of the gate.
    @MainActor final class Inputs {
        var syncs: Bool
        var syncOff: SyncOffReason?
        var gate: ArchiveImportGate
        var gateReads = 0

        init(syncs: Bool = false, syncOff: SyncOffReason? = nil, gate: ArchiveImportGate = .open) {
            self.syncs = syncs
            self.syncOff = syncOff
            self.gate = gate
        }

        var value: Model.Inputs {
            Model.Inputs(
                syncs: syncs, syncOff: { self.syncOff },
                gate: {
                    self.gateReads += 1
                    return self.gate
                })
        }
    }

    nonisolated static func report(
        _ end: FallbackTakeoverReport.End, imported: Int = 0, inTrash: Int = 0, forked: Int = 0, notTakenOver: Int = 0
    ) -> FallbackTakeoverReport {
        var report = FallbackTakeoverReport()
        report.end = end
        report.imported = imported
        report.inTrash = inTrash
        report.forked = forked
        report.notTakenOver = notTakenOver
        return report
    }

    typealias Run = @Sendable (@escaping Model.CoreGate, @escaping Model.Progress) async -> FallbackTakeoverReport

    nonisolated static func found(
        offered: Int = 3, inTrash: Int = 1, status: FallbackTakeoverRecord.Status = .valid,
        runs: TestSignal = TestSignal(),
        run: @escaping Run = { _, _ in report(.finished, imported: 3, inTrash: 1) }
    ) -> Model.Found {
        Model.Found(offered: offered, inTrash: inTrash, recordStatus: status) { gate, progress in
            runs.fire()
            return await run(gate, progress)
        }
    }

    private func model(_ inspections: Inspections, _ inputs: Inputs = Inputs(), allowsRelease: Bool = true) -> Model {
        Model(inspect: { inspections.next() }, inputs: inputs.value, allowsRelease: allowsRelease)
    }

    /// Starts the model and waits for its inspection.
    private func started(_ model: Model) async {
        model.start()
        await model.task?.value
    }

    // MARK: - A1: which launches get a model

    /// A1 (B3). No model for a refused launch, the fallback launch itself, an in-memory store, a CloudKit choice that
    /// opened locally, a missing fallback URL, a fallback that is the store's own file, a test run, and any `-UITest*`
    /// launch (`-UITestSyncStatus` on a CloudKit choice, `-UITestLocalStore` alone, `-UITestFallbackArchive` without the
    /// local store); a live one for CloudKit/CloudKit and local/local; the fixture's kind, which never releases, for
    /// `-UITestLocalStore` with `-UITestFallbackArchive`. Counter-proof: drop the `-UITest` check in `kind` → the
    /// `-UITestSyncStatus` launch gets a model.
    @Test func onlyEligibleLaunchesGetAModel() {
        let folder = URL(filePath: "/tmp/DokumentumTakeoverA1", directoryHint: .isDirectory)
        let store = folder.appending(path: "Dokumentum.store")
        let fallback = folder.appending(path: "Dokumentum-local.store")
        func kind(
            _ choice: StoreChoice, _ opened: ArchiveStore.OpenedStore, refusal: StoreRefused? = nil,
            fallbackURL: URL? = fallback, storeURL: URL? = store, arguments: [String] = ["app"],
            isRunningTests: Bool = false
        ) -> FallbackTakeoverLaunch.Kind? {
            FallbackTakeoverLaunch.kind(
                launchStore: LaunchStore(choice: choice, opened: opened, refusal: refusal), fallbackURL: fallbackURL,
                storeURL: storeURL, arguments: arguments, isRunningTests: isRunningTests)
        }

        #expect(kind(.cloudKit, .cloudKit) == .live)
        #expect(kind(.local, .local) == .live)
        #expect(kind(.cloudKit, .cloudKit)?.allowsRelease == true)

        #expect(kind(.local, .local, refusal: StoreRefused(.tooNew)) == nil, "a refused launch")
        #expect(kind(.local, .localFallback) == nil, "the fallback launch")
        #expect(kind(.cloudKit, .localFallback) == nil, "a CloudKit choice on the fallback")
        #expect(kind(.cloudKit, .local) == nil, "a CloudKit choice that opened locally")
        #expect(kind(.inMemory(seed: true), .sampleData, fallbackURL: nil) == nil, "an in-memory store")
        #expect(kind(.inMemory(seed: false), .inMemory) == nil, "an in-memory choice with a URL")
        #expect(kind(.local, .local, fallbackURL: nil) == nil, "no fallback URL")
        #expect(kind(.local, .local, fallbackURL: store) == nil, "the fallback is the store's file")
        #expect(
            kind(.local, .local, fallbackURL: folder.appending(path: "x/../Dokumentum.store")) == nil,
            "the store's file, not standardized")
        #expect(kind(.cloudKit, .cloudKit, isRunningTests: true) == nil, "a test run")

        #expect(
            kind(.cloudKit, .cloudKit, arguments: ["app", "-UITestSyncStatus", "noAccount"]) == nil,
            "-UITestSyncStatus on a CloudKit choice")
        #expect(kind(.local, .local, arguments: ["app", "-UITestLocalStore", "A1"]) == nil, "-UITestLocalStore alone")
        #expect(
            kind(.local, .local, arguments: ["app", "-UITestFallbackArchive", "pending"]) == nil,
            "-UITestFallbackArchive without -UITestLocalStore")
        #if DEBUG
            let fixture = ["app", "-UITestLocalStore", "A1", "-UITestFallbackArchive", "pending"]
            #expect(kind(.local, .local, arguments: fixture) == .uiTestFixture)
            #expect(kind(.local, .local, arguments: fixture)?.allowsRelease == false, "the fixture's launch releases")
            #expect(
                kind(.local, .local, arguments: ["app", "-UITestLocalStore", "A1", "-UITestFallbackArchive", "junk"])
                    == nil, "an unknown mode")
        #endif
    }

    // MARK: - A2: phases, Cancel, failure, OK

    /// A2. Inspecting shows nothing; the offer counts the documents; "Take Over" prepares, shows its progress, ends with
    /// the result; "OK" after a run that took something over inspects again, and with nothing left the bar is hidden.
    /// Counter-proof: let `acknowledge` hide without inspecting → the second inspection never comes.
    @Test func theRunGoesFromTheOfferToTheResultAndOKInspectsAgain() async throws {
        let prepared = Checkpoint()
        let progressed = Checkpoint()
        defer {
            prepared.release()
            progressed.release()
        }
        let inspections = Inspections([
            Self.found { _, progress in
                await prepared.pass()
                progress(ArchiveImportProgress(done: 1, total: 3))
                await progressed.pass()
                return Self.report(.finished, imported: 2, inTrash: 1, forked: 1)
            }
        ])
        let model = model(inspections)
        #expect(model.phase == .inspecting && !model.phase.showsBar)
        await started(model)
        #expect(model.phase == .offer(.init(count: 3, inTrash: 1)))
        #expect(model.availability == .on)

        model.takeOver()
        #expect(model.phase == .preparing && model.isRunning)
        await prepared.reached()
        #expect(model.phase == .preparing)
        prepared.release()
        await progressed.reached()
        try await TestSupport.waitUntil("no progress line") {
            model.phase == .running(ArchiveImportProgress(done: 1, total: 3))
        }
        progressed.release()
        await model.task?.value
        #expect(model.phase == .ended(.init(end: .finished, imported: 2, inTrash: 1, forked: 1)))
        #expect(!model.isRunning)

        model.acknowledge()
        await model.task?.value
        #expect(inspections.calls.count == 2, "OK did not inspect again")
        #expect(model.phase == .hidden)
        #expect(!model.isHiddenForSession)
    }

    /// A2, N3. After a run that took over nothing (cancelled, failed or finished with nothing), "OK" hides the bar for
    /// the session without inspecting; a later `start` shows nothing either. After a failed run that took one document
    /// over, "OK" inspects again and the rest is offered. Counter-proof: inspect again after such a run too (drop the
    /// `takenOver == 0` branch of `acknowledge`) → the bar returns with the offer.
    @Test func aRunThatTookOverNothingHidesTheBarForTheSession() async throws {
        for end in [FallbackTakeoverReport.End.cancelled, .failed(code: "x"), .finished] {
            let inspections = Inspections([
                Self.found { _, _ in
                    await TestSupport.waitForCancellation()
                    return Self.report(end, notTakenOver: end == .finished ? 3 : 0)
                },
                Self.found(),
            ])
            let model = model(inspections)
            await started(model)
            model.takeOver()
            model.cancel()
            await model.task?.value
            guard case .ended(let result) = model.phase else {
                Issue.record("\(end): \(model.phase)")
                continue
            }
            #expect(result.takenOver == 0, "\(end)")
            model.acknowledge()
            await model.task?.value
            #expect(model.phase == .hidden, "\(end)")
            #expect(model.isHiddenForSession, "\(end)")
            #expect(inspections.calls.count == 1, "\(end): OK inspected again")
            model.start()
            await model.task?.value
            #expect(model.phase == .hidden, "\(end): the bar came back in the same session")
        }

        let inspections = Inspections([
            Self.found { _, _ in Self.report(.failed(code: "x"), imported: 1) },
            Self.found(offered: 2, inTrash: 0),
        ])
        let model = model(inspections)
        await started(model)
        model.takeOver()
        await model.task?.value
        #expect(model.phase == .ended(.init(end: .failed, imported: 1)))
        model.acknowledge()
        await model.task?.value
        #expect(model.phase == .offer(.init(count: 2, inTrash: 0)), "the rest was not offered")
    }

    /// Cancel reaches the run as a task cancellation; a cancelled run with documents taken over shows its count.
    @Test func cancelStopsTheRunAndKeepsWhatItTookOver() async {
        let inspections = Inspections([
            Self.found { _, _ in
                await TestSupport.waitForCancellation()
                return Self.report(.cancelled, imported: 2)
            }
        ])
        let model = model(inspections)
        await started(model)
        model.takeOver()
        model.cancel()
        await model.task?.value
        #expect(model.phase == .ended(.init(end: .cancelled, imported: 2)))
    }

    /// #61: a run whose group save had no room ends `.noRoom` with what it took over, not `.failed`; "OK" inspects
    /// again and offers the rest. *Counter-proof:* mapping the report's `.noRoom` to `.failed` fails the phase.
    @Test func aRunWithoutRoomEndsNoRoom() async {
        let inspections = Inspections([
            Self.found { _, _ in Self.report(.noRoom, imported: 1) },
            Self.found(offered: 2, inTrash: 0),
        ])
        let model = model(inspections)
        await started(model)
        model.takeOver()
        await model.task?.value
        #expect(model.phase == .ended(.init(end: .noRoom, imported: 1)))
        model.acknowledge()
        await model.task?.value
        #expect(model.phase == .offer(.init(count: 2, inTrash: 0)), "the rest is offered again")
    }

    /// Nothing is offered for no fallback, an unreadable one or nothing left to take over.
    @Test func nothingToOfferShowsNothing() async {
        for found in [nil, Self.found(offered: 0, inTrash: 0)] {
            let model = model(Inspections([found]))
            await started(model)
            #expect(model.phase == .hidden)
            model.takeOver()
            #expect(model.task == nil && model.phase == .hidden, "a take-over without an offer")
        }
    }

    // MARK: - A10

    /// A10 (rev 5, N3). An inspection whose record cannot be read shows nothing, even with documents to offer, and no
    /// take-over can run. Counter-proof: drop the `unavailable` check in `inspected` → the bar offers 3.
    @Test func anUnavailableRecordShowsNoNotice() async {
        let runs = TestSignal()
        let model = model(Inspections([Self.found(status: .unavailable(code: "EIO"), runs: runs)]))
        await started(model)
        #expect(model.phase == .hidden)
        model.takeOver()
        #expect(model.task == nil && runs.count == 0)
        for status in [FallbackTakeoverRecord.Status.missing, .damaged, .foreign, .valid] {
            let model = self.model(Inspections([Self.found(status: status)]))
            await started(model)
            #expect(model.phase == .offer(.init(count: 3, inTrash: 1)), "\(status)")
        }
    }

    // MARK: - A3: the gate

    /// A3. A syncing archive whose import gate is blocked offers the documents with "Take Over" off; the tap reads the
    /// gate again, so a gate that opened since the offer runs and one that closed since does not; a run Core finds
    /// blocked writes nothing and goes back to the offer. Counter-proof: drop `refreshGate()` from `takeOver` → the
    /// opened gate is not seen and nothing runs.
    @Test func theGateIsReadOnTheOfferAndAgainOnTheTap() async {
        let inputs = Inputs(syncs: true, gate: .blocked)
        let runs = TestSignal()
        let model = model(Inspections([Self.found(runs: runs)]), inputs)
        await started(model)
        #expect(model.phase == .offer(.init(count: 3, inTrash: 1)))
        #expect(model.availability == .waitingForImport)
        model.takeOver()
        #expect(model.task == nil && runs.count == 0, "a take-over on a blocked gate")

        inputs.gate = .open
        #expect(model.gate == .blocked, "the gate was read without a refresh")
        model.takeOver()
        await model.task?.value
        #expect(runs.count == 1, "the tap did not read the gate again")

        let closing = Inputs(syncs: true, gate: .open)
        let closingRuns = TestSignal()
        let closed = self.model(Inspections([Self.found(runs: closingRuns)]), closing)
        await started(closed)
        #expect(closed.availability == .on)
        closing.gate = .blocked
        closed.takeOver()
        #expect(closed.task == nil && closingRuns.count == 0, "the tap ran on a gate that had closed")
        #expect(closed.availability == .waitingForImport)
    }

    /// A3, N2. Core reads the gate through the model before it writes: a gate that closes between the tap and Core's
    /// read gives `.blocked`, and the model goes back to the offer with the reason.
    @Test func aRunCoreFindsBlockedGoesBackToTheOffer() async {
        let inputs = Inputs(syncs: true, gate: .open)
        let reached = Checkpoint()
        defer { reached.release() }
        let model = model(
            Inspections([
                Self.found { gate, _ in
                    await reached.pass()
                    var report = FallbackTakeoverReport()
                    report.end = await gate() == .open ? .finished : .blocked
                    return report
                }
            ]), inputs)
        await started(model)
        model.takeOver()
        await reached.reached()
        inputs.gate = .blocked
        reached.release()
        await model.task?.value
        #expect(model.phase == .offer(.init(count: 3, inTrash: 1)))
        #expect(model.availability == .waitingForImport)
    }

    // MARK: - A5: no account, iCloud unavailable

    /// A5 (B5, Q5). No account → `noAccount`; restricted, could not be determined, temporarily unavailable →
    /// `unavailable`; both with "Take Over" off whatever the gate; the account coming back turns it on (then the gate
    /// decides). Each has its own line. Counter-proof: map every `syncOff` reason to `waitingForImport` → the rows fail.
    @Test func noAccountAndUnavailableICloudHaveTheirOwnLine() async {
        let inputs = Inputs(syncs: true, syncOff: .noAccount, gate: .open)
        let runs = TestSignal()
        let model = model(Inspections([Self.found(runs: runs)]), inputs)
        await started(model)
        #expect(model.availability == .noAccount)
        #expect(FallbackTakeoverText.availability(.noAccount) == FallbackTakeoverText.noAccount)
        model.takeOver()
        #expect(model.task == nil && runs.count == 0)

        for reason in [SyncOffReason.restricted, .couldNotDetermine, .temporarilyUnavailable] {
            inputs.syncOff = reason
            #expect(model.availability == .unavailable, "\(reason)")
            model.takeOver()
            #expect(model.task == nil && runs.count == 0, "\(reason)")
        }
        #expect(FallbackTakeoverText.availability(.unavailable) == FallbackTakeoverText.unavailable)
        #expect(FallbackTakeoverText.availability(.waitingForImport) == FallbackTakeoverText.waitingForImport)
        #expect(FallbackTakeoverText.availability(.on) == nil)

        inputs.syncOff = nil
        inputs.gate = .blocked
        model.refreshGate()
        #expect(model.availability == .waitingForImport, "the account is back, the gate decides")
        inputs.gate = .open
        model.refreshGate()
        #expect(model.availability == .on)
        model.takeOver()
        await model.task?.value
        #expect(runs.count == 1)

        // A local archive is always on.
        let local = Inputs(syncs: false, syncOff: .noAccount, gate: .blocked)
        let onDevice = self.model(Inspections([Self.found()]), local)
        await started(onDevice)
        #expect(onDevice.availability == .on)
    }

    /// Maintainer decision of 2026-11-24 on pklnx/dokumentum-legacy#433: while a backup import or export is busy (`isExcluded`), "Take Over"
    /// is off with its own reason, on a local archive and on a syncing one whose gate is open; the account's reasons
    /// come first; once the import or export is done, it is on again. Counter-proof: drop the `busy` checks from
    /// `availability` → a busy local archive reads `.on`, with no line.
    @Test func aBusyImportOrExportGivesItsReason() async {
        /// Whether the backup import or export is busy, as the test sets it.
        @MainActor final class Busy {
            var value = true
        }
        let busy = Busy()
        for syncs in [false, true] {
            let runs = TestSignal()
            let model = model(Inspections([Self.found(runs: runs)]), Inputs(syncs: syncs, gate: .open))
            model.isExcluded = { busy.value }
            busy.value = true
            await started(model)
            #expect(model.availability == .busy, "syncs \(syncs)")
            #expect(FallbackTakeoverText.availability(.busy) == FallbackTakeoverText.importBusy)
            model.takeOver()
            #expect(model.task == nil && runs.count == 0, "syncs \(syncs): a take-over beside the backup")
            busy.value = false
            #expect(model.availability == .on, "syncs \(syncs)")
        }
        let noAccount = model(Inspections([Self.found()]), Inputs(syncs: true, syncOff: .noAccount, gate: .open))
        noAccount.isExcluded = { true }
        await started(noAccount)
        #expect(noAccount.availability == .noAccount, "the account's reason comes first")
    }

    // MARK: - A8, A9: the UI-test fixture

    #if DEBUG
        private static func name() -> String { "Takeover-\(UUID().uuidString.prefix(8))" }

        /// A new folder in the temporary directory; each test removes its own (`defer`).
        private static func temporaryFolder() throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appending(
                path: "FallbackTakeoverTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }

        /// The store file at `url`, local and never synced, through the live-path guard of `ArchiveStore.open`.
        private static func open(_ url: URL) throws -> ModelContainer {
            try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
        }

        /// A8 (delta N7). `openStore` writes the fixture's fallback only in its `-UITestLocalStore` block: at that
        /// folder's `Dokumentum-local.store`, the fallback URL it hands to `open`, with the fixture's documents;
        /// `-UITestFallbackArchive` without `-UITestLocalStore` writes nothing and names no mode. The opener is a spy on
        /// in-memory containers, as in `LaunchOpeningTests`. Counter-proof: write at `ArchiveStore.fallbackStoreURL`
        /// (the live-path guard refuses it, so nothing is written there) → the folder's file is missing.
        @Test func theFixtureWritesOnlyIntoTheLocalStoreFolder() throws {
            let arguments = ["-UITestLocalStore", Self.name(), "-UITestFallbackArchive", "pending"]
            defer { UITestLocalStore.removeFolder(arguments: arguments) }
            let folder = try #require(UITestLocalStore.folder(arguments: arguments))
            var fallbackURLs: [URL] = []
            let result = DokumentumApp.openStore(arguments: arguments) { choice, url, fallbackURL in
                fallbackURLs.append(fallbackURL)
                #expect(FileManager.default.fileExists(atPath: fallbackURL.path), "no fallback before the store opens")
                let made = ArchiveStore.makeContainer(
                    for: choice, at: url, fallbackURL: fallbackURL, opener: { _ in try makeInMemoryContainer() })
                return ArchiveStore.launchResult(from: made, requested: choice, url: url, fallbackURL: fallbackURL)
            }
            withExtendedLifetime(result.container) {}
            let written = UITestFallbackArchive.storeURL(in: folder)
            #expect(fallbackURLs == [written])
            #expect(result.fallbackURL == written)
            let fallback = try Self.open(written)
            let documents = try ModelContext(fallback).fetch(FetchDescriptor<Document>())
            #expect(documents.count == UITestFallbackArchive.documents.count)
            #expect(documents.filter { $0.deletedAt != nil }.count == 1)
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            // The fallback's file, its `-shm` and `-wal`, and SwiftData's `.Dokumentum-local_SUPPORT` folder: nothing else.
            #expect(names.allSatisfy { $0.contains("Dokumentum-local") }, "\(names)")

            let alone = ["-UITestFallbackArchive", "pending"]
            #expect(UITestFallbackArchive.mode(arguments: alone) == nil)
            #expect(UITestFallbackArchive.inputs(arguments: alone) == nil)
        }

        /// The fixture's writer refuses a live path before it writes anything, as `UITestRefusedStore`'s.
        @Test func theFixtureNeverWritesALivePath() throws {
            let temp = try Self.temporaryFolder()
            defer { try? FileManager.default.removeItem(at: temp) }
            let group = temp.appending(
                path: "Real/Group Containers/group.space.pklnx.dokumentum", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
            let link = temp.appending(path: "Link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: group)
            #expect(throws: ArchiveStore.LiveStorePathRefused.self) { try UITestFallbackArchive.write(in: link) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: group.path).isEmpty)
        }

        /// A9 (N5). The `blocked`, `noAccount` and `unavailable` modes stand in for a syncing archive: each shows its line
        /// with "Take Over" off on the fixture's local archive; the other modes, and every launch without both
        /// arguments, have no override. Counter-proof: return `nil` from `inputs` → the local archive is on and no line
        /// shows.
        @Test func theFixtureInjectsTheGateAndTheAccount() async {
            let base = ["-UITestLocalStore", Self.name(), "-UITestFallbackArchive"]
            let expected: [UITestFallbackArchive.Mode: Model.Availability] = [
                .blocked: .waitingForImport, .noAccount: .noAccount, .unavailable: .unavailable,
            ]
            for mode in UITestFallbackArchive.Mode.allCases {
                let inputs = UITestFallbackArchive.inputs(arguments: base + [mode.rawValue])
                guard let availability = expected[mode] else {
                    #expect(inputs == nil, "\(mode)")
                    continue
                }
                guard let inputs else {
                    Issue.record("\(mode): no override")
                    continue
                }
                let model = Model(inspect: { Self.found() }, inputs: inputs, allowsRelease: false)
                await started(model)
                #expect(model.availability == availability, "\(mode)")
                #expect(model.syncs, "\(mode)")
                #expect(FallbackTakeoverText.availability(model.availability) != nil, "\(mode): no line")
            }
            #expect(UITestFallbackArchive.inputs(arguments: ["-UITestFallbackArchive", "blocked"]) == nil)
            #expect(UITestFallbackArchive.excluded(arguments: base + ["busy"])?() == true, "busy: not excluded")
            #expect(UITestFallbackArchive.excluded(arguments: base + ["pending"]) == nil)
            #expect(UITestFallbackArchive.excluded(arguments: ["-UITestFallbackArchive", "busy"]) == nil)
            #expect(UITestFallbackArchive.inputs(arguments: ["-UITestLocalStore", Self.name()]) == nil)
        }

        // MARK: - The live model on the fixture

        /// The live model on stores in a temporary folder: the fixture's fallback and an empty main archive. The
        /// inspection offers the three documents (one in the Trash), "Take Over" takes them over with the real Core
        /// take-over (the fallback keeps them: part 2 deletes nothing), and "OK" inspects again and shows nothing.
        @Test func theLiveModelTakesOverTheFixturesDocuments() async throws {
            let folder = try Self.temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            try UITestFallbackArchive.write(in: folder)
            let primary = try Self.open(folder.appending(path: "Dokumentum.store"))
            let fallbackURL = UITestFallbackArchive.storeURL(in: folder)
            let model = Model.live(
                fallbackURL: fallbackURL, primary: primary, deviceID: "test-device", inputs: Inputs().value,
                allowsRelease: false)
            await started(model)
            #expect(model.phase == .offer(.init(count: 3, inTrash: 1)))

            model.takeOver()
            await model.task?.value
            #expect(model.phase == .ended(.init(end: .finished, imported: 3, inTrash: 1)))
            #expect(try ModelContext(primary).fetchCount(FetchDescriptor<Document>()) == 3)

            model.acknowledge()
            await model.task?.value
            #expect(model.phase == .hidden)
            #expect(!model.isHiddenForSession)
            let fallback = try Self.open(fallbackURL)
            #expect(try ModelContext(fallback).fetchCount(FetchDescriptor<Document>()) == 3, "the fallback lost rows")
        }

        /// Review B1 of pklnx/dokumentum-legacy#433: after a run that failed after its first document, the next offer, the next run's progress
        /// and its result agree. The fixture's three documents, its `failed` hooks for the first run (the real Core
        /// take-over); the next inspection offers 2, the second run's progress has the total 2 throughout and ends at
        /// 2 of 2, and it takes over 2. Counter-proof: Core hands the importer's progress through unchanged → the
        /// total is the folder's 3.
        @Test func aSecondRunCountsWhatItOffers() async throws {
            let folder = try Self.temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            try UITestFallbackArchive.write(in: folder)
            let primary = try Self.open(folder.appending(path: "Dokumentum.store"))
            let fallbackURL = UITestFallbackArchive.storeURL(in: folder)
            let record = FallbackArchive.makeRecordStore(fallbackURL: fallbackURL)
            let failing = UITestFallbackArchive.hooks(
                arguments: ["-UITestLocalStore", Self.name(), "-UITestFallbackArchive", "failed"])

            let firstInspection = await FallbackArchive.inspect(
                fallbackURL: fallbackURL, primary: primary, record: record)
            let first = try #require(
                Model.found(firstInspection, primary: primary, deviceID: "test-device", hooks: failing))
            #expect(first.offered == 3)
            let firstReport = await first.run({ .open }, { _ in })
            #expect(firstReport.imported == 1)

            let secondInspection = await FallbackArchive.inspect(
                fallbackURL: fallbackURL, primary: primary, record: record)
            let second = try #require(
                Model.found(secondInspection, primary: primary, deviceID: "test-device", hooks: .init()))
            #expect(second.offered == 2)
            let progress = Mutex<[ArchiveImportProgress]>([])
            let report = await second.run({ .open }, { value in progress.withLock { $0.append(value) } })
            let shown = progress.withLock { $0 }
            #expect(!shown.isEmpty && shown.allSatisfy { $0.total == second.offered }, "\(shown)")
            #expect(shown.last == ArchiveImportProgress(done: 2, total: 2), "\(shown)")
            #expect(report.end == .finished && report.imported + report.forked == second.offered)
        }

        /// The fixture's `nothing` mode on the live model: every document is damaged, nothing is taken over, and "OK"
        /// hides the bar for the session.
        @Test func theFixturesNothingModeTakesOverNothing() async throws {
            let folder = try Self.temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            try UITestFallbackArchive.write(in: folder)
            let primary = try Self.open(folder.appending(path: "Dokumentum.store"))
            let arguments = ["-UITestLocalStore", Self.name(), "-UITestFallbackArchive", "nothing"]
            let model = Model.live(
                fallbackURL: UITestFallbackArchive.storeURL(in: folder), primary: primary, deviceID: "test-device",
                inputs: Inputs().value, allowsRelease: false, hooks: UITestFallbackArchive.hooks(arguments: arguments))
            await started(model)
            model.takeOver()
            await model.task?.value
            #expect(model.phase == .ended(.init(end: .finished, notTakenOver: 3)))
            #expect(try ModelContext(primary).fetchCount(FetchDescriptor<Document>()) == 0)
            model.acknowledge()
            #expect(model.phase == .hidden && model.isHiddenForSession)
        }
    #endif
}
