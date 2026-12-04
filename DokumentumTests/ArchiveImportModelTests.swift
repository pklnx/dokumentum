import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// The backup import in the app (pklnx/dokumentum-legacy#268, part 2): the check, the summary the user confirms, the import with its progress
/// and Cancel, the refusals, the gate (when the summary shows and again when the user confirms), the exclusion of
/// export and import, the folder's security scope on every path, the expiry flag that must not outlive its import, the
/// live import of a folder the exporter wrote, and the iPhone's own continued processing (with the fake scheduler of
/// `BackgroundProcessingTests`; platform-independent, so it runs on the Mac too). In-memory stores and temporary
/// folders only.
@MainActor
struct ArchiveImportModelTests {
    typealias FakeTasks = BackgroundProcessingTests.FakeTasks
    typealias Checked = ArchiveImportModel.Checked

    private nonisolated static let folder = URL(
        filePath: "/tmp/Dokumentum Archive 2026-11-17 0900", directoryHint: .isDirectory)

    private nonisolated static func summary(new: Int = 3) -> ArchiveImportSummary {
        var summary = ArchiveImportSummary()
        summary.new = new
        return summary
    }

    private nonisolated static func report(
        _ end: ArchiveImportReport.End = .finished, imported: Int = 3
    ) -> ArchiveImportReport {
        var report = ArchiveImportReport()
        report.end = end
        report.imported = imported
        return report
    }

    private nonisolated static func item(_ number: Int, _ title: String) -> ArchiveImportItem {
        ArchiveImportItem(
            instanceID: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!, title: title,
            path: "documents/\(title)")
    }

    /// A check that returns `summary` at once, and whose import returns `report` at once.
    private nonisolated static func checked(
        _ summary: ArchiveImportSummary = summary(), report: ArchiveImportReport = report()
    ) -> ArchiveImportModel.Check {
        { _, _ in Checked(summary: summary) { _ in report } }
    }

    /// Counts the folder's security-scoped access: how often it began and ended.
    @MainActor
    final class Scope {
        var begun: [URL] = []
        var ended = 0

        var access: ArchiveImportModel.Access {
            ArchiveImportModel.Access { [self] folder in
                begun.append(folder)
                return { self.ended += 1 }
            }
        }

        /// Held: begun once and not ended. Balanced: every access that began has ended.
        var isHeld: Bool { begun.count == ended + 1 }
        var isBalanced: Bool { begun.count == ended }
    }

    /// Runs the check to the summary.
    private func check(_ model: ArchiveImportModel) async {
        model.start(from: Self.folder)
        await model.task?.value
    }

    // MARK: - The phases

    /// The check starts at once (the folder is picked already) and shows its progress; the summary waits for the
    /// user; "Import" imports the checked folder, shows its progress and ends with the report. A second start while
    /// an import is under way is ignored. The folder's access is held from the check to the end of the import and
    /// given back once. Counter-proof: drop the progress stream of the import (`run { _ in }`) → the phase never shows
    /// 2 of 3 and the wait fails.
    @Test func itChecksThenShowsTheSummaryThenImports() async throws {
        let checking = Checkpoint()
        let importing = Checkpoint()
        defer {
            checking.release()
            importing.release()
        }
        let checks = TestSignal()
        let scope = Scope()
        let model = ArchiveImportModel(
            check: { folder, progress in
                #expect(folder == Self.folder)
                checks.fire()
                progress(ArchiveImportProgress(done: 4, total: 9))
                await checking.pass()
                return Checked(summary: Self.summary()) { progress in
                    progress(ArchiveImportProgress(done: 2, total: 3))
                    await importing.pass()
                    return Self.report()
                }
            }, access: scope.access)

        #expect(model.phase == .idle && !model.isBusy)
        model.start(from: Self.folder)
        #expect(model.phase == .checking(nil) && model.isRunning)
        await checking.reached()
        try await TestSupport.waitUntil("no progress of the check shown") {
            model.phase == .checking(ArchiveImportProgress(done: 4, total: 9))
        }
        model.start(from: Self.folder)
        let check = try #require(model.task)
        checking.release()
        await check.value
        #expect(model.phase == .ready(Self.summary()))
        #expect(model.isBusy && !model.isRunning)
        #expect(scope.isHeld, "the folder's access ended before the import")
        model.start(from: Self.folder)
        #expect(model.phase == .ready(Self.summary()), "a new check replaced the summary")

        model.confirm()
        #expect(model.phase == .importing(nil))
        await importing.reached()
        try await TestSupport.waitUntil("no progress of the import shown") {
            model.phase == .importing(ArchiveImportProgress(done: 2, total: 3))
        }
        #expect(scope.isHeld, "the folder's access ended while the import ran")
        let run = try #require(model.task)
        importing.release()
        await run.value
        #expect(model.phase == .finished(Self.report()))
        #expect(model.task == nil)
        #expect(checks.count == 1, "a second check started while an import was under way")
        #expect(scope.begun == [Self.folder] && scope.isBalanced)
        model.dismiss()
        #expect(model.phase == .idle)
        #expect(scope.ended == 1, "the folder's access ended twice")
    }

    /// Cancel during the check cancels its task; nothing was imported, and the folder's access is given back.
    /// Counter-proof: `cancel()` does nothing → the check never sees the cancellation, and the signal's net fails the
    /// test instead of hanging it.
    @Test func cancelStopsTheCheck() async throws {
        let ended = TestSignal()
        let scope = Scope()
        let model = ArchiveImportModel(
            check: { _, _ in
                await TestSupport.waitForCancellation()
                ended.fire()
                throw CancellationError()
            }, access: scope.access)
        model.start(from: Self.folder)
        let task = try #require(model.task)
        model.cancel()
        guard await ended.wait(for: 1, "Cancel did not reach the check") else { return }
        await task.value
        #expect(model.phase == .cancelled(nil))
        #expect(scope.begun.count == 1 && scope.isBalanced)
    }

