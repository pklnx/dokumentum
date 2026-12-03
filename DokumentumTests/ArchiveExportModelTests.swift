import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import Observation
import SwiftData
import Synchronization
import Testing

@testable import Dokumentum

/// The backup export in the app (pklnx/dokumentum-legacy#17, part 2; plan §4): the progress, Cancel, the result with its two lists, the
/// failure, the live export into a folder that the reader reads back, and the iPhone's own continued processing (with
/// the fake scheduler of `BackgroundProcessingTests`; platform-independent, so it runs on the Mac too). In-memory
/// stores and temporary folders only.
@MainActor
struct ArchiveExportModelTests {
    typealias FakeTasks = BackgroundProcessingTests.FakeTasks

    private nonisolated static func report(
        documents: Int = 3, trashed: Int = 0, gone: Int = 0, withoutPDF: [ArchiveExportReport.Missing] = [],
        withoutText: [ArchiveExportReport.Missing] = []
    ) -> ArchiveExportReport {
        var report = ArchiveExportReport(
            folder: URL(filePath: "/tmp/Export/Dokumentum Archive 2026-11-16 1432", directoryHint: .isDirectory))
        report.documents = documents
        report.trashed = trashed
        report.gone = gone
        report.withoutPDF = withoutPDF
        report.withoutText = withoutText
        return report
    }

    private nonisolated static let folder = URL(filePath: "/tmp/Export", directoryHint: .isDirectory)

    /// The export starts at once (the folder is picked already), shows its progress, ignores a second start while it
    /// runs, and ends with the report. Counter-proof: drop the progress stream (`continuation.yield` not called) → the
    /// phase never shows 4 of 9 and the wait fails.
    @Test func itShowsTheProgressAndTheResult() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let runs = TestSignal()
        let model = ArchiveExportModel { folder, progress in
            #expect(folder == Self.folder)
            runs.fire()
            progress(ArchiveExportProgress(done: 4, total: 9))
            await reached.pass()
            return Self.report()
        }

