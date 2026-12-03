import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import Dokumentum

/// The release in the app (pklnx/dokumentum-legacy#54 item 11, part 3; plan §5, R7): the model runs Core's pass quietly, never on the UI-test
/// fixture's launch, and never beside a run; the Sync lab's fallback line; the Debug seed of the device checks. The live
/// tests use the real Core inspection, take-over and release on stores in a temporary folder, never the archive's.
@MainActor
struct FallbackReleaseModelTests {
    typealias Model = FallbackTakeoverModel

    /// Every release pass of the model, until none is left (a pass asked for meanwhile starts after the one before).
    private func releasesEnded(_ model: Model) async {
        while let task = model.releaseTask { await task.value }
    }

    /// A model on stub inspections: one offer of 3 whose run is `run`, then nothing; its passes count in `passes`, and
    /// each finds a document waiting for an export, so the model keeps its releaser.
    private func stubModel(passes: TestSignal, run: @escaping FallbackTakeoverModelTests.Run) -> Model {
        let releaser = Model.Releaser {
            passes.fire()
            var report = FallbackArchive.ReleaseReport()
            report.waitingForExport = 1
            return report
        }
        let queue = Mutex<[Model.Found?]>([
            Model.Found(offered: 3, inTrash: 0, recordStatus: .valid, releaser: releaser) { gate, progress in
                await run(gate, progress)
            }
        ])
        return Model(
            inspect: { queue.withLock { $0.isEmpty ? nil : $0.removeFirst() } },
            inputs: Model.Inputs(syncs: false, syncOff: { nil }, gate: { .open }), allowsRelease: true)
    }

    /// No pass starts while a take-over runs, also when an export ended meanwhile: it runs once the run has ended.
    /// Counter-proof: drop the run from `requestRelease`'s wait (the pass starts beside the run).
    @Test func noPassRunsBesideATakeOver() async {
        let passes = TestSignal()
        let model = stubModel(passes: passes) { _, _ in
            await TestSupport.waitForCancellation()
            return FallbackTakeoverModelTests.report(.cancelled, imported: 1)
        }
        model.start()
        await model.task?.value
        await releasesEnded(model)
        #expect(passes.count == 1, "the inspection's pass")
        model.takeOver()
        #expect(model.isRunning)
        model.exportEnded()
        #expect(model.releaseTask == nil, "a pass beside the take-over")
        model.cancel()
        await model.task?.value
        await releasesEnded(model)
        #expect(passes.count == 2)
        #expect(model.phase == .ended(.init(end: .cancelled, imported: 1)))
    }

    /// A launch that may not release asks for no pass, whatever is observed.
    @Test func aModelThatMayNotReleaseRunsNoPass() async {
        let passes = TestSignal()
        let releaser = Model.Releaser {
            passes.fire()
            return FallbackArchive.ReleaseReport()
        }
        let found = Model.Found(offered: 0, inTrash: 0, recordStatus: .valid, releaser: releaser) { _, _ in
            FallbackTakeoverReport()
        }
        let model = Model(
            inspect: { found }, inputs: Model.Inputs(syncs: false, syncOff: { nil }, gate: { .open }),
            allowsRelease: false)
        model.start()
        await model.task?.value
        model.exportEnded()
        await releasesEnded(model)
        #expect(passes.count == 0)
    }

    /// The account each release pass goes by (the amendment for N2 of the review of pklnx/dokumentum-legacy#438): the monitor's CloudKit user
    /// while the account is available; none without a monitor or while it is not available.
    @Test func thePassGoesByTheAvailableAccount() async {
        #expect(Model.currentAccount(nil) == nil)
        for (state, expected) in [
            (AccountState.available, "USER-1"), (.noAccount, nil), (.temporarilyUnavailable, nil),
        ] {
            let answered = TestSignal()
            let monitor = CloudSyncMonitor(
                provider: AccountAnswer(state: state, user: "USER-1"), events: AsyncStream { $0.finish() },
                accountChanges: AsyncStream { $0.finish() },
                didUpdate: { update in if case .account = update { answered.fire() } })
            await answered.wait(for: 1, "the account did not answer")
            #expect(Model.currentAccount(monitor) == expected, "\(state)")
        }
    }

