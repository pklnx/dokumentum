import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import Observation
import SwiftData
import Testing

@testable import Dokumentum

/// The Sync lab itself (`SyncLab`, plan of pklnx/dokumentum-legacy#31, Approach 3; reviews A and B of PR pklnx/dokumentum-legacy#155): the first write of a launch on
/// a store on disk waits for the question, the lab's "Empty lab trash" deletes lab documents only, and the device
/// settings (re-queue flag, classification switch) change only with a store on disk. In-memory stores stand in for
/// the store; the `LaunchStore` decides whether the lab asks.
/// A classifier that is available and never asked to classify (the app's settings need one).
private final class AvailableClassifier: DocumentClassifying, @unchecked Sendable {
    var availability: ClassifierAvailability { .available }

    func availabilityChanges() -> AsyncStream<ClassifierAvailability> {
        AsyncStream { $0.finish() }
    }

    func classify(text: String, known: KnownMetadata) async throws -> ClassificationSuggestion {
        Issue.record("the settings never classify")
        return ClassificationSuggestion()
    }
}

@MainActor
struct SyncLabTests {
    /// A defaults suite of the test's own, so the app's settings are never touched.
    private let suite = TestDefaultsSuite(topic: "SyncLab")

    private func makeLab(
        onDisk: Bool, classificationSuite: String?? = nil, retention: TrashRetention = .standard,
        moment: @escaping @MainActor () -> TrashRetention.Moment = { TrashRetention.Moment.system() }
    ) throws -> (lab: SyncLab, container: ModelContainer, writes: TestSignal) {
        let container = try makeInMemoryContainer()
        let launchStore =
            onDisk
            ? LaunchStore(choice: .local, opened: .local)
            : LaunchStore(choice: .inMemory(seed: false), opened: .inMemory)
        let lab = SyncLab(
            container: container, launchStore: launchStore, deviceID: "LAB-DEVICE",
            importer: DocumentImporter(
                container: container, deviceID: "LAB-DEVICE", buildRoot: TestStagingRoot.build.url), processing: nil,
            repair: nil,
            search: SearchIndexer(container: container), monitor: nil, takeoverInterval: nil,
            defaultsSuite: suite.name,
            classificationSuite: classificationSuite, retention: retention, moment: moment)
        let writes = TestSignal()
        lab.didFinishWrite = { writes.fire() }
        return (lab, container, writes)
    }

    private func titles(in container: ModelContainer) throws -> Set<String> {
        Set(try ModelContext(container).fetch(FetchDescriptor<Document>()).map(\.title))
    }

    /// Inserts a document that is not the lab's (no `SyncLab-` prefix), in the trash.
    private func insertForeignTrashedDocument(in container: ModelContainer) throws {
        let context = ModelContext(container)
        let document = Document(title: "Rechnung der Stadtwerke", createdAt: Date())
        document.originalFileName = "Rechnung.pdf"
        document.deletedAt = Date()
        context.insert(document)
        try context.save()
    }

    /// On a store on disk the first write waits for the question and nothing is written before it; "Empty lab trash"
    /// then deletes the trashed lab document and keeps the trashed document the lab did not create (review A, B1);
    /// the next write of the launch runs without a question.
    @Test func emptyLabTrashAsksFirstAndKeepsOtherDocuments() async throws {
        let (lab, container, writes) = try makeLab(onDisk: true)
        defer { suite.remove() }
        let trashedLab = try SyncLabActions.insertLegacyDocument(
            in: container, deviceID: "LAB-DEVICE", word: "syncwaaaaaa", pages: 1)
        let keptLab = try SyncLabActions.insertLegacyDocument(
            in: container, deviceID: "LAB-DEVICE", word: "syncwbbbbbb", pages: 1)
        _ = try DocumentTrash(context: ModelContext(container)).moveToTrash([trashedLab])
        try insertForeignTrashedDocument(in: container)
        await lab.refresh()
        #expect(SyncLab.labTrash(of: lab.rows ?? []) == [trashedLab])

        lab.emptyTrash()
        #expect(lab.isConfirmingWrite, "the first write on a store on disk did not ask")
        #expect(try titles(in: container).count == 3, "something was written before the question was answered")

        lab.confirmWrites()
        await writes.wait(for: 1, "the confirmed write did not finish")
        #expect(
            try titles(in: container) == ["SyncLab legacy syncwbbbbbb", "Rechnung der Stadtwerke"],
            "Empty lab trash deleted more than the trashed lab document")
        #expect(lab.message?.contains("other trashed documents kept: 1") == true)