        #expect(model.phase == .idle)
        model.start(into: Self.folder)
        #expect(model.isRunning)
        await reached.reached()
        try await TestSupport.waitUntil("no progress shown") {
            model.phase == .running(ArchiveExportProgress(done: 4, total: 9))
        }
        model.start(into: Self.folder)
        let task = try #require(model.task)
        reached.release()
        await task.value
        #expect(model.phase == .finished(Self.report()))
        #expect(runs.count == 1, "a second export started while one ran")
        model.dismiss()
        #expect(model.phase == .idle)
    }

    /// Cancel cancels the export's task; the exporter then throws `CancellationError` (and removes its folder, part
    /// 1), and the phase says "cancelled". Counter-proof: `cancel()` does nothing → the run never sees the
    /// cancellation, and the signal's net fails the test instead of hanging it.
    @Test func cancelStopsTheExport() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let ended = TestSignal()
        let model = ArchiveExportModel { _, _ in
            await reached.pass()
            await TestSupport.waitForCancellation()
            ended.fire()
            throw CancellationError()
        }
        model.start(into: Self.folder)
        await reached.reached()
        let task = try #require(model.task)
        reached.release()
        model.cancel()
        // The task is awaited only once the run said it ends (a broken Cancel would hold it forever).
        guard await ended.wait(for: 1, "Cancel did not reach the export") else { return }
        await task.value
        #expect(model.phase == .cancelled)
        #expect(model.task == nil)
    }

    /// An error ends in `failed` with the system's description, and a new export can start. Counter-proof: map every
    /// error to `cancelled` → the phase is not `failed`.
    @Test func aFailureShowsTheSystemsDescription() async throws {
        let model = ArchiveExportModel { _, _ in throw CocoaError(.fileWriteNoPermission) }
        model.start(into: Self.folder)
        let task = try #require(model.task)
        await task.value
        #expect(model.phase == .failed(CocoaError(.fileWriteNoPermission).localizedDescription))
        model.start(into: Self.folder)
        #expect(model.isRunning, "no new export after a failure")
        await model.task?.value
    }

    /// The real export into a folder that does not exist fails, and the failure names the chosen folder, not the
    /// exporter's own `….partial` (pklnx/dokumentum-legacy#280). The text is the system's own, so it is compared with the system's text for
    /// the chosen folder, and the internal name is asserted absent. Counter-proof: show `error.localizedDescription`
    /// in `finish` → the text names "….partial" and the comparison fails.
    @Test func aMissingFolderIsNamedInTheFailure() async throws {
        let missing = FileManager.default.temporaryDirectory.appending(
            path: "DokumentumTests-Missing-\(UUID().uuidString)", directoryHint: .isDirectory)
        let model = ArchiveExportModel(container: try makeInMemoryContainer(), background: nil)
        model.start(into: missing)
        let task = try #require(model.task)
        await task.value
        guard case .failed(let description) = model.phase else {
            Issue.record("the export did not fail: \(model.phase)")
            return
        }
        #expect(!description.contains(ArchiveFormat.partialSuffix), "the internal folder is named: \(description)")
        #expect(description.contains(missing.lastPathComponent), "the chosen folder is not named: \(description)")
        let system = CocoaError(
            .fileNoSuchFile,
            userInfo: [NSURLErrorKey: missing, NSFilePathErrorKey: missing.path(percentEncoded: false)]
        ).localizedDescription
        #expect(description == system)
    }

    /// Only a missing `….partial` directly in the chosen folder is renamed to it; every other error keeps the system's
    /// description. Counter-proofs: drop the check of the code → the permission case fails; drop the check of the
    /// suffix → the `documents` case fails; drop the check of the parent → the `.partial` elsewhere fails; read only
    /// `.fileNoSuchFile` → the read case fails; read only the URL → the path case fails.
    @Test func otherFailuresKeepTheSystemsDescription() {
        let folder = Self.folder
        let name = "Dokumentum Archive 2026-11-16 1432.partial"
        let partial = folder.appending(path: name, directoryHint: .isDirectory)
        let elsewhere = URL(filePath: "/tmp/Other", directoryHint: .isDirectory).appending(
            path: name, directoryHint: .isDirectory)
        let other = folder.appending(path: "documents", directoryHint: .isDirectory)
        func description(_ error: any Error) -> String {
            ArchiveExportText.failureDescription(of: error, in: folder)
        }
        let missingPartial = CocoaError(.fileNoSuchFile, userInfo: [NSURLErrorKey: partial])
        #expect(description(missingPartial) != missingPartial.localizedDescription)
        // The read variant of the same error, and an error that has only a file path.
        let readPartial = CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: partial])
        #expect(description(readPartial) != readPartial.localizedDescription)
        let pathPartial = CocoaError(
            .fileNoSuchFile, userInfo: [NSFilePathErrorKey: partial.path(percentEncoded: false)])
        #expect(description(pathPartial) != pathPartial.localizedDescription)
        // A `.partial` that is not directly in the chosen folder is not the exporter's own.
        let missingElsewhere = CocoaError(.fileNoSuchFile, userInfo: [NSURLErrorKey: elsewhere])
        #expect(description(missingElsewhere) == missingElsewhere.localizedDescription)
        let noPermission = CocoaError(.fileWriteNoPermission, userInfo: [NSURLErrorKey: partial])
        #expect(description(noPermission) == noPermission.localizedDescription)
        let missingOther = CocoaError(.fileNoSuchFile, userInfo: [NSURLErrorKey: other])
        #expect(description(missingOther) == missingOther.localizedDescription)
        let plain = CocoaError(.fileWriteNoPermission)
        #expect(description(plain) == plain.localizedDescription)
        #expect(description(CancellationError()) == CancellationError().localizedDescription)
    }

    /// One export for the whole app (pklnx/dokumentum-legacy#280): a second start while one runs is refused and says so, the first export keeps
    /// its folder, and after its end a start is accepted again. Counter-proof: remove `!isRunning` from the guard in
    /// `start` → the second call returns `true` and the run is called twice.
    @Test func aSecondStartIsRefusedAndTheFirstExportKeepsItsFolder() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let runs = TestSignal()
        let model = ArchiveExportModel { folder, _ in
            runs.fire()
            await reached.pass()
            return ArchiveExportReport(folder: folder)
        }
        let first = URL(filePath: "/tmp/First", directoryHint: .isDirectory)
        let second = URL(filePath: "/tmp/Second", directoryHint: .isDirectory)

        #expect(model.start(into: first))
        await reached.reached()
        #expect(!model.start(into: second), "a second export started while one ran")
        #expect(model.isRunning)
        let task = try #require(model.task)
        reached.release()
        await task.value
        #expect(runs.count == 1, "the run was called for the refused start")
        #expect(model.phase == .finished(ArchiveExportReport(folder: first)))
        model.dismiss()
        #expect(model.start(into: second), "no new export after the end")
        await model.task?.value
        #expect(runs.count == 2)
    }

    /// A start that the import blocks says so and leaves everything as it was. Counter-proof: return `true` in the
    /// refusal of `start` → the first expectation fails.
    @Test func aStartThatTheImportBlocksReturnsFalse() {
        let runs = TestSignal()
        let model = ArchiveExportModel { folder, _ in
            runs.fire()
            return ArchiveExportReport(folder: folder)
        }
        model.isExcluded = { true }
        #expect(!model.start(into: Self.folder))
        #expect(model.phase == .idle)
        #expect(model.task == nil)
        #expect(runs.count == 0)
    }

    #if os(macOS)
        /// A folder panel that stayed open through another window's whole export answers after its end (pklnx/dokumentum-legacy#280): the
        /// folder starts no second export while the result is shown, and a failure of the panel does not replace the
        /// result; both leave it to its "Done". While one runs the answer changes nothing either, and with nothing to
        /// show the panel starts an export or records its failure. Counter-proof: remove `guard isIdle` from
        /// `panelAnswered` → the failure replaces the shown result ("a failure replaced the shown result") and the
        /// folder starts a second export over it ("a folder started over the shown result").
        @Test func aPanelAnswerStartsOnlyWhileNothingIsShown() async throws {
            struct PanelFailure: Error {}
            let reached = Checkpoint()
            defer { reached.release() }
            let runs = TestSignal()
            let model = ArchiveExportModel { folder, _ in
                runs.fire()
                if folder.lastPathComponent == "Hold" { await reached.pass() }
                return ArchiveExportReport(folder: folder)
            }
            let held = URL(filePath: "/tmp/Hold", directoryHint: .isDirectory)
            let later = URL(filePath: "/tmp/Later", directoryHint: .isDirectory)

            #expect(model.panelAnswered(.success(held)), "an idle model refused the folder")
            await reached.reached()
            #expect(!model.panelAnswered(.success(later)), "a folder started a second export")
            #expect(!model.panelAnswered(.failure(PanelFailure())))
            #expect(model.isRunning, "an answer changed the running export")
            let task = try #require(model.task)
            reached.release()
            await task.value
            let result = ArchiveExportModel.Phase.finished(ArchiveExportReport(folder: held))
            #expect(model.phase == result)

            #expect(!model.panelAnswered(.failure(PanelFailure())))
            #expect(model.phase == result, "a failure replaced the shown result")
            #expect(!model.panelAnswered(.success(later)), "a folder started over the shown result")
            #expect(model.phase == result, "a folder replaced the shown result")
            #expect(runs.count == 1, "the run was called for a refused folder")

            model.dismiss()
            #expect(!model.panelAnswered(.failure(PanelFailure())))
            guard case .failed = model.phase else {
                Issue.record("no failure on an idle model: \(model.phase)")
                return
            }
            model.dismiss()
            #expect(model.panelAnswered(.success(later)), "an idle model refused the folder")
            await model.task?.value
            #expect(runs.count == 2)
        }
    #endif

    /// "Done" in another window cannot clear a running export, and pressing it twice after the end is harmless: the
    /// second one finds the model idle. Counter-proof: remove `guard !isRunning` from `dismiss()` → the phase is
    /// `.idle` during the run.
    @Test func dismissDuringARunDoesNothing() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let model = ArchiveExportModel { folder, _ in
            await reached.pass()
            return ArchiveExportReport(folder: folder)
        }
        model.start(into: Self.folder)
        await reached.reached()
        model.dismiss()
        #expect(model.isRunning, "a stale Done cleared the running export")
        let task = try #require(model.task)
        reached.release()
        await task.value
        model.dismiss()
        #expect(model.phase == .idle)
        model.dismiss()
        #expect(model.phase == .idle)
    }

    /// `isIdle` follows the phase through every state, and observation sees the change at the start, which the Mac
    /// windows' presenter relies on. Counter-proof: let `isIdle` return `true` → the running row fails.
    @Test func isIdleFollowsThePhase() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let outcome = Mutex<Result<Void, any Error>>(.success(()))
        let model = ArchiveExportModel { folder, _ in
            await reached.pass()
            try outcome.withLock { try $0.get() }
            return ArchiveExportReport(folder: folder)
        }
        #expect(model.isIdle)

        let changed = TestSignal()
        withObservationTracking {
            _ = model.isIdle
        } onChange: {
            changed.fire()
        }
        model.start(into: Self.folder)
        await changed.wait(for: 1, "the start was not observed")
        #expect(!model.isIdle, "running is not idle")
        await reached.reached()
        let finishing = try #require(model.task)
        reached.release()
        await finishing.value
        #expect(!model.isIdle, "a result is not idle")
        model.dismiss()
        #expect(model.isIdle)

        outcome.withLock { $0 = .failure(CancellationError()) }
        model.start(into: Self.folder)
        await model.task?.value
        #expect(model.phase == .cancelled)
        #expect(!model.isIdle, "a cancellation is not idle")
        model.dismiss()
        #expect(model.isIdle)

        outcome.withLock { $0 = .failure(CocoaError(.fileWriteNoPermission)) }
        model.start(into: Self.folder)
        await model.task?.value
        guard case .failed = model.phase else {
            Issue.record("the export did not fail: \(model.phase)")
            return
        }
        #expect(!model.isIdle, "a failure is not idle")
        model.dismiss()
        #expect(model.isIdle)
    }

    /// A refused second start asks for no second continued task: one registration and one submission. Counter-proof:
    /// move `background?.exportStarted` above the guard in `start` → two registrations.
    @Test func aRefusedSecondStartAsksForNoSecondTask() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let setup = makeBackground { folder, _ in
            await reached.pass()
            return ArchiveExportReport(folder: folder)
        }
        #expect(setup.model.start(into: Self.folder))
        await setup.submits.wait(for: 1, "the export's submission did not end")
        await reached.reached()
        #expect(!setup.model.start(into: Self.folder))
        #expect(setup.tasks.registrations.count == 1, "the refused start registered a task")
        #expect(setup.submissions.count == 1, "the refused start submitted a task")
        let task = try #require(setup.model.task)
        reached.release()
        await task.value
    }

    /// The chosen folder is recognised with or without a trailing slash, in the folder and in the error's URL (the
    /// fold-in of pklnx/dokumentum-legacy#343's delta review). A `.partial` in a sibling with the same prefix, in the parent, deeper, or in
    /// a folder of the same name elsewhere is not the exporter's own. Counter-proofs: compare the
    /// `.path(percentEncoded:)` strings again → the folder without a slash fails; compare joined components with
    /// `hasPrefix` → the `Export2` and the deeper case fail; compare only the last component of the two folders → the
    /// `/Other/Export` case fails.
    @Test func theChosenFolderMatchesWithOrWithoutATrailingSlash() {
        let name = "Dokumentum Archive 2026-11-16 1432.partial"
        let hints: [URL.DirectoryHint] = [.notDirectory, .isDirectory]
        func system(for folder: URL) -> String {
            CocoaError(
                .fileNoSuchFile,
                userInfo: [NSURLErrorKey: folder, NSFilePathErrorKey: folder.path(percentEncoded: false)]
            ).localizedDescription
        }
        for folderHint in hints {
            let folder = URL(filePath: "/tmp/Export", directoryHint: folderHint)
            for partialHint in hints {
                let partial = URL(filePath: "/tmp/Export/\(name)", directoryHint: partialHint)
                let error = CocoaError(.fileNoSuchFile, userInfo: [NSURLErrorKey: partial])
                let text = ArchiveExportText.failureDescription(of: error, in: folder)
                let label = "folder \(folder.absoluteString), partial \(partial.absoluteString)"
                #expect(text != error.localizedDescription, "the error's own text for \(label)")
                #expect(!text.contains(ArchiveFormat.partialSuffix), "the internal folder is named for \(label)")
                #expect(text == system(for: folder), "not the system's text for the folder, \(label)")
            }
            for elsewhere in ["/tmp/Export2", "/tmp", "/tmp/Export/sub", "/Other/Export"] {
                let partial = URL(filePath: "\(elsewhere)/\(name)", directoryHint: .isDirectory)
                let error = CocoaError(.fileNoSuchFile, userInfo: [NSURLErrorKey: partial])
                #expect(
                    ArchiveExportText.failureDescription(of: error, in: folder) == error.localizedDescription,
                    "renamed for a `.partial` in \(elsewhere), folder \(folder.absoluteString)")
            }
        }
    }

    /// The live export into a missing folder whose URL has no trailing slash names the chosen folder as well, as
    /// `aMissingFolderIsNamedInTheFailure` does for one with a slash. Counter-proof: compare the `.path(percentEncoded:)`
    /// strings again in `failureDescription` → the text names "….partial".
    @Test func aMissingFolderWithoutATrailingSlashIsNamedInTheFailure() async throws {
        let missing = FileManager.default.temporaryDirectory.appending(
            path: "DokumentumTests-Missing-\(UUID().uuidString)", directoryHint: .isDirectory)
        let withoutSlash = URL(filePath: missing.path(percentEncoded: false), directoryHint: .notDirectory)
        let model = ArchiveExportModel(container: try makeInMemoryContainer(), background: nil)
        model.start(into: withoutSlash)
        let task = try #require(model.task)
        await task.value
        guard case .failed(let description) = model.phase else {
            Issue.record("the export did not fail: \(model.phase)")
            return
        }
        #expect(!description.contains(ArchiveFormat.partialSuffix), "the internal folder is named: \(description)")
        #expect(description.contains(missing.lastPathComponent), "the chosen folder is not named: \(description)")
        let system = CocoaError(
            .fileNoSuchFile,
            userInfo: [NSURLErrorKey: withoutSlash, NSFilePathErrorKey: withoutSlash.path(percentEncoded: false)]
        ).localizedDescription
        #expect(description == system)
    }

    /// The live run on the app's container writes a folder the reader reads back (Done-when "read back by the reader",
    /// here on a temporary folder): one document and one in the Trash. Counter-proof: build the live exporter without the
    /// bundle's version → the manifest read back names another app version.
    @Test func theLiveExportIsReadBackByTheReader() async throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let kept = Document(title: "Stromrechnung", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        kept.file = DocumentFile(documentID: kept.id, pdfData: SyntheticPDF.make(pages: [["Stromrechnung"]]))
        kept.text = DocumentText(documentID: kept.id, extractedText: "Stromrechnung")
        let trashed = Document(title: "Alter Brief", createdAt: Date(timeIntervalSince1970: 1_700_000_100))
        trashed.file = DocumentFile(documentID: trashed.id, pdfData: SyntheticPDF.make(pages: [["Alter Brief"]]))
        trashed.deletedAt = Date(timeIntervalSince1970: 1_700_000_200)
        context.insert(kept)
        context.insert(trashed)
        try context.save()
        let picked = FileManager.default.temporaryDirectory.appending(
            path: "DokumentumTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: picked) }

        let model = ArchiveExportModel(container: container, background: nil)
        model.start(into: picked)
        let task = try #require(model.task)
        await task.value
        guard case .finished(let report) = model.phase else {
            Issue.record("the export did not finish: \(model.phase)")
            return
        }
        #expect(report.folder.deletingLastPathComponent().standardizedFileURL == picked.standardizedFileURL)
        #expect(report.documents == 1 && report.trashed == 1)
        #expect(report.withoutText.map(\.instanceID) == [trashed.instanceID])
        let archive = try ArchiveFolder.read(at: report.folder)
        #expect(archive.manifest.complete)
        #expect(Set(archive.documents.map(\.record.instanceID)) == [kept.instanceID, trashed.instanceID])
        #expect(archive.documents.first { $0.isInTrash }?.record.instanceID == trashed.instanceID)
        #expect(archive.manifest.app.version == Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
    }

    /// The result's sentences in English and German: the folder, the count with the Trash, the deleted ones; the two
    /// lists' headings apart. Counter-proof: count only `documents` → "3 documents exported." where 5 are expected.
    @Test func theResultTexts() throws {
        let report = Self.report(documents: 3, trashed: 2, gone: 1)
        func strings(_ language: String) -> [String] {
            ArchiveExportText.result(report).map { line in
                var line = line
                line.locale = Locale(identifier: language)
                return String(localized: line)
            }
        }
        #expect(
            strings("en") == [
                "Exported to “Dokumentum Archive 2026-11-16 1432”.", "5 documents exported.",
                "Including 2 from the Trash.", "1 document was deleted during the export and is not in it.",
            ])
        #expect(
            strings("de") == [
                "Exportiert nach „Dokumentum Archive 2026-11-16 1432“.", "5 Dokumente exportiert.",
                "Davon 2 aus dem Papierkorb.", "1 Dokument wurde während des Exports gelöscht und fehlt darin.",
            ])
        let one = Self.report(documents: 1)
        #expect(ArchiveExportText.result(one).count == 2, "a line for the Trash or deleted ones without any")
        var heading = ArchiveExportText.withoutText(2)
        heading.locale = Locale(identifier: "de")
        #expect(String(localized: heading) == "Ohne Text (2)")
        // The sentence of `stoppedInBackground`, the text of the phase after the system stopped the export in the
        // background (row 21 of the strings list); the view's choice of it for that phase is not pinned here.
        // Counter-proof: change the sentence in the catalog or in `stoppedInBackground` → both fail.
        func sentence(_ text: LocalizedStringResource, _ language: String) -> String {
            var text = text
            text.locale = Locale(identifier: language)
            return String(localized: text)
        }
        #expect(
            sentence(ArchiveExportText.stoppedInBackground, "en")
                == "iOS stopped the export in the background. Export again and keep Dokumentum open until it is done.")
        #expect(
            sentence(ArchiveExportText.stoppedInBackground, "de")
                == "iOS hat den Export im Hintergrund beendet. Exportiere erneut und lass Dokumentum geöffnet, bis er fertig ist."
        )
        // Why a PDF is missing: no file record, or a file record whose data has not arrived. Counter-proof: swap the
        // two cases in `ArchiveExportText.reason` → all four fail.
        func reason(_ reason: ArchiveExportReport.MissingReason, _ language: String) -> String {
            var text = ArchiveExportText.reason(reason)
            text.locale = Locale(identifier: language)
            return String(localized: text)
        }
        #expect(reason(.noRecord, "en") == "No PDF stored")
        #expect(reason(.noRecord, "de") == "Kein PDF gespeichert")
        #expect(reason(.noData, "en") == "Not downloaded to this device yet")
        #expect(reason(.noData, "de") == "Noch nicht auf dieses Gerät geladen")
    }

    #if DEBUG
        /// The UI tests' export without a folder picker is honoured only with an in-memory store, never with an
        /// archive on disk. Counter-proof: drop `!launchStore.choice.isOnDisk` from `mode` → the on-disk launches
        /// return a mode.
        @Test func theUITestExportIsOffWithAStoreOnDisk() {
            let arguments = ["Dokumentum", UITestArchiveExport.argument, "folder"]
            let memory = LaunchStore(choice: .inMemory(seed: false), opened: .inMemory)
            let local = LaunchStore(choice: .local, opened: .local)
            #expect(UITestArchiveExport.mode(arguments: arguments, launchStore: memory) == .folder)
            #expect(UITestArchiveExport.mode(arguments: arguments, launchStore: local) == nil)
            #expect(UITestArchiveExport.mode(arguments: ["Dokumentum"], launchStore: memory) == nil)
        }
    #endif

    // MARK: - Continued processing (iPhone)

    private struct Background {
        let model: ArchiveExportModel
        let background: ArchiveExportBackground
        let tasks: FakeTasks
        let submits: TestSignal
        var submissions: [(String, Bool)] { recorded.all }
        let recorded: Recorded
    }

    final class Recorded {
        var all: [(String, Bool)] = []
    }

    private func makeBackground(refuses: Bool = false, run: @escaping ArchiveExportModel.Run) -> Background {
        let tasks = FakeTasks()
        tasks.refusesContinued = refuses
        let background = ArchiveExportBackground(tasks: tasks)
        let submits = TestSignal()
        let recorded = Recorded()
        background.didSubmit = { identifier, accepted in
            recorded.all.append((identifier, accepted))
            submits.fire()
        }
        let model = ArchiveExportModel(run: run, background: background)
        return Background(
            model: model, background: background, tasks: tasks, submits: submits, recorded: recorded)
    }

    /// An export registers its own `continued.<UUID>` and only then submits it; the started task shows "Exporting
    /// archive" with the documents done of all, and completes with success at the end. Counter-proof: submit without
    /// registering → the fake scheduler records "submitted without a registered handler".
    @Test func anExportAsksForItsOwnContinuedTaskAndReportsProgress() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let setup = makeBackground { _, progress in
            progress(ArchiveExportProgress(done: 3, total: 9))
            await reached.pass()
            return Self.report()
        }
        setup.model.start(into: Self.folder)
        await setup.submits.wait(for: 1, "the export's submission did not end")
        let identifier = try #require(setup.tasks.continuedRequests.last?.identifier)
        #expect(identifier.hasPrefix(BackgroundTaskIdentifier.continuedPrefix))
        #expect(identifier.count > BackgroundTaskIdentifier.continuedPrefix.count)
        #expect(setup.tasks.events == [.register(identifier), .submit(identifier)])
        #expect(setup.tasks.continuedRequests.last?.title == String(localized: "Exporting archive"))
        #expect(setup.submissions.map(\.1) == [true])

        await reached.reached()
        let task = setup.tasks.launch(identifier)
        try await TestSupport.waitUntil("the task shows no progress") {
            task.reports.last?.completed == 3 && task.reports.last?.total == 9
        }
        #expect(task.reports.last?.title == String(localized: "Exporting archive"))
        #expect(
            task.reports.last?.subtitle == BackgroundProcessing.texts(completed: 3, total: 9).subtitle)
        reached.release()
        await setup.model.task?.value
        #expect(task.completions == [true])
    }

    /// The system's expiry cancels the export (whose exporter removes its folder), the phase says it stopped in the
    /// background, and the task completes without success once cleanup has ended (L5). Counter-proofs: the expiry
    /// handler does not cancel → the cancellation signal fails; complete in the expiry handler → completion during
    /// the held cleanup, before the export removed its folder.
    @Test func theExpiryCancelsTheExport() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let ended = TestSignal()
        let cleanup = Checkpoint()
        defer { cleanup.release() }
        let setup = makeBackground { _, _ in
            await reached.pass()
            await TestSupport.waitForCancellation()
            ended.fire()
            await cleanup.pass()
            throw CancellationError()
        }
        setup.model.start(into: Self.folder)
        await setup.submits.wait(for: 1, "the export's submission did not end")
        let identifier = try #require(setup.tasks.continuedRequests.last?.identifier)
        await reached.reached()
        let task = setup.tasks.launch(identifier)
        reached.release()
        task.expire()
        #expect(task.completions.isEmpty, "completed before the export removed its folder")
        // The task is awaited only once the run said it ends (a broken expiry would hold it forever).
        guard await ended.wait(for: 1, "the expiry did not cancel the export") else { return }
        await cleanup.reached()
        #expect(task.completions.isEmpty, "completed during cleanup")
        let finishing = try #require(setup.model.task)
        cleanup.release()
        try await waitForExportEnd(setup.model, task: finishing)
        #expect(setup.model.phase == .stoppedInBackground)
        #expect(task.completions == [false])
    }

    /// The expiry belongs to its export only: after an export that the system's expiry stopped, a second one that the
    /// user cancels says "cancelled". Counter-proof: drop `isExpired = false` from `start` → the second export ends
    /// as `stoppedInBackground`.
    @Test func aCancelAfterAnExpiredExportSaysCancelled() async throws {
        let ended = TestSignal()
        let setup = makeBackground { _, _ in
            await TestSupport.waitForCancellation()
            ended.fire()
            throw CancellationError()
        }
        setup.model.start(into: Self.folder)
        await setup.submits.wait(for: 1, "the first export's submission did not end")
        let identifier = try #require(setup.tasks.continuedRequests.last?.identifier)
        let first = try #require(setup.model.task)
        setup.tasks.launch(identifier).expire()
        guard await ended.wait(for: 1, "the expiry did not cancel the export") else { return }
        await first.value
        #expect(setup.model.phase == .stoppedInBackground)

        setup.model.start(into: Self.folder)
        let second = try #require(setup.model.task)
        setup.model.cancel()
        guard await ended.wait(for: 2, "Cancel did not reach the second export") else { return }
        await second.value
        #expect(setup.model.phase == .cancelled)
    }

    /// `.fail`: the system cannot start the task now, so the export runs in the foreground and ends as usual; a late
    /// launch of that request completes at once. Counter-proof: keep the request after the refusal → the late launch
    /// takes over and is not completed at once.
    @Test func aRefusedRequestLeavesTheExportInTheForeground() async throws {
        let reached = Checkpoint()
        defer { reached.release() }
        let setup = makeBackground(refuses: true) { _, _ in
            await reached.pass()
            return Self.report()
        }
        setup.model.start(into: Self.folder)
        await setup.submits.wait(for: 1, "the export's submission did not end")
        #expect(setup.submissions.map(\.1) == [false])
        let identifier = try #require(setup.tasks.continuedRequests.last?.identifier)
        let late = setup.tasks.launch(identifier)
        #expect(late.completions == [false], "a refused request's launch was not completed at once")
        await reached.reached()
        reached.release()
        await setup.model.task?.value
        #expect(setup.model.phase == .finished(Self.report()))
        #expect(late.completions == [false])
    }

    /// Each export registers a new identifier: a second registration of one would kill the app (pklnx/dokumentum-legacy#194). Counter-proof:
    /// a fixed identifier → the fake scheduler records "registered twice".
    @Test func eachExportRegistersANewIdentifier() async throws {
        let setup = makeBackground { _, _ in Self.report() }
        setup.model.start(into: Self.folder)
        await setup.model.task?.value
        setup.model.start(into: Self.folder)
        await setup.model.task?.value
        await setup.submits.wait(for: 2, "the two submissions did not end")
        let registrations = setup.tasks.registrations
        #expect(registrations.count == 2)
        #expect(Set(registrations).count == 2)
    }

    // MARK: - Late launches (pklnx/dokumentum-legacy#280, L1–L7)

    /// One trace proves report-before-completion; separate report and completion arrays cannot prove their order.
    private final class RecordingTask: BackgroundTaskHandle {
        enum Event: Equatable {
            case report(Int, Int, String, String)
            case complete(Bool)
        }

        let base: BackgroundProcessingTests.FakeTask
        private(set) var events: [Event] = []
        var completions: [Bool] { base.completions }

        init(identifier: String) {
            base = BackgroundProcessingTests.FakeTask(identifier: identifier)
        }

        func onExpiration(_ handler: @escaping @MainActor @Sendable () -> Void) {
            base.onExpiration(handler)
        }

        func report(completed: Int, total: Int, title: String, subtitle: String) {
            events.append(.report(completed, total, title, subtitle))
            base.report(completed: completed, total: total, title: title, subtitle: subtitle)
        }

        func complete(success: Bool) {
            events.append(.complete(success))
            base.complete(success: success)
        }

        func expire() { base.expire() }
    }

    /// Keeps the strict fake's registration/submission checks, but owns a copy of each accepted launch handler (N6):
    /// FakeTasks.launch creates its own handle, so it cannot deliver the recording decorator. Submission can be held
    /// after the fake has recorded it; launch is then independent of the submit continuation.
    private final class ScheduledTasks: BackgroundTaskScheduling {
        let base = FakeTasks()
        private var handlers: [String: @MainActor (any BackgroundTaskHandle) -> Void] = [:]
        var submissionGate: Checkpoint?
        var failHeldSubmission = false

        func register(
            _ identifier: String, launchHandler: @escaping @MainActor (any BackgroundTaskHandle) -> Void
        ) -> Bool {
            let accepted = base.register(identifier, launchHandler: launchHandler)
            if accepted { handlers[identifier] = launchHandler }
            return accepted
        }

        func submitContinued(identifier: String, title: String, subtitle: String) async throws {
            let gate = submissionGate
            let fails = failHeldSubmission
            try await base.submitContinued(identifier: identifier, title: title, subtitle: subtitle)
            if let gate {
                await gate.pass()
                if fails { throw CocoaError(.featureUnsupported) }
            }
        }

        func submitProcessing(identifier: String) async throws {
            try await base.submitProcessing(identifier: identifier)
        }

        func launch(_ identifier: String) throws -> RecordingTask {
            let handler = try #require(handlers[identifier], "launched without a registered handler")
            let task = RecordingTask(identifier: identifier)
            handler(task)
            return task
        }
    }

    @MainActor private struct ScheduledBackground {
        let model: ArchiveExportModel
        let tasks: ScheduledTasks
        let submits: TestSignal

        func identifier(_ index: Int = 0) throws -> String {
            try #require(tasks.base.registrations.dropFirst(index).first)
        }
    }

    private func scheduledBackground(
        tasks: ScheduledTasks = ScheduledTasks(), run: @escaping ArchiveExportModel.Run
    ) -> ScheduledBackground {
        let background = ArchiveExportBackground(tasks: tasks)
        let submits = TestSignal()
        background.didSubmit = { _, _ in submits.fire() }
        return ScheduledBackground(
            model: ArchiveExportModel(run: run, background: background), tasks: tasks, submits: submits)
    }

    /// Join only after the bounded wait observed the task's end, also under a broken cancellation/expiry mutation.
    private func waitForExportEnd(_ model: ArchiveExportModel, task: Task<Void, Never>) async throws {
        try await TestSupport.waitUntil("the export did not end") { model.task == nil }
        await task.value
    }

    private func finalReport(_ done: Int, _ total: Int) -> RecordingTask.Event {
        let (title, subtitle) = ArchiveExportText.backgroundTexts(ArchiveExportProgress(done: done, total: total))
        return .report(done, total, title, subtitle)
    }

    /// L1: the final count belongs to the finished export, even after dismissal. Counter-proofs: old unconditional
    /// false; clear outcome/progress at end; omit final report; complete before report; report a zero total.
    @Test(arguments: [false, true], [3, 0, -1])
    func aLateSuccessReportsItsFinalCountBeforeCompleting(dismiss: Bool, total: Int) async throws {
        let setup = scheduledBackground { _, progress in
            if total >= 0 {
                if total > 0 { progress(ArchiveExportProgress(done: 1, total: total)) }
                progress(ArchiveExportProgress(done: total, total: total))
            }
            return Self.report()
        }
        setup.model.start(into: Self.folder)
        let finishing = try #require(setup.model.task)
        try await waitForExportEnd(setup.model, task: finishing)
        guard await setup.submits.wait(for: 1) else { return }
        #expect(setup.model.phase == .finished(Self.report()))
        if dismiss { setup.model.dismiss() }
        let phase = setup.model.phase
        let late = try setup.tasks.launch(setup.identifier())
        let expected: [RecordingTask.Event] =
            total > 0 ? [finalReport(total, total), .complete(true)] : [.complete(true)]
        #expect(late.events == expected, "final report must precede the late success exactly once")
        #expect(late.completions == [true])
        late.expire()
        #expect(setup.model.phase == phase)
        #expect(late.events == expected)
    }

    /// L2: unsuccessful exports never become late successes. Counter-proof: terminal launches always return true.
    @Test(arguments: [false, true])
    func anUnsuccessfulExportCompletesALateLaunchWithoutSuccess(cancel: Bool) async throws {
        let entered = Checkpoint()
        defer { entered.release() }
        let runs = TestSignal()
        let setup = scheduledBackground { _, _ in
            runs.fire()
            await entered.pass()
            if cancel {
                await TestSupport.waitForCancellation()
                throw CancellationError()
            }
            throw CocoaError(.fileWriteNoPermission)
        }
        setup.model.start(into: Self.folder)
        let finishing = try #require(setup.model.task)
        await entered.reached()
        if cancel { setup.model.cancel() }
        entered.release()
        try await waitForExportEnd(setup.model, task: finishing)
        let phase: ArchiveExportModel.Phase =
            cancel ? .cancelled : .failed(CocoaError(.fileWriteNoPermission).localizedDescription)
        #expect(setup.model.phase == phase)
        let late = try setup.tasks.launch(setup.identifier())
        #expect(late.events == [.complete(false)])
        #expect(setup.model.phase == phase)
        #expect(runs.count == 1)
        guard await setup.submits.wait(for: 1) else { return }
    }

    /// L3: A's late handle cannot take B's progress/expiry. Counter-proofs: attach all launches to current;
    /// report current progress instead of A's; install an expiry on A that cancels current.
    @Test(arguments: [false, true])
    func anOldLaunchCannotTakeOverTheNextExport(launchCurrentFirst: Bool) async throws {
        let held = Checkpoint()
        defer { held.release() }
        let setup = scheduledBackground { folder, progress in
            if folder.lastPathComponent == "B" {
                progress(ArchiveExportProgress(done: 2, total: 9))
                await held.pass()
                try Task.checkCancellation()
                throw CocoaError(.fileWriteNoPermission)
            }
            progress(ArchiveExportProgress(done: 3, total: 3))
            return Self.report()
        }
        setup.model.start(into: Self.folder)
        let first = try #require(setup.model.task)
        try await waitForExportEnd(setup.model, task: first)
        setup.model.start(into: Self.folder.appending(path: "B"))
        let second = try #require(setup.model.task)
        await held.reached()
        let progress = ArchiveExportProgress(done: 2, total: 9)
        try await TestSupport.waitUntil("B has no progress") { setup.model.phase == .running(progress) }
        let oldID = try setup.identifier()
        let newID = try setup.identifier(1)
        var current: RecordingTask?
        if launchCurrentFirst { current = try setup.tasks.launch(newID) }
        let old = try setup.tasks.launch(oldID)
        #expect(old.events == [finalReport(3, 3), .complete(true)])
        old.expire()
        #expect(!second.isCancelled, "old late expiry cancelled B")
        if !launchCurrentFirst { current = try setup.tasks.launch(newID) }
        let live = try #require(current)
        #expect(live.events == [finalReport(2, 9)])
        #expect(setup.model.phase == .running(progress))
        held.release()
        try await waitForExportEnd(setup.model, task: second)
        #expect(setup.model.phase == .failed(CocoaError(.fileWriteNoPermission).localizedDescription))
        #expect(live.completions == [false])
        #expect(old.completions == [true])
        guard await setup.submits.wait(for: 2) else { return }
    }

    /// L4: one last outcome cannot stand in for two identifiers. Counter-proof: reuse/reset one request at start.
    @Test(arguments: [false, true], [false, true])
    func lateOutcomesBelongToTheirIdentifiers(firstSucceeds: Bool, dismiss: Bool) async throws {
        let setup = scheduledBackground { folder, _ in
            if (folder.lastPathComponent == "B") == firstSucceeds { throw CocoaError(.fileWriteNoPermission) }
            return Self.report()
        }
        setup.model.start(into: Self.folder)
        let first = try #require(setup.model.task)
        try await waitForExportEnd(setup.model, task: first)
        if dismiss { setup.model.dismiss() }
        setup.model.start(into: Self.folder.appending(path: "B"))
        let second = try #require(setup.model.task)
        try await waitForExportEnd(setup.model, task: second)
        let b = try setup.tasks.launch(setup.identifier(1))
        let a = try setup.tasks.launch(setup.identifier())
        #expect(b.completions == [!firstSucceeds])
        #expect(a.completions == [firstSucceeds])
        guard await setup.submits.wait(for: 2) else { return }
    }

    /// L5: the system's expired handle fails even when the exporter committed before observing cancellation.
    /// Counter-proof: drop the expiry conjunct from the saved outcome.
    @Test func anExpiredTaskFailsEvenIfTheExportReturnsSuccess() async throws {
        let held = Checkpoint()
        defer { held.release() }
        let setup = scheduledBackground { _, _ in
            await held.pass()
            return Self.report()
        }
        setup.model.start(into: Self.folder)
        let finishing = try #require(setup.model.task)
        await held.reached()
        let handle = try setup.tasks.launch(setup.identifier())
        handle.expire()
        #expect(handle.completions.isEmpty)
        held.release()
        try await waitForExportEnd(setup.model, task: finishing)
        #expect(setup.model.phase == .finished(Self.report()))
        #expect(handle.completions == [false])
        guard await setup.submits.wait(for: 1) else { return }
    }

    /// L5: an old attached handle's callback cannot cancel the next export. Counter-proof: drop the request/handle
    /// identity checks in the expiry handler (a completed handle still retains its callback in the fake).
    @Test func anOldExpirationCannotCancelTheNextExport() async throws {
        let firstHeld = Checkpoint()
        let secondHeld = Checkpoint()
        defer {
            firstHeld.release()
            secondHeld.release()
        }
        let setup = scheduledBackground { folder, _ in
            await (folder.lastPathComponent == "B" ? secondHeld : firstHeld).pass()
            try Task.checkCancellation()
            return Self.report()
        }
        setup.model.start(into: Self.folder)
        let first = try #require(setup.model.task)
        await firstHeld.reached()
        let old = try setup.tasks.launch(setup.identifier())
        firstHeld.release()
        try await waitForExportEnd(setup.model, task: first)
        setup.model.start(into: Self.folder.appending(path: "B"))
        let second = try #require(setup.model.task)
        await secondHeld.reached()
        let live = try setup.tasks.launch(setup.identifier(1))
        old.expire()
        #expect(!second.isCancelled, "old attached expiry cancelled B")
        #expect(live.completions.isEmpty)
        secondHeld.release()
        try await waitForExportEnd(setup.model, task: second)
        #expect(setup.model.phase == .finished(Self.report()))
        #expect(old.completions == [true])
        #expect(live.completions == [true])
        guard await setup.submits.wait(for: 2) else { return }
    }

    /// L6: foreground success does not turn a refused request into an accepted late launch.
    /// Counter-proof: ignore refusal in started.
    @Test func aRefusedRequestStillFailsAfterForegroundSuccess() async throws {
        let tasks = ScheduledTasks()
        tasks.base.refusesContinued = true
        let setup = scheduledBackground(tasks: tasks) { _, _ in Self.report() }
        setup.model.start(into: Self.folder)
        let finishing = try #require(setup.model.task)
        try await waitForExportEnd(setup.model, task: finishing)
        guard await setup.submits.wait(for: 1) else { return }
        let late = try tasks.launch(setup.identifier())
        #expect(setup.model.phase == .finished(Self.report()))
        #expect(late.events == [.complete(false)])
    }

    /// L6: failed registration never submits. Counter-proof: continue past the registration guard.
    @Test func aRefusedRegistrationDoesNotSubmit() async throws {
        let tasks = ScheduledTasks()
        tasks.base.refusesRegistration = true
        let setup = scheduledBackground(tasks: tasks) { _, _ in Self.report() }
        setup.model.start(into: Self.folder)
        let finishing = try #require(setup.model.task)
        try await waitForExportEnd(setup.model, task: finishing)
        guard await setup.submits.wait(for: 1) else { return }
        #expect(tasks.base.continuedRequests.isEmpty)
        #expect(setup.model.phase == .finished(Self.report()))
    }

    /// L7: pending is launchable; returning submission cannot revive an ended export.
    /// Counter-proofs: require accepted before attaching; reset the terminal outcome on submission return.
    @Test(arguments: [false, true], [false, true])
    func aPendingSubmissionCanLaunchAndCannotReviveAnEndedExport(
        launchBeforeEnd: Bool, returnBeforeLateLaunch: Bool
    ) async throws {
        let submission = Checkpoint()
        let run = Checkpoint()
        defer {
            submission.release()
            run.release()
        }
        let tasks = ScheduledTasks()
        tasks.submissionGate = submission
        let setup = scheduledBackground(tasks: tasks) { _, progress in
            progress(ArchiveExportProgress(done: 3, total: 3))
            await run.pass()
            return Self.report()
        }
        setup.model.start(into: Self.folder)
        let finishing = try #require(setup.model.task)
        await submission.reached()
        await run.reached()
        let identifier = try setup.identifier()
        var early: RecordingTask?
        if launchBeforeEnd {
            early = try tasks.launch(identifier)
            #expect(early?.completions.isEmpty == true, "pending submission refused a running launch")
        }
        run.release()
        try await waitForExportEnd(setup.model, task: finishing)
        if let early { #expect(early.completions == [true]) }
        if !launchBeforeEnd && !returnBeforeLateLaunch {
            let late = try tasks.launch(identifier)
            #expect(late.events == [finalReport(3, 3), .complete(true)])
        }
        submission.release()
        guard await setup.submits.wait(for: 1) else { return }
        if !launchBeforeEnd && returnBeforeLateLaunch {
            let late = try tasks.launch(identifier)
            #expect(late.events == [finalReport(3, 3), .complete(true)])
        }
        #expect(setup.model.phase == .finished(Self.report()))
    }

    /// L7: A's submission may fail after B starts. Counter-proof: clear current from the submission's catch.
    @Test func anOldSubmissionFailureDoesNotClearTheNextRequest() async throws {
        let submission = Checkpoint()
        let run = Checkpoint()
        defer {
            submission.release()
            run.release()
        }
        let tasks = ScheduledTasks()
        tasks.submissionGate = submission
        tasks.failHeldSubmission = true
        let setup = scheduledBackground(tasks: tasks) { folder, _ in
            if folder.lastPathComponent == "B" { await run.pass() }
            return Self.report()
        }
        setup.model.start(into: Self.folder)
        let first = try #require(setup.model.task)
        await submission.reached()
        try await waitForExportEnd(setup.model, task: first)
        tasks.submissionGate = nil
        setup.model.start(into: Self.folder.appending(path: "B"))
        let second = try #require(setup.model.task)
        await run.reached()
        guard await setup.submits.wait(for: 1) else { return }
        submission.release()
        guard await setup.submits.wait(for: 2) else { return }
        let live = try tasks.launch(setup.identifier(1))
        #expect(live.completions.isEmpty, "old submission failure cleared B")
        let old = try tasks.launch(setup.identifier())
        #expect(old.completions == [false])
        run.release()
        try await waitForExportEnd(setup.model, task: second)
        #expect(live.completions == [true])
    }
}