    /// Cancel during the import cancels its task; the importer's report says what was imported until then, and the
    /// phase keeps it. Counter-proof: map a cancelled report to `finished` → the phase is not `cancelled`.
    @Test func cancelStopsTheImportAndKeepsWhatWasImported() async throws {
        let ended = TestSignal()
        let scope = Scope()
        let cancelled = Self.report(.cancelled, imported: 2)
        let model = ArchiveImportModel(
            check: { _, _ in
                Checked(summary: Self.summary()) { _ in
                    await TestSupport.waitForCancellation()
                    ended.fire()
                    return cancelled
                }
            }, access: scope.access)
        await check(model)
        model.confirm()
        let task = try #require(model.task)
        model.cancel()
        guard await ended.wait(for: 1, "Cancel did not reach the import") else { return }
        await task.value
        #expect(model.phase == .cancelled(cancelled))
        #expect(scope.begun.count == 1 && scope.isBalanced)
    }

    /// The summary's Cancel, and closing the Mac's sheet on it, import nothing and give the folder's access back; a
    /// later "Import" does not import the folder that was let go. Counter-proof: `cancel()` leaves the checked folder
    /// (`release()` dropped from it) → the access stays held.
    @Test func theSummaryCanBeLeftWithoutImporting() async throws {
        let runs = TestSignal()
        let scope = Scope()
        let model = ArchiveImportModel(
            check: { _, _ in
                Checked(summary: Self.summary()) { _ in
                    runs.fire()
                    return Self.report()
                }
            }, access: scope.access)
        await check(model)
        model.cancel()
        #expect(model.phase == .idle)
        #expect(scope.begun.count == 1 && scope.isBalanced)
        model.confirm()
        #expect(model.phase == .idle && model.task == nil)

        await check(model)
        #expect(scope.isHeld)
        model.dismiss()
        #expect(model.phase == .idle)
        #expect(scope.begun.count == 2 && scope.isBalanced)
        #expect(runs.count == 0, "a folder the user did not confirm was imported")
    }

    /// A folder that is not imported at all ends in its own refusal, with the access given back, and a new check can
    /// start. Counter-proof: treat a refusal as any error → the phase is `failed`.
    @Test(arguments: [
        ArchiveIntegrity.Refusal.notAnArchive, .incomplete, .newerVersion("2.0"), .unreadable("tags.json"),
    ])
    func aRefusedFolderShowsItsRefusal(_ refusal: ArchiveIntegrity.Refusal) async throws {
        let scope = Scope()
        let model = ArchiveImportModel(check: { _, _ in throw refusal }, access: scope.access)
        await check(model)
        #expect(model.phase == .refused(refusal))
        #expect(!model.isBusy)
        #expect(scope.begun.count == 1 && scope.isBalanced)
        model.confirm()
        #expect(model.phase == .refused(refusal), "“Import” did something after a refusal")
        model.start(from: Self.folder)
        #expect(model.isRunning, "no new check after a refusal")
        await model.task?.value
    }

    /// An error of the check ends in `failed` with the system's description; an import that failed ends in `failed`
    /// with the error's code and what it saved before. Both give the access back. Counter-proof: map a failed report
    /// to `finished` → the second phase is not `failed`.
    @Test func failuresOfTheCheckAndTheImport() async throws {
        let scope = Scope()
        let failing = ArchiveImportModel(
            check: { _, _ in throw CocoaError(.fileReadNoPermission) }, access: scope.access)
        await check(failing)
        #expect(failing.phase == .failed(CocoaError(.fileReadNoPermission).localizedDescription, nil))
        #expect(scope.begun.count == 1 && scope.isBalanced)

        let failed = Self.report(.failed(code: "NSCocoaErrorDomain 134030"), imported: 1)
        let model = ArchiveImportModel(check: Self.checked(report: failed), access: scope.access)
        await check(model)
        model.confirm()
        await model.task?.value
        #expect(model.phase == .failed("NSCocoaErrorDomain 134030", failed))
        #expect(scope.begun.count == 2 && scope.isBalanced)
    }

