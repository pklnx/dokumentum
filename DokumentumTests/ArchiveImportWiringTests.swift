import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// The app's wiring of the backup import (pklnx/dokumentum-legacy#293, point 5), as `DokumentumApp.init` calls it: the gate (P8), the repair's
/// import events that refresh it, and the mutual exclusion with the export. A real `RepairScheduler` with a stub
/// runner and an injected import-event stream; the tests wait for the scheduler's `didHandleImport` signal, never for
/// time. That `DokumentumApp.init` calls `gate` and `follow` is read in review, not tested. The take-over of the second
/// fallback (pklnx/dokumentum-legacy#54 item 11, part 2) shares the follow and the exclusion (A4, A6).
@MainActor
struct ArchiveImportWiringTests {
    private static let ownStore = "store-A"

    private struct Stub: RepairRunning {
        func run(hasCompletedImport: Bool, dedupe: DedupeGate) async -> RepairReport? { RepairReport() }
    }

    private struct Setup {
        let scheduler: RepairScheduler
        let imports: AsyncStream<CloudImportEvent>.Continuation
        let handled: TestSignal
    }

    /// A started scheduler for `ownStore`, whose handled import events fire `handled` after the wiring's own hook.
    private func scheduler() throws -> Setup {
        let container = try makeInMemoryContainer()
        let observer = StoreChangeObserver(
            container: container, center: NotificationCenter(), sleep: ManualDebounce().sleep)
        let (events, imports) = AsyncStream<CloudImportEvent>.makeStream()
        let scheduler = RepairScheduler(
            runner: Stub(), observer: observer, storeIdentifier: Self.ownStore, importEvents: events, dedupe: .none)
        let handled = TestSignal()
        scheduler.didHandleImport = { _ in handled.fire() }
        scheduler.start()
        return Setup(scheduler: scheduler, imports: imports, handled: handled)
    }

    private func model(_ gate: @escaping @MainActor () -> ArchiveImportGate) -> ArchiveImportModel {
        ArchiveImportModel(
            check: { _, _ in
                ArchiveImportModel.Checked(summary: ArchiveImportSummary()) { _ in ArchiveImportReport() }
            }, gate: gate, syncs: true)
    }