    /// D2 of the delta review of pklnx/dokumentum-legacy#438: an answer without a user (a failed fetch after a switch) leaves no account,
    /// although the monitor keeps the earlier user for the Sync lab; the next answer with a user gives that one.
    /// Counter-proof: go by `lastKnownUserRecordID` (the earlier account A stands for the new one).
    @Test func anAnswerWithoutAUserLeavesNoAccount() async {
        let provider = ChangingAccount(users: ["ACCOUNT-A", nil, "ACCOUNT-B"])
        let answered = TestSignal()
        let monitor = CloudSyncMonitor(
            provider: provider, events: AsyncStream { $0.finish() }, accountChanges: AsyncStream { $0.finish() },
            didUpdate: { update in if case .account(applied: true) = update { answered.fire() } })
        await answered.wait(for: 1, "the first answer")
        #expect(Model.currentAccount(monitor) == "ACCOUNT-A")
        monitor.refreshAccount()
        await answered.wait(for: 2, "the second answer")
        #expect(monitor.lastKnownUserRecordID == "ACCOUNT-A")
        #expect(Model.currentAccount(monitor) == nil, "an earlier answer's user stood for the account")
        monitor.refreshAccount()
        await answered.wait(for: 3, "the third answer")
        #expect(Model.currentAccount(monitor) == "ACCOUNT-B")
    }

    // MARK: - The live model

    #if DEBUG
        private static func name() -> String { "Release-\(UUID().uuidString.prefix(8))" }