    /// #61: an import whose group save had no room ends in `noRoom` with its report, not in `failed`, and gives the
    /// access back; its end is the N3 line, with and without imported documents, in English and German.
    /// *Counter-proofs:* mapping the report's `.noRoom` to `.failed` fails the phase; giving both variants one text
    /// fails the "none" lines.
    @Test func anImportWithoutRoomEndsNoRoom() async throws {
        let scope = Scope()
        let stopped = Self.report(.noRoom, imported: 2)
        let model = ArchiveImportModel(check: Self.checked(report: stopped), access: scope.access)
        await check(model)
        model.confirm()
        await model.task?.value
        #expect(model.phase == .noRoom(stopped))
        #expect(model.phase.resultReport == stopped)
        #expect(scope.begun.count == 1 && scope.isBalanced)

        #expect(
            string(ArchiveImportText.noRoom(imported: 2), "en")
                == "The import stopped: there is not enough free storage on this device. 2 documents were imported and stay; free up storage, then import the folder again to continue."
        )
        #expect(
            string(ArchiveImportText.noRoom(imported: 2), "de")
                == "Der Import wurde angehalten: Auf diesem Gerät ist nicht genug Speicherplatz frei. 2 Dokumente wurden importiert und bleiben erhalten; gib Speicherplatz frei und importiere den Ordner dann noch einmal, um fortzufahren."
        )
        #expect(
            string(ArchiveImportText.noRoom(imported: 0), "en")
                == "The import stopped: there is not enough free storage on this device. No documents were imported. Free up storage, then import the folder again."
        )
        #expect(
            string(ArchiveImportText.noRoom(imported: 0), "de")
                == "Der Import wurde angehalten: Auf diesem Gerät ist nicht genug Speicherplatz frei. Es wurden keine Dokumente importiert. Gib Speicherplatz frei und importiere den Ordner dann noch einmal."
        )
    }

    /// The folder picker's failure shows as a failure; nothing while an import is under way.
    @Test func thePickersFailureIsShown() async throws {
        let model = ArchiveImportModel(check: Self.checked())
        model.pickerFailed(CocoaError(.fileReadUnknown))
        #expect(model.phase == .failed(CocoaError(.fileReadUnknown).localizedDescription, nil))
        await check(model)
        model.pickerFailed(CocoaError(.fileReadUnknown))
        #expect(model.phase == .ready(Self.summary()), "a picker failure replaced the summary")
    }

    // MARK: - The gate (P8)

    /// A gate that the test opens and closes.
    @MainActor
    final class Gate {
        var value = ArchiveImportGate.blocked
    }

    /// While the gate is blocked "Import" imports nothing and the summary stays; once it opens (the app refreshes it
    /// at each CloudKit import event) the same summary imports. Counter-proof: drop `gate == .open` from `confirm` →
    /// the import runs on a blocked gate.
    @Test func aBlockedGateImportsNothingUntilItOpens() async throws {
        let gate = Gate()
        let runs = TestSignal()
        let model = ArchiveImportModel(
            check: { _, _ in
                Checked(summary: Self.summary()) { _ in
                    runs.fire()
                    return Self.report()
                }
            }, gate: { gate.value }, syncs: true)
        #expect(model.gate == .blocked)
        await check(model)
        #expect(model.phase == .ready(Self.summary()), "a blocked gate must not keep the folder from being checked")
        model.confirm()
        #expect(model.phase == .ready(Self.summary()) && model.task == nil)
        #expect(runs.count == 0, "an import ran on a blocked gate")

        gate.value = .open
        #expect(model.gate == .blocked, "the gate changed without an event")
        model.refreshGate()
        #expect(model.gate == .open)
        model.confirm()
        await model.task?.value
        #expect(model.phase == .finished(Self.report()))
        #expect(runs.count == 1)
    }

    /// The gate is applied when the user confirms, not only when the summary appeared: a gate that was open then and
    /// is blocked now imports nothing, and the summary shows it blocked. Counter-proof: drop `refreshGate()` from
    /// `confirm` → the import runs on the gate the summary saw.
    @Test func theGateIsReadAgainWhenTheUserConfirms() async throws {
        let gate = Gate()
        gate.value = .open
        let runs = TestSignal()
        let model = ArchiveImportModel(
            check: { _, _ in
                Checked(summary: Self.summary()) { _ in
                    runs.fire()
                    return Self.report()
                }
            }, gate: { gate.value }, syncs: true)
        await check(model)
        #expect(model.gate == .open)
        gate.value = .blocked
        model.confirm()
        #expect(model.phase == .ready(Self.summary()) && model.task == nil)
        #expect(model.gate == .blocked, "the summary does not show the gate as it is now")
        #expect(runs.count == 0, "an import ran on a gate that was blocked when the user confirmed")
    }

    /// The gate as the app decides it (`ArchiveImportGate.decide`): a CloudKit store is blocked until a CloudKit
    /// import succeeded in this session, a CloudKit choice that opened locally stays blocked, a local store has no
    /// gate. The summary shows the gate as it is when the check ends, also when the import event arrived during the
    /// check. Counter-proof: drop `refreshGate()` from `checkEnded` → the summary shows the gate of the check's start.
    @Test func theGateFollowsTheStoreAndTheImportEvent() async throws {
        @MainActor
        final class Session {
            var hasCompletedImport = false
        }
        let session = Session()
        func model(_ choice: StoreChoice, _ opened: ArchiveStore.OpenedStore) -> ArchiveImportModel {
            ArchiveImportModel(
                check: { _, _ in
                    // The CloudKit import ends while the folder is checked.
                    await MainActor.run { session.hasCompletedImport = true }
                    return Checked(summary: Self.summary()) { _ in Self.report() }
                },
                gate: {
                    ArchiveImportGate.decide(
                        choice: choice, opened: opened, hasCompletedImport: session.hasCompletedImport)
                }, syncs: choice == .cloudKit)
        }
        let cloud = model(.cloudKit, .cloudKit)
        let fellBack = model(.cloudKit, .local)
        let local = model(.local, .local)
        #expect(cloud.gate == .blocked && fellBack.gate == .blocked && local.gate == .open)

        await check(cloud)
        #expect(cloud.gate == .open, "the summary does not see the import that completed during the check")
        cloud.confirm()
        await cloud.task?.value
        #expect(cloud.phase == .finished(Self.report()))
        await check(fellBack)
        fellBack.confirm()
        #expect(fellBack.gate == .blocked && fellBack.task == nil, "a store without the mirroring imported")
        await check(local)
        local.confirm()
        await local.task?.value
        #expect(local.phase == .finished(Self.report()))
    }

    // MARK: - Export and import exclude each other

    /// While the export runs nothing of the import starts: no check (and no access to the folder), and no import of a
    /// summary that was already shown. Counter-proof: drop `!isExcluded()` from `start` → the check runs.
    @Test func nothingStartsWhileTheExportRuns() async throws {
        @MainActor
        final class Export {
            var isRunning = true
        }
        let export = Export()
        let scope = Scope()
        let model = ArchiveImportModel(check: Self.checked(), access: scope.access)
        model.isExcluded = { export.isRunning }
        model.start(from: Self.folder)
        #expect(model.phase == .idle && model.task == nil)
        #expect(scope.begun.isEmpty, "the folder was accessed although nothing started")

        export.isRunning = false
        await check(model)
        export.isRunning = true
        model.confirm()
        #expect(model.phase == .ready(Self.summary()) && model.task == nil, "an import started beside the export")
        export.isRunning = false
        model.confirm()
        await model.task?.value
        #expect(model.phase == .finished(Self.report()))
    }

    /// The other direction, wired as the app wires the two models (`ArchiveImportWiring.exclude`): while an import is
    /// under way (its summary included) the export starts nothing, and after the import it does. Counter-proof: drop `!isExcluded()` from
    /// `ArchiveExportModel.start` → the export runs beside the import.
    @Test func theExportStartsNothingWhileAnImportIsUnderWay() async throws {
        let exports = TestSignal()
        let export = ArchiveExportModel { folder, _ in
            exports.fire()
            return ArchiveExportReport(folder: folder)
        }
        let model = ArchiveImportModel(check: Self.checked())
        ArchiveImportWiring.exclude(export: export, import: model)

        await check(model)
        export.start(into: Self.folder)
        #expect(export.phase == .idle && export.task == nil, "an export started while the summary waited")
        model.confirm()
        export.start(into: Self.folder)
        #expect(export.phase == .idle, "an export started beside the import")
        await model.task?.value
        export.start(into: Self.folder)
        await export.task?.value
        #expect(exports.count == 1)
    }

    // MARK: - The iPhone's settings are closed (pklnx/dokumentum-legacy#293)

    /// The settings' close drops a waiting summary: the phase is idle, the folder's access is given back, a later
    /// "Import" imports nothing, and the export, wired as the app wires it, starts. Counter-proof: make
    /// `settingsClosed()` empty → the access stays held and the phase stays `ready`.
    @Test func closingTheSettingsLetsAWaitingSummaryGo() async throws {
        let runs = TestSignal()
        let exports = TestSignal()
        let scope = Scope()
        let model = ArchiveImportModel(
            check: { _, _ in
                Checked(summary: Self.summary()) { _ in
                    runs.fire()
                    return Self.report()
                }
            }, access: scope.access)
        let export = ArchiveExportModel { folder, _ in
            exports.fire()
            return ArchiveExportReport(folder: folder)
        }
        ArchiveImportWiring.exclude(export: export, import: model)
        await check(model)
        #expect(model.isBusy)

        model.settingsClosed()
        #expect(model.phase == .idle && !model.isBusy)
        #expect(scope.begun.count == 1 && scope.isBalanced)
        model.confirm()
        #expect(model.phase == .idle && model.task == nil)
        #expect(runs.count == 0, "a folder the user let go with the settings was imported")
        export.start(into: Self.folder)
        await export.task?.value
        #expect(exports.count == 1, "the export stayed blocked after the settings closed")
    }

    /// The settings' close cancels a running check, however it ends: (a) a check that observes the cancellation and
    /// throws, (b) a check that does not (it waits at a `Checkpoint`, which ignores cancellation, and returns a
    /// `Checked`; point 4's line turns its success into a cancellation). Either way the phase is `cancelled(nil)`, the
    /// access is given back once, and a following "Import" does nothing. Counter-proofs: drop the `.checking` case
    /// from `settingsClosed()` → (a) never sees the cancellation and the signal's net fails it; (b) ends `ready` with
    /// the access held. Drop point 4's `Task.isCancelled` line but keep the case → (b) ends `ready`.
    @Test func closingTheSettingsCancelsARunningCheck() async throws {
        for observes in [true, false] {
            let kind = observes ? "a check that observes the cancellation" : "a check that does not"
            let started = TestSignal()
            let ended = TestSignal()
            let runs = TestSignal()
            let gate = Checkpoint()
            defer { gate.release() }
            let scope = Scope()
            let model = ArchiveImportModel(
                check: { _, _ in
                    started.fire()
                    if observes {
                        await TestSupport.waitForCancellation()
                        ended.fire()
                        throw CancellationError()
                    }
                    await gate.pass()
                    return Checked(summary: Self.summary()) { _ in
                        runs.fire()
                        return Self.report()
                    }
                }, access: scope.access)
            model.start(from: Self.folder)
            let task = try #require(model.task)
            guard await started.wait(for: 1, "\(kind) was not reached") else { return }

            model.settingsClosed()
            if observes {
                guard await ended.wait(for: 1, "the close did not reach \(kind)") else { return }
            } else {
                await gate.reached()
                gate.release()
            }
            await task.value
            #expect(model.phase == .cancelled(nil), "\(kind)")
            #expect(scope.begun.count == 1 && scope.isBalanced, "\(kind): the access was not given back")
            #expect(!model.isBusy)
            model.confirm()
            #expect(model.phase == .cancelled(nil) && model.task == nil)
            #expect(runs.count == 0, "\(kind): the import ran")
        }
    }

    /// A running import is left alone by the settings' close, and so is a result. The import waits at a `Checkpoint`
    /// and ends cancelled if it sees a cancellation, so a close that cancels it shows. Counter-proofs: the default
    /// branch cancels → the import ends `cancelled`; the default branch calls `dismiss()` → the result is gone.
    @Test func closingTheSettingsLeavesAnImportAndAResultAlone() async throws {
        let importing = Checkpoint()
        defer { importing.release() }
        let scope = Scope()
        let model = ArchiveImportModel(
            check: { _, _ in
                Checked(summary: Self.summary()) { _ in
                    await importing.pass()
                    return Task.isCancelled ? Self.report(.cancelled, imported: 1) : Self.report()
                }
            }, access: scope.access)
        await check(model)
        model.confirm()
        let task = try #require(model.task)
        await importing.reached()

        model.settingsClosed()
        #expect(model.phase == .importing(nil))
        importing.release()
        await task.value
        #expect(model.phase == .finished(Self.report()), "the close cancelled the running import")

        model.settingsClosed()
        #expect(model.phase == .finished(Self.report()), "the close cleared the result")
        #expect(scope.begun.count == 1 && scope.isBalanced)
    }

    /// Only a check that succeeded is turned into a cancellation: a refusal the check threw before the Cancel stays
    /// that refusal. The check waits at a `Checkpoint`, is cancelled, then throws. Counter-proof: convert every result
    /// in `start` (`if Task.isCancelled`, without `case .success`) → the phase is `cancelled(nil)`, not `refused`.
    @Test func aCancelledCheckThatThrewKeepsItsRefusal() async throws {
        let gate = Checkpoint()
        defer { gate.release() }
        let scope = Scope()
        let model = ArchiveImportModel(
            check: { _, _ in
                await gate.pass()
                throw ArchiveIntegrity.Refusal.incomplete
            }, access: scope.access)
        model.start(from: Self.folder)
        let task = try #require(model.task)
        await gate.reached()
        model.cancel()
        gate.release()
        await task.value
        #expect(model.phase == .refused(.incomplete))
        #expect(scope.begun.count == 1 && scope.isBalanced)
    }

    /// A Cancel that the check does not observe (it arrives after the last document, or while the progress drains)
    /// still ends in `cancelled(nil)`, not in the summary, with the access given back. Counter-proof: drop the
    /// `Task.isCancelled` line from `start` → the phase is `ready`.
    @Test func aCancelThatTheCheckDoesNotObserveEndsCancelled() async throws {
        let gate = Checkpoint()
        defer { gate.release() }
        let runs = TestSignal()
        let scope = Scope()
        let model = ArchiveImportModel(
            check: { _, _ in
                await gate.pass()
                return Checked(summary: Self.summary()) { _ in
                    runs.fire()
                    return Self.report()
                }
            }, access: scope.access)
        model.start(from: Self.folder)
        let task = try #require(model.task)
        await gate.reached()
        model.cancel()
        gate.release()
        await task.value
        #expect(model.phase == .cancelled(nil))
        #expect(scope.begun.count == 1 && scope.isBalanced)
        model.confirm()
        #expect(model.phase == .cancelled(nil) && model.task == nil)
        #expect(runs.count == 0)
    }

    // MARK: - The live import

    /// The live check and import on the app's container import a folder the exporter wrote (Done-when "a folder
    /// exported by the app can be imported"): one document and one in the Trash, into an empty store; a second
    /// import of the folder finds both present. Counter-proof: let the live check's `run` import nothing → no
    /// document arrives.
    @Test func theLiveImportImportsAnExportedFolder() async throws {
        let source = try makeInMemoryContainer()
        let context = ModelContext(source)
        let kept = Document(title: "Stromrechnung", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        kept.file = DocumentFile(documentID: kept.id, pdfData: SyntheticPDF.make(pages: [["Stromrechnung"]]))
        kept.text = DocumentText(documentID: kept.id, extractedText: "Stromrechnung")
        kept.processingState = .done
        let trashed = Document(title: "Alter Brief", createdAt: Date(timeIntervalSince1970: 1_700_000_100))
        trashed.file = DocumentFile(documentID: trashed.id, pdfData: SyntheticPDF.make(pages: [["Alter Brief"]]))
        trashed.text = DocumentText(documentID: trashed.id, extractedText: "Alter Brief")
        trashed.processingState = .done
        trashed.deletedAt = Date(timeIntervalSince1970: 1_700_000_200)
        context.insert(kept)
        context.insert(trashed)
        try context.save()
        let picked = FileManager.default.temporaryDirectory.appending(
            path: "DokumentumTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: picked) }
        let archive = try await ArchiveExporter(appVersion: "1", appBuild: "1").export(from: source, into: picked)
            .folder

        let target = try makeInMemoryContainer()
        let model = ArchiveImportModel(
            container: target, deviceID: "DEVICE-TEST", gate: { .open }, syncs: false, background: nil)
        model.start(from: archive)
        await model.task?.value
        guard case .ready(let found) = model.phase else {
            Issue.record("the check of the archive did not end with a summary: \(model.phase)")
            return
        }
        #expect(found.new == 2 && found.present.isEmpty && !found.isInconsistent)
        model.confirm()
        await model.task?.value
        guard case .finished(let report) = model.phase else {
            Issue.record("the import did not finish: \(model.phase)")
            return
        }
        #expect(report.imported == 2)
        let imported = try ModelContext(target).fetch(FetchDescriptor<Document>())
        #expect(Set(imported.map(\.instanceID)) == [kept.instanceID, trashed.instanceID])
        #expect(imported.first { $0.instanceID == trashed.instanceID }?.deletedAt == trashed.deletedAt)
        #expect(imported.allSatisfy { $0.file?.pdfData != nil })
        model.dismiss()

        model.start(from: archive)
        await model.task?.value
        guard case .ready(let again) = model.phase else {
            Issue.record("the second check did not end with a summary: \(model.phase)")
            return
        }
        #expect(again.new == 0 && again.present.count == 2)
        model.dismiss()
    }

    // MARK: - The texts

    private func string(_ text: LocalizedStringResource, _ language: String) -> String {
        var text = text
        text.locale = Locale(identifier: language)
        return String(localized: text)
    }

    private func strings(_ lines: [LocalizedStringResource], _ language: String) -> [String] {
        lines.map { string($0, language) }
    }

    /// The summary's lines in English and German: one per count, a line with 0 left out. Counter-proof: drop the
    /// `isEmpty` guards → a summary without damaged documents says "0 damaged".
    @Test func theSummaryTexts() {
        var summary = Self.summary(new: 12)
        summary.present = [Self.item(1, "A"), Self.item(2, "B")]
        summary.presentInTrash = [Self.item(3, "C")]
        summary.conflicts = [Self.item(4, "D")]
        summary.duplicates = [Self.item(5, "E")]
        #expect(
            strings(ArchiveImportText.summary(summary), "en") == [
                "12 new", "2 already in your archive", "1 in the Trash here", "1 with a conflict",
                "1 more than once in the folder",
            ])
        #expect(
            strings(ArchiveImportText.summary(summary), "de") == [
                "12 neu", "2 bereits vorhanden", "1 hier im Papierkorb", "1 mit einem Konflikt",
                "1 mehrfach im Ordner",
            ])
        summary.damaged = [ArchiveImportDamage(item: Self.item(6, "F"), reason: .checksum)]
        #expect(strings(ArchiveImportText.summary(summary), "de").contains("1 beschädigt"))
        #expect(strings(ArchiveImportText.summary(ArchiveImportSummary()), "en") == ["No documents"])
        #expect(strings(ArchiveImportText.summary(ArchiveImportSummary()), "de") == ["Keine Dokumente"])
        #expect(string(ArchiveImportText.unresolved(1), "en").hasPrefix("In 1 place a tag, correspondent"))
        #expect(string(ArchiveImportText.unresolved(2), "de").hasPrefix("An 2 Stellen fehlt in diesem Ordner ein Tag"))
    }

    /// A folder is inconsistent in itself when its counts are wrong or an identity occurs twice (maintainer decision
    /// 1 of 2026-11-17): the summary then warns. Counter-proof: let `isInconsistent` read the counts only → the
    /// folder with an identity twice does not warn.
    @Test func anInconsistentFolderWarns() {
        var counts = Self.summary()
        #expect(!counts.isInconsistent)
        counts.countMismatches = [ArchiveIntegrity.CountMismatch(kind: .documents, manifest: 3, found: 4)]
        #expect(counts.isInconsistent)
        var twice = Self.summary()
        twice.duplicateInstances = [ArchiveIntegrity.DuplicateInstance(entity: .document, instanceID: UUID())]
        #expect(twice.isInconsistent)
        #expect(string(ArchiveImportText.inconsistent, "en").hasPrefix("This archive folder is not as Dokumentum"))
        #expect(string(ArchiveImportText.inconsistent, "de").hasPrefix("Dieser Archivordner ist nicht so"))
    }

    /// The report that the lists under an ended import are drawn from: every end that has one gives it, a phase
    /// that has not ended gives none. Counter-proofs: `nil` for `.failed`, for `.cancelled` or for
    /// `.stoppedInBackground` fails that row.
    @Test func theLastReportOfEachPhase() {
        var listed = Self.report(.cancelled, imported: 2)
        listed.damaged = [ArchiveImportDamage(item: Self.item(1, "Kontoauszug"), reason: .checksum)]
        let nothing: ArchiveImportReport? = nil
        let rows: [(String, ArchiveImportModel.Phase, ArchiveImportReport?)] = [
            ("idle", .idle, nothing),
            ("checking", .checking(nil), nothing),
            ("ready", .ready(Self.summary()), nothing),
            ("importing", .importing(nil), nothing),
            ("refused", .refused(.incomplete), nothing),
            ("finished", .finished(listed), listed),
            ("failed with a report", .failed("x", listed), listed),
            ("failed before the import", .failed("x", nil), nothing),
            ("cancelled with a report", .cancelled(listed), listed),
            ("cancelled during the check", .cancelled(nil), nothing),
            ("stopped in the background", .stoppedInBackground(listed), listed),
            ("no room", .noRoom(listed), listed),
        ]
        for (name, phase, expected) in rows {
            #expect(phase.resultReport == expected, "\(name)")
        }
    }

    /// The result's sentence and the lists' headings in English and German, with the plural forms. Counter-proof:
    /// count `saves` instead of `imported` → "0 documents imported." where 5 are expected.
    @Test func theResultTexts() {
        var report = Self.report(imported: 5)
        #expect(strings(ArchiveImportText.result(report), "en") == ["5 documents imported."])
        #expect(strings(ArchiveImportText.result(report), "de") == ["5 Dokumente importiert."])
        report.imported = 1
        report.droppedReferences = 2
        #expect(strings(ArchiveImportText.result(report), "en").first == "1 document imported.")
        #expect(strings(ArchiveImportText.result(report), "de").first == "1 Dokument importiert.")
        #expect(strings(ArchiveImportText.result(report), "en").count == 2, "no line for the dropped references")

        #expect(string(ArchiveImportText.present(4), "de") == "Bereits vorhanden (4)")
        #expect(string(ArchiveImportText.presentInTrash(1), "de") == "Hier im Papierkorb, nicht importiert (1)")
        #expect(string(ArchiveImportText.damaged(2), "de") == "Beschädigt, nicht importiert (2)")
        #expect(string(ArchiveImportText.conflicts(1), "de") == "Wegen eines Konflikts nicht importiert (1)")
        #expect(string(ArchiveImportText.duplicates(1), "en") == "More than once in the folder, imported once (1)")
        #expect(string(ArchiveImportText.withoutPDF(1), "en") == "Imported without PDF (1)")
        #expect(string(ArchiveImportText.used(.tag, 2), "de") == "Vorhandene Tags verwendet (2)")
        #expect(string(ArchiveImportText.used(.correspondent, 1), "de") == "Vorhandene Korrespondenten verwendet (1)")
        #expect(string(ArchiveImportText.used(.documentType, 1), "de") == "Vorhandene Dokumenttypen verwendet (1)")
        // An empty filter is among them (maintainer decision 2 of 2026-11-17), so the heading does not say "nothing".
        #expect(
            string(ArchiveImportText.views(1), "en")
                == "Saved views imported unchanged that may not show what you expect (1)")
        #expect(string(ArchiveImportText.reason(.checksum), "en") == "The PDF was changed or is damaged")
        #expect(string(ArchiveImportText.reason(.byteCount), "de") == "Das PDF hat die falsche Größe")
        #expect(string(ArchiveImportText.reason(.missingPDF), "de") == "Das PDF fehlt")
    }

    /// Each refusal has a text of its own, in English and German, and so have the cancellation with and without
    /// imported documents and the system's stop. Counter-proof: give `incomplete` the text of `notAnArchive` → the
    /// four texts are no longer four.
    @Test func theRefusalAndCancellationTexts() {
        let refusals: [ArchiveIntegrity.Refusal] = [
            .notAnArchive, .incomplete, .newerVersion("2.0"), .unreadable("tags.json"),
        ]
        for language in ["en", "de"] {
            let texts = refusals.map { strings(ArchiveImportText.refusal($0), language).joined(separator: " ") }
            #expect(Set(texts).count == 4, "two refusals share a text in \(language)")
        }
        #expect(
            strings(ArchiveImportText.refusal(.notAnArchive), "de") == [
                "Dieser Ordner ist kein Dokumentum-Archiv.",
                "Wähle den Ordner „Dokumentum Archive …“, nicht einen Ordner darin.",
            ])
        #expect(
            strings(ArchiveImportText.refusal(.incomplete), "en") == [
                "This export is incomplete. Export again and import that folder."
            ])
        #expect(string(ArchiveImportText.refusal(.unreadable("tags.json"))[0], "en").contains("“tags.json”"))
        #expect(
            string(ArchiveImportText.cancelled(imported: 2), "en")
                == "The import was cancelled. 2 documents were imported and stay; import the folder again to continue.")
        #expect(
            string(ArchiveImportText.cancelled(imported: 1), "de")
                == "Der Import wurde abgebrochen. 1 Dokument wurde importiert und bleibt erhalten; importiere den Ordner erneut, um fortzufahren."
        )
        #expect(
            string(ArchiveImportText.cancelled(imported: 0), "en")
                == "The import was cancelled. No documents were imported.")
        #expect(string(ArchiveImportText.stoppedInBackground(imported: 3), "de").hasPrefix("iOS hat den Import"))
        #expect(
            string(ArchiveImportText.importing(ArchiveImportProgress(done: 3, total: 12)), "de")
                == "3 von 12 wird importiert")
        #expect(string(ArchiveImportText.importing(nil), "en") == "Preparing import…")
    }

    #if DEBUG
        /// The UI tests' import without a folder picker is honoured only with an in-memory store, never with an
        /// archive on disk (its `lists` mode writes into the store). Counter-proof: drop
        /// `!launchStore.choice.isOnDisk` from `mode` → the on-disk launches return a mode.
        @Test func theUITestImportIsOffWithAStoreOnDisk() {
            let arguments = ["Dokumentum", UITestArchiveImport.argument, "lists"]
            let memory = LaunchStore(choice: .inMemory(seed: false), opened: .inMemory)
            let local = LaunchStore(choice: .local, opened: .local)
            let cloud = LaunchStore(choice: .cloudKit, opened: .cloudKit)
            #expect(UITestArchiveImport.mode(arguments: arguments, launchStore: memory) == .lists)
            #expect(UITestArchiveImport.mode(arguments: arguments, launchStore: local) == nil)
            #expect(UITestArchiveImport.mode(arguments: arguments, launchStore: cloud) == nil)
            #expect(UITestArchiveImport.mode(arguments: ["Dokumentum"], launchStore: memory) == nil)
        }
    #endif

    // MARK: - A flag that must not outlive its import

    /// The expiry belongs to its import only: after an import that the system's expiry stopped, a second one that the
    /// user cancels says "cancelled". Counter-proof: drop `isExpired = false` from `confirm` → the second import ends
    /// as `stoppedInBackground`.
    @Test func aCancelAfterAnExpiredImportSaysCancelled() async throws {
        let ended = TestSignal()
        let cancelled = Self.report(.cancelled, imported: 1)
        let setup = makeBackground { _, _ in
            Checked(summary: Self.summary()) { _ in
                await TestSupport.waitForCancellation()
                ended.fire()
                return cancelled
            }
        }
        await check(setup.model)
        setup.model.confirm()
        await setup.submits.wait(for: 1, "the first import's submission did not end")
        let identifier = try #require(setup.tasks.continuedRequests.last?.identifier)
        let first = try #require(setup.model.task)
        setup.tasks.launch(identifier).expire()
        guard await ended.wait(for: 1, "the expiry did not cancel the import") else { return }
        await first.value
        #expect(setup.model.phase == .stoppedInBackground(cancelled))
        // Before `dismiss()`, which releases too: the expired import itself gave the folder back.
        #expect(setup.scope.begun.count == 1 && setup.scope.isBalanced, "the expired import kept the folder's access")

        setup.model.dismiss()
        await check(setup.model)
        setup.model.confirm()
        let second = try #require(setup.model.task)
        setup.model.cancel()
        guard await ended.wait(for: 2, "Cancel did not reach the second import") else { return }
        await second.value
        #expect(setup.model.phase == .cancelled(cancelled))
        #expect(setup.scope.begun.count == 2 && setup.scope.isBalanced)
    }

    // MARK: - Continued processing (iPhone)

    private struct Background {
        let model: ArchiveImportModel
        let tasks: FakeTasks
        let submits: TestSignal
        let recorded: ArchiveExportModelTests.Recorded
        let scope: Scope
        var submissions: [(String, Bool)] { recorded.all }
    }

    private func makeBackground(
        refuses: Bool = false, scope: Scope = Scope(), check: @escaping ArchiveImportModel.Check
    ) -> Background {
        let tasks = FakeTasks()
        tasks.refusesContinued = refuses
        let background = ArchiveImportBackground(tasks: tasks)
        let submits = TestSignal()
        let recorded = ArchiveExportModelTests.Recorded()
        background.didSubmit = { identifier, accepted in
            recorded.all.append((identifier, accepted))
            submits.fire()
        }
        let model = ArchiveImportModel(check: check, access: scope.access, background: background)
        return Background(model: model, tasks: tasks, submits: submits, recorded: recorded, scope: scope)
    }

    /// The check asks for no continued processing; the import registers its own `continued.<UUID>` when the user
    /// confirms and only then submits it; the started task shows "Importing archive" with the documents done of all,
    /// and completes with success at the end. Counter-proof: ask at the check's start too → a request exists before
    /// the user confirmed.
    @Test func anImportAsksForItsOwnContinuedTaskAndReportsProgress() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let setup = makeBackground { _, _ in
            Checked(summary: Self.summary()) { progress in
                progress(ArchiveImportProgress(done: 3, total: 9))
                await reached.pass()
                return Self.report()
            }
        }
        await check(setup.model)
        #expect(setup.tasks.events.isEmpty, "the check asked for continued processing")
        setup.model.confirm()
        await setup.submits.wait(for: 1, "the import's submission did not end")
        let identifier = try #require(setup.tasks.continuedRequests.last?.identifier)
        #expect(identifier.hasPrefix(BackgroundTaskIdentifier.continuedPrefix))
        #expect(setup.tasks.events == [.register(identifier), .submit(identifier)])
        #expect(setup.tasks.continuedRequests.last?.title == String(localized: "Importing archive"))
        #expect(setup.submissions.map(\.1) == [true])

        await reached.reached()
        let task = setup.tasks.launch(identifier)
        try await TestSupport.waitUntil("the task shows no progress") {
            task.reports.last?.completed == 3 && task.reports.last?.total == 9
        }
        #expect(task.reports.last?.title == String(localized: "Importing archive"))
        #expect(task.reports.last?.subtitle == BackgroundProcessing.texts(completed: 3, total: 9).subtitle)
        reached.release()
        await setup.model.task?.value
        #expect(task.completions == [true])
    }

    /// The system's expiry cancels the import (what it saved stays), the phase says it stopped in the background with
    /// what was imported, and the task completes without success once the import has ended. Counter-proof: the expiry
    /// handler does not cancel → the import never ends, and the signal's net fails the test instead of hanging it.
    @Test func theExpiryCancelsTheImport() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let ended = TestSignal()
        let cancelled = Self.report(.cancelled, imported: 4)
        let setup = makeBackground { _, _ in
            Checked(summary: Self.summary()) { _ in
                await reached.pass()
                await TestSupport.waitForCancellation()
                ended.fire()
                return cancelled
            }
        }
        await check(setup.model)
        setup.model.confirm()
        await setup.submits.wait(for: 1, "the import's submission did not end")
        let identifier = try #require(setup.tasks.continuedRequests.last?.identifier)
        await reached.reached()
        let task = setup.tasks.launch(identifier)
        reached.release()
        task.expire()
        #expect(task.completions.isEmpty, "completed before the import ended")
        guard await ended.wait(for: 1, "the expiry did not cancel the import") else { return }
        await setup.model.task?.value
        #expect(setup.model.phase == .stoppedInBackground(cancelled))
        #expect(task.completions == [false])
        #expect(setup.scope.begun.count == 1 && setup.scope.isBalanced, "the expired import kept the folder's access")
    }

    /// Each import registers a new identifier: a second registration of one would kill the app (pklnx/dokumentum-legacy#194).
    /// Counter-proof: a fixed identifier → the fake scheduler records "registered twice".
    @Test func eachImportRegistersANewIdentifier() async throws {
        let setup = makeBackground(check: Self.checked())
        for _ in 0..<2 {
            await check(setup.model)
            setup.model.confirm()
            await setup.model.task?.value
            setup.model.dismiss()
        }
        await setup.submits.wait(for: 2, "the two submissions did not end")
        let registrations = setup.tasks.registrations
        #expect(registrations.count == 2)
        #expect(Set(registrations).count == 2)
    }
}