    /// A CloudKit store that opened on CloudKit: blocked until a successful import of its own store; after a failed
    /// one, or a successful one of another store, still blocked. The model's gate follows the event without a call to
    /// `refreshGate` here. Counter-proof A: drop the assignment from `follow` → the model's gate stays `blocked` after
    /// the signal.
    @Test func theGateOpensAfterASuccessfulImportOfItsOwnStoreAndTheModelFollows() async throws {
        let setup = try scheduler()
        defer { setup.scheduler.stop() }
        let gate = ArchiveImportWiring.gate(
            launchStore: LaunchStore(choice: .cloudKit, opened: .cloudKit), repair: setup.scheduler)
        let model = model(gate)
        // `follow` sets the hook; a wrapper fires the signal after it.
        ArchiveImportWiring.follow(setup.scheduler, refreshing: [model])
        let wired = setup.scheduler.didHandleImport
        let handled = TestSignal()
        setup.scheduler.didHandleImport = { event in
            wired?(event)
            handled.fire()
        }
        #expect(gate() == .blocked && model.gate == .blocked)

        setup.imports.yield(CloudImportEvent(succeeded: false, storeIdentifier: Self.ownStore))
        await handled.wait(for: 1)
        #expect(gate() == .blocked && model.gate == .blocked, "a failed import opened the gate")

        setup.imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: "store-B"))
        await handled.wait(for: 2)
        #expect(gate() == .blocked && model.gate == .blocked, "an import of another store opened the gate")

        setup.imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: Self.ownStore))
        await handled.wait(for: 3)
        #expect(gate() == .open)
        #expect(model.gate == .open, "the model did not follow the import event")
    }

    /// Without a repair a CloudKit choice stays blocked; a CloudKit choice that opened `.local` stays blocked even
    /// after the flag; the local choice is open. Counter-proof B: `repair?.hasCompletedImport ?? true` → the nil case
    /// opens; hard-code `opened: .cloudKit` in `gate` → the fell-back case opens.
    @Test func theGateIsBlockedWithoutARepairAndWhenTheStoreFellBack() async throws {
        #expect(
            ArchiveImportWiring.gate(launchStore: LaunchStore(choice: .cloudKit, opened: .cloudKit), repair: nil)()
                == .blocked)

        let setup = try scheduler()
        defer { setup.scheduler.stop() }
        setup.imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: Self.ownStore))
        await setup.handled.wait(for: 1)
        #expect(setup.scheduler.hasCompletedImport)
        #expect(
            ArchiveImportWiring.gate(
                launchStore: LaunchStore(choice: .cloudKit, opened: .local), repair: setup.scheduler)() == .blocked)
        let fellBack = ArchiveImportWiring.gate(
            launchStore: LaunchStore(choice: .cloudKit, opened: .localFallback), repair: setup.scheduler)
        #expect(fellBack() == .blocked)
        #expect(
            ArchiveImportWiring.gate(launchStore: LaunchStore(choice: .local, opened: .local), repair: nil)() == .open)
    }

    /// T7 (pklnx/dokumentum-legacy#54, PR B): the gate of a refused launch is closed on purpose. Its throwaway in-memory store is `.open` by
    /// choice (`ArchiveImportGate.decide`), so only the refusal blocks it. Counter-proof: ignore `allowsExternalWork`
    /// in `gate` → the refused case is `.open`.
    @Test func theGateOfARefusedLaunchIsBlocked() {
        let refused = LaunchStore(
            choice: ArchiveStore.refusedLaunchChoice, opened: .inMemory, refusal: StoreRefused(.unreadable))
        #expect(ArchiveImportWiring.gate(launchStore: refused, repair: nil)() == .blocked)
        let plain = LaunchStore(choice: ArchiveStore.refusedLaunchChoice, opened: .inMemory)
        #expect(
            ArchiveImportWiring.gate(launchStore: plain, repair: nil)() == .open, "the same store without a refusal")
    }

    /// Export and import exclude each other, as the app wires them: a waiting summary keeps the export from starting, a
    /// running export keeps a new import's start from doing anything, and both work again after. (The summary's
    /// "Import" under a running export is not reached here: a summary cannot wait while an export runs.) Counter-proof C:
    /// leave out the import's closure (`archiveImport.isExcluded`) in `exclude` → the import starts beside the export.
    @Test func theExportAndTheImportExcludeEachOther() async throws {
        let exports = TestSignal()
        let runs = TestSignal()
        let exportGate = Checkpoint()
        defer { exportGate.release() }
        let export = ArchiveExportModel { folder, _ in
            exports.fire()
            await exportGate.pass()
            return ArchiveExportReport(folder: folder)
        }
        let model = ArchiveImportModel(
            check: { _, _ in
                ArchiveImportModel.Checked(summary: ArchiveImportSummary()) { _ in
                    runs.fire()
                    return ArchiveImportReport()
                }
            }, access: ArchiveImportModelTests.Scope().access)
        ArchiveImportWiring.exclude(export: export, import: model)
        let folder = URL(filePath: "/tmp/Dokumentum Archive", directoryHint: .isDirectory)

        model.start(from: folder)
        await model.task?.value
        export.start(into: folder)
        #expect(export.phase == .idle && export.task == nil, "the export started while the summary waited")
        model.cancel()

        export.start(into: folder)
        await exportGate.reached()
        model.start(from: folder)
        #expect(model.phase == .idle, "the import started beside the export")
        exportGate.release()
        await export.task?.value

        model.start(from: folder)
        await model.task?.value
        #expect(model.phase == .ready(ArchiveImportSummary()))
        model.confirm()
        await model.task?.value
        #expect(runs.count == 1 && exports.count == 1)
    }

    // MARK: - The take-over of the second fallback (pklnx/dokumentum-legacy#54 item 11, part 2)

    private func takeover(
        gate: @escaping @MainActor () -> ArchiveImportGate = { .open },
        run: @escaping @Sendable () async -> FallbackTakeoverReport = { FallbackTakeoverReport() }
    ) -> FallbackTakeoverModel {
        FallbackTakeoverModel(
            inspect: {
                FallbackTakeoverModel.Found(offered: 2, inTrash: 0, recordStatus: .valid) { _, _ in await run() }
            },
            inputs: FallbackTakeoverModel.Inputs(syncs: true, syncOff: { nil }, gate: gate), allowsRelease: false)
    }

    /// A4 (N1). One CloudKit import event refreshes both the backup import's and the take-over's gate: `follow` sets the
    /// repair's one closure for both. Counter-proof: assign the closure once per model (the last one wins) → the backup
    /// import's gate stays `blocked`.
    @Test func oneImportEventRefreshesBothGates() async throws {
        let setup = try scheduler()
        defer { setup.scheduler.stop() }
        let gate = ArchiveImportWiring.gate(
            launchStore: LaunchStore(choice: .cloudKit, opened: .cloudKit), repair: setup.scheduler)
        let archiveImport = model(gate)
        let takeover = takeover(gate: gate)
        ArchiveImportWiring.follow(setup.scheduler, refreshing: [archiveImport, takeover])
        let wired = setup.scheduler.didHandleImport
        let handled = TestSignal()
        setup.scheduler.didHandleImport = { event in
            wired?(event)
            handled.fire()
        }
        #expect(archiveImport.gate == .blocked && takeover.gate == .blocked)

        setup.imports.yield(CloudImportEvent(succeeded: true, storeIdentifier: Self.ownStore))
        await handled.wait(for: 1)
        #expect(archiveImport.gate == .open, "the backup import did not follow the event")
        #expect(takeover.gate == .open, "the take-over did not follow the event")
    }

    /// A6. The take-over excludes the backup export and import both ways: while it runs, neither starts; while the export
    /// runs or the import's summary waits, "Take Over" does nothing. Counter-proof: drop the take-over from `exclude`
    /// (call it without `takeover:`) → the export starts beside the take-over.
    @Test func theTakeOverExcludesTheExportAndTheImport() async throws {
        let running = Checkpoint()
        defer { running.release() }
        let runs = TestSignal()
        let takeover = takeover(run: {
            runs.fire()
            await running.pass()
            return FallbackTakeoverReport()
        })
        let exportGate = Checkpoint()
        defer { exportGate.release() }
        let export = ArchiveExportModel { folder, _ in
            await exportGate.pass()
            return ArchiveExportReport(folder: folder)
        }
        let archiveImport = ArchiveImportModel(
            check: { _, _ in
                ArchiveImportModel.Checked(summary: ArchiveImportSummary()) { _ in ArchiveImportReport() }
            }, access: ArchiveImportModelTests.Scope().access)
        ArchiveImportWiring.exclude(export: export, import: archiveImport, takeover: takeover)
        let folder = URL(filePath: "/tmp/Dokumentum Archive", directoryHint: .isDirectory)
        takeover.start()
        await takeover.task?.value

        takeover.takeOver()
        await running.reached()
        #expect(takeover.isRunning)
        export.start(into: folder)
        #expect(export.phase == .idle && export.task == nil, "the export started beside the take-over")
        archiveImport.start(from: folder)
        #expect(archiveImport.phase == .idle, "the import started beside the take-over")
        running.release()
        await takeover.task?.value
        takeover.acknowledge()
        #expect(takeover.phase == .hidden)

        let second = self.takeover(run: { FallbackTakeoverReport() })
        ArchiveImportWiring.exclude(export: export, import: archiveImport, takeover: second)
        second.start()
        await second.task?.value
        export.start(into: folder)
        await exportGate.reached()
        second.takeOver()
        #expect(!second.isRunning && second.task == nil, "the take-over started beside the export")
        exportGate.release()
        await export.task?.value

        archiveImport.start(from: folder)
        await archiveImport.task?.value
        #expect(archiveImport.phase == .ready(ArchiveImportSummary()))
        second.takeOver()
        #expect(!second.isRunning && second.task == nil, "the take-over started while the import's summary waited")
        archiveImport.cancel()
        second.takeOver()
        await second.task?.value
        #expect(second.phase == .ended(.init(end: .finished)), "the take-over did not run once both were free")
        #expect(runs.count == 1)
    }
}