        private static func temporaryFolder() throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appending(
                path: "FallbackReleaseModelTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }

        private static func open(_ url: URL) throws -> ModelContainer {
            try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
        }

        private static func documents(_ container: ModelContainer) throws -> Int {
            try ModelContext(container).fetchCount(FetchDescriptor<Document>())
        }

        private static let inputs = Model.Inputs(syncs: false, syncOff: { nil }, gate: { .open })

        /// R7 (B3). The UI-test fixture's launch (`-UITestLocalStore` with `-UITestFallbackArchive`) is the only
        /// `-UITest*` launch with a model, and its kind never releases: on its local archive, with a valid record after a
        /// real take-over, nothing leaves the fallback, after the run, after "OK" and after an export; Core's pass refuses
        /// as well. Counter-proof: `live` ignores `allowsRelease` (the three documents leave the fallback).
        @Test func aUITestLaunchNeverReleases() async throws {
            let folder = try Self.temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let arguments = ["-UITestLocalStore", Self.name(), "-UITestFallbackArchive", "pending"]
            let storeURL = folder.appending(path: "Dokumentum.store")
            let fallbackURL = UITestFallbackArchive.storeURL(in: folder)
            let kind = try #require(
                FallbackTakeoverLaunch.kind(
                    launchStore: LaunchStore(choice: .local, opened: .local), fallbackURL: fallbackURL,
                    storeURL: storeURL, arguments: arguments, isRunningTests: false))
            #expect(kind == .uiTestFixture && !kind.allowsRelease)
            try UITestFallbackArchive.write(in: folder)
            let primary = try Self.open(storeURL)
            let model = Model.live(
                fallbackURL: fallbackURL, primary: primary, deviceID: "test-device", inputs: Self.inputs,
                allowsRelease: kind.allowsRelease, archive: .local,
                hooks: UITestFallbackArchive.hooks(arguments: arguments))
            model.start()
            await model.task?.value
            model.takeOver()
            await model.task?.value
            #expect(model.phase == .ended(.init(end: .finished, imported: 3, inTrash: 1)))
            await releasesEnded(model)
            model.acknowledge()
            await model.task?.value
            model.exportEnded()
            await releasesEnded(model)
            let fallback = try Self.open(fallbackURL)
            #expect(try Self.documents(fallback) == 3, "the fixture's launch released")
            #expect(try Self.documents(primary) == 3)
            #expect(model.diagnostics.current.released == 0)

            let record = FallbackArchive.makeRecordStore(fallbackURL: fallbackURL)
            let holding = try #require(
                await FallbackArchive.inspect(fallbackURL: fallbackURL, primary: primary, record: record).holding)
            #expect(holding.recordStatus == .valid && holding.counts.recorded == 3)
            let report = await FallbackArchive.release(holding, from: primary, archive: .local, allowsRelease: false)
            #expect(report == FallbackArchive.ReleaseReport())
            #expect(try Self.documents(fallback) == 3)
        }

        /// The live model on a local archive releases at once after the take-over: the fallback keeps no document and
        /// its file, the archive keeps all three, the bar ends hidden, and the Sync lab's values say so.
        @Test func theLiveModelReleasesOnALocalArchive() async throws {
            let folder = try Self.temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            try UITestFallbackArchive.write(in: folder)
            let primary = try Self.open(folder.appending(path: "Dokumentum.store"))
            let fallbackURL = UITestFallbackArchive.storeURL(in: folder)
            let model = Model.live(
                fallbackURL: fallbackURL, primary: primary, deviceID: "test-device", inputs: Self.inputs,
                allowsRelease: true, archive: .local)
            model.start()
            await model.task?.value
            #expect(model.phase == .offer(.init(count: 3, inTrash: 1)))
            #expect(model.diagnostics.current.verdict == "readable" && model.diagnostics.current.pending == 3)
            await releasesEnded(model)
            model.takeOver()
            await model.task?.value
            await releasesEnded(model)
            let fallback = try Self.open(fallbackURL)
            #expect(try Self.documents(fallback) == 0)
            #expect(try Self.documents(primary) == 3)
            #expect(FileManager.default.fileExists(atPath: fallbackURL.path))
            #expect(model.diagnostics.current.released == 3)
            model.acknowledge()
            await model.task?.value
            #expect(model.phase == .hidden)
        }

        // MARK: - The Sync lab's line

        /// The fallback line of the Sync lab (plan §3): every value in the plan's order, the record's state, the
        /// per-launch export count, and a note on a launch that may not release; no model says so.
        @Test func theSyncLabShowsTheFallbackLine() {
            var values = Model.Diagnostics.Values()
            values.verdict = "readable"
            (values.pending, values.changed) = (2, 1)
            (values.waitingForExport, values.waitingForLaterLaunch, values.released) = (3, 4, 5)
            values.record = "valid"
            values.exportsThisLaunch = 6
            #expect(
                SyncLab.fallbackSummary(values, allowsRelease: true)
                    == """
                    readable, pending 2, changed 1, waiting for export 3, waiting for a later launch 4, released 5, \
                    record valid, exports this launch 6
                    """)
            #expect(SyncLab.fallbackSummary(values, allowsRelease: false).hasSuffix("(release off on this launch)"))
            let diagnostics = Model.Diagnostics()
            diagnostics.inspected(.unavailable(reason: "tooNew"))
            #expect(diagnostics.current.verdict == "unavailable(tooNew)")
            diagnostics.inspected(.none)
            #expect(diagnostics.current.verdict == "none")
            var report = FallbackArchive.ReleaseReport()
            (report.released, report.waitingForLaterLaunch, report.recordStatus) = (2, 1, .unavailable(code: "EIO"))
            diagnostics.released(report)
            diagnostics.released(report)
            #expect(diagnostics.current.released == 4 && diagnostics.current.waitingForLaterLaunch == 1)
            #expect(diagnostics.current.record == "unavailable(EIO)")
            diagnostics.countExports { 7 }
            #expect(diagnostics.current.exportsThisLaunch == 7)
        }

        // MARK: - The Debug seed

        /// `-DebugSeedFallbackArchive <n>` (device checks 1–3): the request, and the write into an absent or empty
        /// fallback only; a second launch with the argument writes nothing more. Never on a `-UITest*` launch, in a test
        /// run or for an in-memory store. Counter-proof: write without the "holds no document" check (6 documents).
        @Test func theDebugSeedWritesOnlyIntoAnEmptyFallback() throws {
            typealias Seed = DebugSeedFallbackArchive
            #expect(Seed.request(arguments: ["app"]) == nil)
            #expect(Seed.request(arguments: ["-DebugSeedFallbackArchive", "3"]) == .init(count: 3, megabytes: nil))
            #expect(
                Seed.request(arguments: ["-DebugSeedFallbackArchive", "30", "-DebugSeedFallbackPDFMegabytes", "4"])
                    == .init(count: 30, megabytes: 4))
            #expect(Seed.request(arguments: ["-DebugSeedFallbackArchive", "0"]) == nil)
            #expect(Seed.request(arguments: ["-DebugSeedFallbackArchive", "x"]) == nil)
            #expect(Seed.request(arguments: ["-DebugSeedFallbackArchive", "3", "-UITestSyncStatus", "off"]) == nil)

            let folder = try Self.temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appending(path: "Dokumentum-local.store")
            #expect(try Seed.write(.init(count: 3, megabytes: nil), at: url) == 3)
            #expect(try Seed.write(.init(count: 3, megabytes: nil), at: url) == 0)
            let fallback = try Self.open(url)
            let documents = try ModelContext(fallback).fetch(FetchDescriptor<Document>())
            #expect(documents.count == 3)
            #expect(documents.allSatisfy { $0.file?.pdfData?.isEmpty == false && $0.text != nil })

            let large = folder.appending(path: "Large/Dokumentum-local.store")
            #expect(try Seed.write(.init(count: 1, megabytes: 1), at: large) == 1)
            let size = try ModelContext(Self.open(large)).fetch(FetchDescriptor<DocumentFile>()).first?.pdfData?.count
            #expect((size ?? 0) >= 1_000_000)

            let untouched = folder.appending(path: "Untouched/Dokumentum-local.store")
            Seed.seed(
                arguments: ["-DebugSeedFallbackArchive", "3"], choice: .local,
                storeURL: folder.appending(path: "Untouched/Dokumentum.store"), fallbackURL: untouched,
                isRunningTests: true)
            Seed.seed(
                arguments: ["-DebugSeedFallbackArchive", "3"], choice: .inMemory(seed: false),
                storeURL: folder.appending(path: "Untouched/Dokumentum.store"), fallbackURL: untouched,
                isRunningTests: false)
            #expect(!FileManager.default.fileExists(atPath: untouched.path))
        }

        /// The seed's writer refuses a live path in a test run before it writes anything.
        @Test func theDebugSeedNeverWritesALivePath() throws {
            let temp = try Self.temporaryFolder()
            defer { try? FileManager.default.removeItem(at: temp) }
            let group = temp.appending(
                path: "Real/Group Containers/group.space.pklnx.dokumentum", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
            let link = temp.appending(path: "Link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: group)
            #expect(throws: ArchiveStore.LiveStorePathRefused.self) {
                try DebugSeedFallbackArchive.write(
                    .init(count: 1, megabytes: nil), at: link.appending(path: "Dokumentum-local.store"))
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: group.path).isEmpty)
        }
    #endif
}

/// An account that answers at once with `state` and `user`.
private struct AccountAnswer: AccountStatusProviding {
    let state: AccountState
    let user: String?
    func accountStatus() async -> AccountState { state }
    func userRecordID() async -> String? { user }
}

/// An available account whose user answers are `users`, in order (the last one repeats).
private final class ChangingAccount: AccountStatusProviding, Sendable {
    private let users: Mutex<[String?]>

    init(users: [String?]) {
        self.users = Mutex(users)
    }

    func accountStatus() async -> AccountState { .available }

    func userRecordID() async -> String? {
        users.withLock { $0.count > 1 ? $0.removeFirst() : $0.first ?? nil }
    }
}