        lab.trash(keptLab)
        #expect(!lab.isConfirmingWrite, "a second write of the launch asked again")
        await writes.wait(for: 2, "the second write did not run")
        #expect(lab.rows?.first { $0.instanceID == keptLab }?.isTrashed == true)
    }

    /// A cancelled question writes nothing, and the next write asks again.
    @Test func aCancelledQuestionWritesNothingAndAsksAgain() async throws {
        let (lab, container, writes) = try makeLab(onDisk: true)
        defer { suite.remove() }
        let id = try SyncLabActions.insertLegacyDocument(
            in: container, deviceID: "LAB-DEVICE", word: "syncwcccccc", pages: 1)

        lab.deleteDirectly(id)
        #expect(lab.isConfirmingWrite)
        lab.cancelWrite()
        #expect(!lab.isConfirmingWrite)
        #expect(try titles(in: container) == ["SyncLab legacy syncwcccccc"])
        #expect(writes.count == 0)

        lab.deleteDirectly(id)
        #expect(lab.isConfirmingWrite, "the write after a cancel did not ask")
        lab.confirmWrites()
        await writes.wait(for: 1, "the confirmed delete did not run")
        #expect(try titles(in: container).isEmpty)
    }

    /// With an in-memory store the lab writes documents without a question, but it never changes the device's
    /// settings: those are the app's own defaults on this Mac or simulator (review B, N7).
    @Test func anInMemoryStoreNeverChangesTheDeviceSettings() async throws {
        let (lab, container, writes) = try makeLab(onDisk: false)
        let defaults = try #require(UserDefaults(suiteName: suite.name))
        defer { suite.remove() }
        defaults.set(true, forKey: ProcessingRequeue.flagKey)
        #expect(!lab.canChangeDeviceSettings)

        lab.resetRequeueFlag()
        lab.setClassification(false)
        #expect(!lab.isConfirmingWrite)
        #expect(lab.isRequeueDone, "the re-queue flag was reset on an in-memory store")
        #expect(lab.isClassificationEnabled, "the classification switch changed on an in-memory store")

        let id = try SyncLabActions.insertLegacyDocument(
            in: container, deviceID: "LAB-DEVICE", word: "syncwdddddd", pages: 1)
        lab.deleteDirectly(id)
        #expect(!lab.isConfirmingWrite, "an in-memory store asked")
        await writes.wait(for: 1, "the write did not run")
        #expect(try titles(in: container).isEmpty)
    }

    /// With a store on disk the device settings change after the question: the re-queue flag is cleared and the
    /// classification switch follows the toggle (#1's `classification.enabled`).
    @Test func aStoreOnDiskChangesTheDeviceSettingsAfterTheQuestion() async throws {
        let (lab, _, writes) = try makeLab(onDisk: true)
        let defaults = try #require(UserDefaults(suiteName: suite.name))
        defer { suite.remove() }
        defaults.set(true, forKey: ProcessingRequeue.flagKey)
        #expect(lab.canChangeDeviceSettings)
        #expect(lab.isClassificationEnabled, "the switch is on unless set")

        // The toggle reads `isClassificationEnabled`: a confirmed write must change it observably (review B, N3).
        let changed = TestSignal()
        withObservationTracking {
            _ = lab.isClassificationEnabled
        } onChange: {
            changed.fire()
        }
        lab.setClassification(false)
        #expect(lab.isConfirmingWrite)
        #expect(lab.isClassificationEnabled, "the switch changed before the question was answered")
        #expect(changed.count == 0)
        lab.confirmWrites()
        await writes.wait(for: 1, "the switch was not set")
        #expect(!lab.isClassificationEnabled)
        #expect(changed.count == 1, "the toggle's value changed without notifying its view")
        #expect(defaults.object(forKey: ClassificationSettings.enabledKey) as? Bool == false)

        lab.resetRequeueFlag()
        await writes.wait(for: 2, "the flag was not reset")
        #expect(!lab.isRequeueDone)
    }

    /// The lab's "Classify on this device" and the app's own switch (pklnx/dokumentum-legacy#139, `SuggestionSettings`) are one setting: the
    /// lab reads and writes the switch in the suite the app gives it (`DokumentumApp.settingsSuite(isOnDisk:)`, the
    /// processing queue's for a store on disk), apart from the lab's other per-device values. A change in the lab shows
    /// in the app's settings when they open (`refresh()`), and a change in the app's settings shows in the lab's line.
    @Test func theLabToggleAndTheAppSettingsAreOneSwitch() async throws {
        #expect(DokumentumApp.settingsSuite(isOnDisk: true) == ProcessingFailures().defaultsSuite)
        let switchSuite = TestDefaultsSuite(topic: "SyncLab-Switch")
        defer {
            suite.remove()
            switchSuite.remove()
        }
        let (lab, _, writes) = try makeLab(onDisk: true, classificationSuite: switchSuite.name)
        let settings = SuggestionSettings(
            classifier: AvailableClassifier(), settings: ClassificationSettings(defaultsSuite: switchSuite.name),
            requestRun: {})
        #expect(lab.isClassificationEnabled)
        #expect(settings.isEnabled)

        lab.setClassification(false)
        lab.confirmWrites()
        await writes.wait(for: 1, "the lab's switch was not written")
        settings.refresh()
        #expect(!settings.isEnabled, "the app's settings do not show the lab's change")
        #expect(
            ClassificationSettings(defaultsSuite: suite.name).isEnabled, "the lab wrote its own suite, not the app's")

        settings.setEnabled(true)
        _ = await lab.refreshThisDevice()
        #expect(lab.isClassificationEnabled, "the lab's line does not follow the app's settings")

        // Off in the app's settings, while the lab's own suite still reads the default "on": only a lab that reads the
        // app's suite shows "off" (review B of pklnx/dokumentum-legacy#155, N1: "on" alone cannot tell the suites apart).
        settings.setEnabled(false)
        _ = await lab.refreshThisDevice()
        #expect(!lab.isClassificationEnabled, "the lab reads its own suite, not the app's")
        #expect(ClassificationSettings(defaultsSuite: suite.name).isEnabled, "the lab's own suite changed")
    }

    /// A change of the classification switch outside the lab (later #1 part 3's settings switch) shows at the "This
    /// device" section's next periodic read and when the lab refreshes, so step Z's check never reads a stale value
    /// (review B of round 2, N1).
    @Test func theClassificationLineFollowsAChangeOutsideTheLab() async throws {
        let (lab, _, _) = try makeLab(onDisk: true)
        defer { suite.remove() }
        #expect(lab.isClassificationEnabled)

        ClassificationSettings(defaultsSuite: suite.name).isEnabled = false
        _ = await lab.refreshThisDevice()
        #expect(!lab.isClassificationEnabled, "the periodic read kept the old value")

        ClassificationSettings(defaultsSuite: suite.name).isEnabled = true
        await lab.refresh()
        #expect(lab.isClassificationEnabled, "the lab's refresh kept the old value")
    }

    /// The lab's restore reads the launch's Trash rule at the launch's moment, as the app's does (`LibraryTrash`): with
    /// a 1-minute rule (`-TrashRetentionMinutes 1`) it refuses a document trashed more than a minute ago, and restores
    /// it while the minute lasts (resume plan of PR pklnx/dokumentum-legacy#155, B1 a; case T-D in `sync.md`).
    @Test func theLabRefusesToRestoreAnExpiredDocument() async throws {
        let movedAt = Date(timeIntervalSince1970: 1_800_000_000)
        var now = movedAt.addingTimeInterval(120)
        let (lab, container, writes) = try makeLab(
            onDisk: false, retention: .minutes(1), moment: { TrashRetention.Moment.system(now: now) })
        let id = try SyncLabActions.insertLegacyDocument(
            in: container, deviceID: "LAB-DEVICE", word: "syncweeeeee", pages: 1)
        _ = try DocumentTrash(context: ModelContext(container), now: { movedAt }).moveToTrash([id])

        lab.restore(id)
        await writes.wait(for: 1, "the restore did not run")
        #expect(lab.message == "Restored: 0", "the lab restored a document past the launch's rule")
        #expect(lab.rows?.first { $0.instanceID == id }?.isTrashed == true)

        now = movedAt.addingTimeInterval(30)
        lab.restore(id)
        await writes.wait(for: 2, "the second restore did not run")
        #expect(lab.message == "Restored: 1", "the lab refused a document within the rule")
        #expect(lab.rows?.first { $0.instanceID == id }?.isTrashed == false)
    }

    /// The "This device" section's purge line names the mode, the start of the last successful import of the purge's own
    /// store and the last run's counts, and the event log names each event's store, marked as this store's or another's
    /// (resume plan of PR pklnx/dokumentum-legacy#155, item 4: so case T-D (b) can be diagnosed when nothing is purged).
    @Test func thePurgeLineAndTheEventsStoreAreShown() async throws {
        var report = TrashPurgeReport()
        report.trashed = 3
        report.due = 2
        report.deleted = 1
        report.waiting = 1
        let (changes, _) = AsyncStream<Void>.makeStream()
        let (events, eventInput) = AsyncStream<CloudImportEvent>.makeStream()
        let purge = TrashPurgeScheduler(
            purger: FixedPurger(report: report), mode: .importGate, storeIdentifier: "OWN-STORE-0001",
            changes: changes, importEvents: events)
        defer { purge.stop() }
        let runs = TestSignal()
        let imports = TestSignal()
        purge.didFinishRun = { _ in runs.fire() }
        purge.didHandleImport = { _ in imports.fire() }
        let container = try makeInMemoryContainer()
        let lab = SyncLab(
            container: container, launchStore: LaunchStore(choice: .inMemory(seed: false), opened: .inMemory),
            deviceID: "LAB-DEVICE",
            importer: DocumentImporter(
                container: container, deviceID: "LAB-DEVICE", buildRoot: TestStagingRoot.build.url),
            processing: nil, repair: nil, search: SearchIndexer(container: container), monitor: nil,
            takeoverInterval: nil, defaultsSuite: suite.name, retention: .minutes(2), trashPurge: purge)
        #expect(lab.trashPurgeSummary.contains("mode importGate, store OWN-STOR"))
        #expect(lab.trashPurgeSummary.contains("last own-store import none"))
        #expect(lab.trashPurgeSummary.contains("last run: no run yet"))
        #expect(lab.trashRule.hasPrefix("2 min"))

        purge.start()
        await runs.wait(for: 1, "the launch run did not end")
        let started = Date().addingTimeInterval(-60)
        eventInput.yield(CloudImportEvent(succeeded: true, started: started, storeIdentifier: "OTHER-STORE"))
        eventInput.yield(CloudImportEvent(succeeded: true, started: started, storeIdentifier: "OWN-STORE-0001"))
        await imports.wait(for: 2, "the imports were not handled")
        await runs.wait(for: 2, "the own store's import did not run the purge")
        let line = lab.trashPurgeSummary
        #expect(line.contains("last own-store import \(SyncLabFormat.time(started))"), "\(line)")
        #expect(line.contains("purged 1 of due 2 (trashed 3, waiting 1"), "\(line)")

        let event = CloudSyncEvent(
            kind: .importing, started: started, ended: started.addingTimeInterval(1), succeeded: true,
            storeIdentifier: "OWN-STORE-0001")
        #expect(SyncLabFormat.event(event, ownStore: "OWN-STORE-0001").hasSuffix("ok · store OWN-STOR (this store)"))
        #expect(SyncLabFormat.event(event, ownStore: "OTHER-STORE").hasSuffix("· store OWN-STOR (other store)"))
        var unknown = event
        unknown.storeIdentifier = ""
        #expect(SyncLabFormat.event(unknown, ownStore: "OWN-STORE-0001").hasSuffix("· store unknown"))
    }

    /// The dedupe line (pklnx/dokumentum-legacy#363): the mode, the settle, the gate's import start and the last run. Under `.never`, and under
    /// `.importGate` with the CloudKit switch off, the planned groups are "held by the mode" and the line says the count
    /// never runs down; with the switch on they are "settling" (pklnx/dokumentum-legacy#363, N4 and N5 of the reviews of pklnx/dokumentum-legacy#367).
    @Test func theDedupeLineTellsHeldByTheModeFromSettling() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var report = RepairReport()
        report.dedupe.ran = true
        report.dedupe.mode = .never
        report.dedupe.counts.settling = 3
        report.dedupe.counts.deferredConflict = 2
        let off = SyncLab.dedupeSummary(
            launch: DedupeLaunch(
                decided: .importGate, settle: DedupeGate.standardSettle, cloudKitAllowed: false, holdsRelink: false),
            lastImportStart: start, report: report, completedRuns: 1)
        #expect(off.contains("mode importGate, CloudKit switch off: held by the mode"), "\(off)")
        #expect(off.contains("settle 7 days"), "\(off)")
        #expect(off.contains("last own-store import \(SyncLabFormat.time(start))"), "\(off)")
        #expect(off.contains("held by the mode 3 groups (never runs down)"), "\(off)")
        #expect(off.contains("conflict 2"), "\(off)")
        #expect(!off.contains("settling"), "\(off)")

        report.dedupe.mode = .importGate
        report.dedupe.applied = []
        let on = SyncLab.dedupeSummary(
            launch: DedupeLaunch(decided: .importGate, settle: 600, cloudKitAllowed: true, holdsRelink: false),
            lastImportStart: nil,
            report: report, completedRuns: 1)
        #expect(on.contains("CloudKit switch on (-DedupeOnCloudKit)"), "\(on)")
        #expect(on.contains("settle 10 min (-DedupeSettleMinutes)"), "\(on)")
        #expect(on.contains("last own-store import none"), "\(on)")
        #expect(on.contains("settling 3 groups"), "\(on)")
        #expect(!on.contains("held by the mode"), "\(on)")

        let none = SyncLab.dedupeSummary(launch: .none, lastImportStart: nil, report: nil, completedRuns: 0)
        #expect(none.contains("mode never (no mode: test, in-memory store or -UITest*)"), "\(none)")
        #expect(none.contains("last run: no run yet"), "\(none)")
        var skipped = RepairReport()
        skipped.dedupe.ran = false
        let notRun = SyncLab.dedupeSummary(launch: .none, lastImportStart: nil, report: skipped, completedRuns: 1)
        #expect(notRun.contains("not run (an earlier pass wrote, failed or met another save)"), "\(notRun)")
        #expect(
            SyncLab.dedupeSummary(launch: .none, lastImportStart: nil, report: nil, completedRuns: 1)
                .contains("last run: failed"))
    }

    /// T7 (pklnx/dokumentum-legacy#416): on a CloudKit choice whose store opened locally, and on a `-UITest*` launch that leaves the CloudKit
    /// choice on the synced file, the dedupe line says that pass 4 links nothing there; the local fallback of a CloudKit
    /// choice stays plain `never`, a test run keeps its "no mode" text. *Counter-proofs:* removing the hold case after
    /// the `.importGate` cases fails the first expectation; removing the one before `(nil, _, _)` fails the `-UITest*`
    /// one.
    @Test func theDedupeLineTellsTheHoldOfACloudKitChoiceOpenedLocally() {
        let hold = SyncLab.dedupeSummary(
            launch: DedupeLaunch.release(
                choice: .cloudKit, opened: .local, arguments: ["Dokumentum"], isRunningTests: false),
            lastImportStart: nil, report: nil, completedRuns: 0)
        #expect(hold.contains("mode never (CloudKit choice opened locally; pass 4 links nothing)"), "\(hold)")
        let fallback = SyncLab.dedupeSummary(
            launch: DedupeLaunch.release(
                choice: .cloudKit, opened: .localFallback, arguments: ["Dokumentum"], isRunningTests: false),
            lastImportStart: nil, report: nil, completedRuns: 0)
        #expect(fallback.contains("mode never;"), "\(fallback)")
        #expect(!fallback.contains("pass 4 links nothing"), "\(fallback)")
        let uiTest = SyncLab.dedupeSummary(
            launch: DedupeLaunch.release(
                choice: .cloudKit, opened: .cloudKit, arguments: ["Dokumentum", "-UITestToday", "YES"],
                isRunningTests: false),
            lastImportStart: nil, report: nil, completedRuns: 0)
        #expect(uiTest.contains("mode never (-UITest* launch on the synced file; pass 4 links nothing)"), "\(uiTest)")
        let testRun = SyncLab.dedupeSummary(
            launch: DedupeLaunch.release(
                choice: .inMemory(seed: false), opened: .inMemory, arguments: ["Dokumentum"], isRunningTests: true),
            lastImportStart: nil, report: nil, completedRuns: 0)
        #expect(testRun.contains("mode never (no mode: test, in-memory store or -UITest*)"), "\(testRun)")
    }

    /// N3 of the second review of pklnx/dokumentum-legacy#417: the repair line shows how many blobs pass 4 holds back (`relinkWaiting`, pklnx/dokumentum-legacy#408's
    /// wait and pklnx/dokumentum-legacy#416's hold). *Counter-proof:* dropping the count from `repairCounts` fails it.
    @Test func theRepairLineShowsTheWaitingBlobs() {
        var report = RepairReport()
        report.relinkWaiting = 4
        report.counts.orphanFiles = 4
        let line = SyncLab.repairCounts(report)
        #expect(line.contains("orphans files 4"), "\(line)")
        #expect(line.hasSuffix("; relink waiting 4"), "\(line)")
        #expect(SyncLab.repairCounts(nil) == "no run yet")
    }

    /// pklnx/dokumentum-legacy#331, N11: the repair line counts the copies of tags, correspondents and types (groups, tied, differing).
    /// *Counter-proof:* dropping the counts from `repairCounts` fails it.
    @Test func theRepairLineCountsTheMetadataCopies() {
        var report = RepairReport()
        report.metadataCopies = MetadataCopies.Counts(groups: 3, tied: 1, differing: 2)
        let line = SyncLab.repairCounts(report)
        #expect(line.contains("; metadata copies 3, tied 1, differing 2; "), "\(line)")
    }

    /// pklnx/dokumentum-legacy#331: the lab's tag move writes the pick of a copied lab tag (`MetadataCopies.pick(tags:)`), the copy the library
    /// shows, and leaves the hidden copy as it was, in both insertion orders. *Counter-proof:* the oldest `createdAt`, as
    /// before, is fetch order on copies that share it and moves the hidden copy in one order.
    @Test(arguments: [false, true])
    func theTagMoveWritesThePickOfACopiedTag(pickFirst: Bool) throws {
        let container = try makeInMemoryContainer()
        let context = ModelContext(container)
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let parent = DokumentumCore.Tag(name: "SyncLab-Parent", createdAt: created)
        context.insert(parent)
        let child = UUID()
        let smaller = UUID(uuidString: "00000000-0000-4000-8000-000000000331")!
        let larger = UUID(uuidString: "00000000-0000-4000-8000-000000000332")!
        for token in pickFirst ? [smaller, larger] : [larger, smaller] {
            let copy = DokumentumCore.Tag(name: "SyncLab-Child", createdAt: created)
            (copy.id, copy.instanceID, copy.tiebreaker) = (child, child, token)
            context.insert(copy)
            try context.save()
        }

        try SyncLabActions.moveTag(child, under: parent.instanceID, in: container)

        let copies = try ModelContext(container).fetch(
            FetchDescriptor<DokumentumCore.Tag>(predicate: #Predicate { $0.instanceID == child }))
        let parents = Dictionary(
            uniqueKeysWithValues: copies.compactMap { copy in
                copy.tiebreaker.map { ($0, copy.parent?.instanceID) }
            })
        #expect(parents[smaller] == .some(parent.instanceID), "the pick moved")
        #expect(parents[larger] == .some(nil), "the hidden copy stays at the top level")
    }

    /// T10 (pklnx/dokumentum-legacy#54, PR B): the lab of a refused launch runs nothing and says why. With the in-memory store a refusal really
    /// has, `perform` does not run the write; with a store that would otherwise ask (`.local`), it neither asks nor lets
    /// the lab change a device setting, so the refusal alone is what stops it. Counter-proof: remove the guard in
    /// `perform` → the write runs.
    @Test func aRefusedSyncLabRunsNothing() async throws {
        let container = try makeInMemoryContainer()
        func lab(_ choice: StoreChoice, _ opened: ArchiveStore.OpenedStore) -> SyncLab {
            SyncLab(
                container: container,
                launchStore: LaunchStore(choice: choice, opened: opened, refusal: StoreRefused(.tooNew)),
                deviceID: "LAB-DEVICE",
                importer: DocumentImporter(
                    container: container, deviceID: "LAB-DEVICE", buildRoot: TestStagingRoot.build.url),
                processing: nil, repair: nil, search: SearchIndexer(container: container), monitor: nil,
                takeoverInterval: nil, defaultsSuite: suite.name)
        }
        defer { suite.remove() }

        let refused = lab(ArchiveStore.refusedLaunchChoice, .inMemory)
        var ran = false
        refused.perform { ran = true }
        // A write that was started runs on the main actor before this task does.
        await Task { @MainActor in }.value
        #expect(!ran, "the write ran")
        #expect(refused.refusedLine == "Store refused: tooNew")
        #expect(refused.message == "Store refused: tooNew")

        let onDisk = lab(.local, .local)
        onDisk.perform { ran = true }
        await Task { @MainActor in }.value
        #expect(!ran, "the write ran")
        #expect(!onDisk.isConfirmingWrite, "the lab asked to write on a refused launch")
        #expect(!onDisk.canChangeDeviceSettings)
        onDisk.setClassification(false)
        #expect(onDisk.isClassificationEnabled, "the switch changed")

        let opened = try makeLab(onDisk: false).lab
        #expect(opened.refusedLine == nil)
    }
}

/// A purge that returns the same report every run.
private struct FixedPurger: TrashPurging {
    let report: TrashPurgeReport

    func run(mode: TrashPurgeMode, lastImportStart: Date?) async -> TrashPurgeReport? {
        report
    }
}
