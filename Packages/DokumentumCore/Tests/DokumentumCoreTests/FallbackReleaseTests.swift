import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// The release (pklnx/dokumentum-legacy#54 item 11, part 3; plan §5, R2–R6, R8): the rows of taken-over documents leave the fallback file, and
/// only there, when every condition holds. Every store is a guarded temporary one (`TestSupport.makeContainerOnDisk`);
/// the release refuses a live fallback path in a test run before it reads anything.
@Suite(.offThePool)
struct FallbackReleaseTests {
    typealias F = FallbackFixtures

    static let accountA = "ACCOUNT-A"

    static func release(
        _ holding: FallbackArchive.Holding, _ f: F, archive: FallbackReleaseGate.Archive = .local,
        account: String? = accountA, hooks: FallbackArchive.ReleaseHooks = .init()
    ) async -> FallbackArchive.ReleaseReport {
        await FallbackArchive.release(
            holding, from: f.primary, archive: archive, allowsRelease: true, account: account, hooks: hooks)
    }

    static func entry(_ owner: FallbackTakeoverRecordStore, _ f: F) async throws -> FallbackTakeoverRecord.Entry? {
        await owner.read(for: try f.stores).record?.entries[uuid(1).uuidString]
    }

    /// A take-over of one document in launch 1, marked by an export under `account`.
    static func markedInLaunchOne(_ f: F, account: String?) async throws -> FallbackReleaseGate.Archive {
        try F.seed(1, in: f.fallback)
        let archive = FallbackReleaseGate.Archive.cloudKit(storeIdentifier: try f.stores.archive)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        export(f, owner: f.record, store: try f.stores.archive)
        if let account {
            #expect(
                await release(try await f.inspect(), f, archive: archive, account: account).waitingForLaterLaunch == 1)
        } else {
            // A mark written before the account was recorded.
            try await f.record.markFirstExport([uuid(1)], launch: f.record.exports.launch, for: try f.stores)
        }
        return archive
    }

    /// The next launch: its own owner, its inspection and one export observed.
    static func nextLaunch(_ f: F) async throws -> (FallbackTakeoverRecordStore, FallbackArchive.Holding) {
        let owner = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL)
        let holding = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: owner).holding)
        export(f, owner: owner, store: try f.stores.archive)
        return (owner, holding)
    }

    /// The fallback's own rows of every kind, for "the fallback holds no Document".
    static func counts(_ container: ModelContainer) throws -> [Int] {
        let context = ModelContext(container)
        return [
            try context.fetchCount(FetchDescriptor<Document>()),
            try context.fetchCount(FetchDescriptor<DocumentFile>()),
            try context.fetchCount(FetchDescriptor<DocumentText>()),
            try context.fetchCount(FetchDescriptor<DocumentThumbnail>()),
        ]
    }

    static func deleteArchiveRows(_ instance: UUID, in container: ModelContainer) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        for row in try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instance })) {
            context.delete(row)
        }
        try context.save()
    }

    /// One export event of `store`, started and ended as the mirroring posts them.
    static func export(_ f: F, owner: FallbackTakeoverRecordStore, store: String, ok: Bool = true) {
        let identifier = UUID()
        let now = Date.now
        owner.exports.observe(
            CloudSyncEvent(
                identifier: identifier, kind: .exporting, started: now, ended: nil, succeeded: false,
                storeIdentifier: store))
        owner.exports.observe(
            CloudSyncEvent(
                identifier: identifier, kind: .exporting, started: now, ended: now, succeeded: ok,
                storeIdentifier: store))
    }

    // MARK: - R2

    /// R2. A taken-over document leaves the fallback only: afterwards the fallback holds no `Document` and none of its
    /// linked files and texts, the archive keeps every row, the fallback file and the record exist, and the inspection
    /// finds nothing; also for a forked pick (B2), whose archive keeps both versions. Counter-proof: delete in the
    /// archive's context.
    @Test func aTakenOverDocumentLeavesTheFallbackOnly() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        try F.seed(2, in: f.fallback, trash: true)
        // The fallback's thumbnails go with their document by the cascade (N5 of the review of pklnx/dokumentum-legacy#438).
        for instance in [uuid(1), uuid(2)] {
            try F.edit(instance, in: f.fallback) { document in
                let thumbnail = DocumentThumbnail(documentID: document.id, imageData: Data([1, 2, 3]))
                document.modelContext?.insert(thumbnail)
                document.thumbnail = thumbnail
            }
        }
        #expect(try Self.counts(f.fallback) == [2, 2, 2, 2])
        let taken = await f.takeOver(try await f.inspect())
        #expect(taken.imported == 2)
        let archiveBefore = try Self.counts(f.primary)
        // The archive's thumbnails are its own (the import makes them); they stay with the archive's rows.
        #expect(archiveBefore.prefix(3) == [2, 2, 2])
        let report = await Self.release(try await f.inspect(), f)
        #expect(report.released == 2 && report.kept == 0)
        #expect(try Self.counts(f.fallback) == [0, 0, 0, 0])
        #expect(try Self.counts(f.primary) == archiveBefore)
        #expect(FileManager.default.fileExists(atPath: f.fallbackURL.path))
        #expect(FileManager.default.fileExists(atPath: f.record.url.path))
        #expect(await f.record.read(for: try f.stores).record?.entries.isEmpty == true)
        let after = try await f.inspect()
        #expect(after.counts == FallbackTakeoverPlan.Counts([]))

        // A forked pick: taken over, edited in the fallback, taken over again as a fork, then released.
        try F.seed(3, in: f.fallback)
        _ = await f.takeOver(try await f.inspect())
        try F.edit(uuid(3), in: f.fallback) {
            $0.title = "Edited in the fallback"
            $0.modifiedAt += 1
        }
        let changed = try await f.inspect()
        #expect(changed.states[uuid(3)] == .changed)
        let fork = FallbackTakeoverPlan.forkIdentity(try #require(changed.picks.first))
        #expect(await f.takeOver(changed).forked == 1)
        let forked = try await f.inspect()
        #expect(forked.states[uuid(3)] == .takenOver(recorded: true, kind: .forked, target: fork.documentInstanceID))
        #expect(await Self.release(forked, f).released == 1)
        #expect(try Self.counts(f.fallback)[0] == 0)
        let archive = try F.documents(f.primary).map(\.instanceID)
        #expect(Set(archive) == [uuid(1), uuid(2), uuid(3), fork.documentInstanceID])
    }

    /// The syncing archive's path through Core: an export of the archive's store observed after the take-over marks
    /// the entry with this launch and releases nothing; a second export in the same launch neither; the next launch
    /// (a new record owner, so a new launch) releases after its own observed export. Another store's export and a
    /// failed one count for nothing.
    @Test func aSyncingArchiveReleasesAfterTwoExportsInTwoLaunches() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        let store = try f.stores.archive
        let archive = FallbackReleaseGate.Archive.cloudKit(storeIdentifier: store)
        // An export that started and ended before the take-over wrote its entry.
        Self.export(f, owner: f.record, store: store)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let holding = try await f.inspect()
        var report = await Self.release(holding, f, archive: archive)
        #expect(report.released == 0 && report.waitingForExport == 1)
        Self.export(f, owner: f.record, store: "OTHER-STORE")
        Self.export(f, owner: f.record, store: store, ok: false)
        report = await Self.release(holding, f, archive: archive)
        #expect(report.waitingForExport == 1)
        #expect(await f.record.read(for: try f.stores).record?.entries[uuid(1).uuidString]?.firstExportLaunch == nil)

        Self.export(f, owner: f.record, store: store)
        report = await Self.release(holding, f, archive: archive)
        #expect(report.released == 0 && report.waitingForLaterLaunch == 1)
        let marked = await f.record.read(for: try f.stores).record?.entries[uuid(1).uuidString]
        #expect(marked?.firstExportLaunch == f.record.exports.launch)
        Self.export(f, owner: f.record, store: store)
        #expect(await Self.release(holding, f, archive: archive).waitingForLaterLaunch == 1)
        #expect(try F.documents(f.fallback).count == 1)

        // The next launch: its own owner and launch.
        let next = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL)
        let later = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: next).holding)
        #expect(await Self.release(later, f, archive: archive).waitingForExport == 1)
        Self.export(f, owner: next, store: store)
        #expect(await Self.release(later, f, archive: archive).released == 1)
        #expect(try F.documents(f.fallback).isEmpty)
        #expect(try F.documents(f.primary).count == 1)
    }

    // MARK: - B1 of the review of pklnx/dokumentum-legacy#438: a row inserted again

    /// The take-over's afterSave writes new evidence for a row it really inserted, also when the entry equals the
    /// stored one: the old export mark goes, and the gate needs exports after the new insert (B1 of the review of
    /// pklnx/dokumentum-legacy#438, the reviewer's probe). Launch 1 takes over and marks; launch 2 finds the archive's row gone, observes an
    /// export, and takes over again with no pass between; the next pass releases nothing, and only the two new exports,
    /// in this launch and a later one, release. Counter-proof: the afterSave write skips an equal entry (the old mark
    /// survives and the pass releases at once).
    @Test func aDocumentTakenOverAgainWaitsForNewExports() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        let store = try f.stores.archive
        let archive = FallbackReleaseGate.Archive.cloudKit(storeIdentifier: store)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        Self.export(f, owner: f.record, store: store)
        #expect(await Self.release(try await f.inspect(), f, archive: archive).waitingForLaterLaunch == 1)

        let second = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL)
        try Self.deleteArchiveRows(uuid(1), in: f.primary)
        Self.export(f, owner: second, store: store)
        let pending = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: second).holding)
        #expect(pending.states[uuid(1)] == .pending)
        #expect(await f.takeOver(pending).imported == 1)
        #expect(await second.read(for: try f.stores).record?.entries[uuid(1).uuidString]?.firstExportLaunch == nil)
        let taken = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: second).holding)
        var report = await Self.release(taken, f, archive: archive)
        #expect(report.released == 0 && report.waitingForExport == 1)
        #expect(try F.documents(f.fallback).count == 1)
        Self.export(f, owner: second, store: store)
        report = await Self.release(taken, f, archive: archive)
        #expect(report.released == 0 && report.waitingForLaterLaunch == 1)

        let third = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL)
        let later = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: third).holding)
        #expect(await Self.release(later, f, archive: archive).waitingForExport == 1)
        Self.export(f, owner: third, store: store)
        #expect(await Self.release(later, f, archive: archive).released == 1)
        #expect(try F.documents(f.fallback).isEmpty && F.documents(f.primary).count == 1)
    }

    /// An entry whose target left the archive is dropped by the pass, so a target inserted again by another path than
    /// the take-over's afterSave (here a take-over killed between its save and its entry; a backup import or sync
    /// alike) is recorded anew by the inspection and waits for new exports. Counter-proof: keep such entries (the old
    /// mark survives the re-insert and the pass releases on an export observed before it).
    @Test func anEntryWhoseTargetLeftTheArchiveIsDropped() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        let store = try f.stores.archive
        let archive = FallbackReleaseGate.Archive.cloudKit(storeIdentifier: store)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        Self.export(f, owner: f.record, store: store)
        #expect(await Self.release(try await f.inspect(), f, archive: archive).waitingForLaterLaunch == 1)

        let second = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL)
        try Self.deleteArchiveRows(uuid(1), in: f.primary)
        Self.export(f, owner: second, store: store)
        let gone = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: second).holding)
        #expect(await Self.release(gone, f, archive: archive).released == 0)
        #expect(await second.read(for: try f.stores).record?.entries[uuid(1).uuidString] == nil)
        var killed = FallbackArchive.Hooks()
        killed.inspectAfterRun = false
        killed.importer.afterSave = { step, _ in if case .document = step { throw POSIXError(.EINTR) } }
        #expect(await f.takeOver(gone, hooks: killed).imported == 1)
        let recorded = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: second).holding)
        #expect(recorded.states[uuid(1)] == .takenOver(recorded: true, kind: .present, target: uuid(1)))
        let report = await Self.release(recorded, f, archive: archive)
        #expect(report.released == 0 && report.waitingForExport == 1)
        #expect(try F.documents(f.fallback).count == 1)
    }

    // MARK: - N2 of the review of pklnx/dokumentum-legacy#438: one iCloud account

    /// Marked under account A, released under account B: nothing is released; the marks are cleared and the gate starts
    /// over, and two new exports under B, in this launch and a later one, release. Counter-proof: ignore the mark's
    /// account (the old mark releases under B at once).
    @Test func aMarkOfAnotherAccountStartsOver() async throws {
        let f = try F()
        let archive = try await Self.markedInLaunchOne(f, account: Self.accountA)
        #expect(try await Self.entry(f.record, f)?.firstExportAccount == Self.accountA)
        let (second, holding) = try await Self.nextLaunch(f)
        var report = await Self.release(holding, f, archive: archive, account: "ACCOUNT-B")
        #expect(report.released == 0 && report.restarted == 1 && report.waitingForExport == 1)
        let cleared = try await Self.entry(second, f)
        #expect(cleared?.firstExportLaunch == nil && cleared?.firstExportAccount == nil)
        #expect(try F.documents(f.fallback).count == 1)
        Self.export(f, owner: second, store: try f.stores.archive)
        report = await Self.release(holding, f, archive: archive, account: "ACCOUNT-B")
        #expect(report.released == 0 && report.waitingForLaterLaunch == 1)
        #expect(try await Self.entry(second, f)?.firstExportAccount == "ACCOUNT-B")
        let (_, later) = try await Self.nextLaunch(f)
        #expect(await Self.release(later, f, archive: archive, account: "ACCOUNT-B").released == 1)
        #expect(try F.documents(f.fallback).isEmpty)
    }

    /// No current account known (none yet, or not available): the pass releases and marks nothing and leaves the mark;
    /// once the account is known and the same, it releases. Counter-proof: take an unknown account for the mark's.
    @Test func anUnknownAccountWaits() async throws {
        let f = try F()
        let archive = try await Self.markedInLaunchOne(f, account: Self.accountA)
        let (second, holding) = try await Self.nextLaunch(f)
        let report = await Self.release(holding, f, archive: archive, account: nil)
        #expect(report.released == 0 && report.restarted == 0)
        #expect(try await Self.entry(second, f)?.firstExportAccount == Self.accountA)
        #expect(try F.documents(f.fallback).count == 1)
        #expect(await Self.release(holding, f, archive: archive, account: Self.accountA).released == 1)
    }

    /// A mark without an account (written before the amendment) is never released on: the gate starts over, and the
    /// document waits for new exports. Counter-proof: start over only when both accounts are known and differ.
    @Test func aMarkWithoutAnAccountStartsOver() async throws {
        let f = try F()
        let archive = try await Self.markedInLaunchOne(f, account: nil)
        let legacy = try await Self.entry(f.record, f)
        #expect(legacy?.firstExportLaunch != nil && legacy?.firstExportAccount == nil)
        let (second, holding) = try await Self.nextLaunch(f)
        let report = await Self.release(holding, f, archive: archive, account: Self.accountA)
        #expect(report.released == 0 && report.restarted == 1)
        #expect(try await Self.entry(second, f)?.firstExportLaunch == nil)
        #expect(try F.documents(f.fallback).count == 1)
    }

    // MARK: - B1 of the second review of pklnx/dokumentum-legacy#438: the entry is bound to the archive's rows

    /// A backup of the archive.
    static func backup(_ f: F) async throws -> URL {
        let backups = f.folder.appending(path: "backup")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        return try await ArchiveExporter(appVersion: "test", appBuild: "1").export(from: f.primary, into: backups)
            .folder
    }

    /// The archive's row deleted (the Trash emptied) and the backup imported again: the same `instanceID`, a new row.
    static func reimport(_ folder: URL, _ f: F) async throws {
        try deleteArchiveRows(uuid(1), in: f.primary)
        let importer = ArchiveImporter(container: f.primary, deviceID: "TEST")
        #expect(await importer.run(try await importer.check(folder)).imported == 1)
    }

    /// P1 of the second review: marked in launch 1; the target deleted and imported again from a backup with no pass
    /// in between; launch 2 observes one export. The pass binds the entry to the new row and starts the gate over, so
    /// nothing is released until two exports after it, in launch 2 and launch 3. Counter-proof: the entry is taken as
    /// bound to whatever rows the target has (the earlier rule of pklnx/dokumentum-legacy#438): the old mark releases after one export.
    @Test func aBackupImportOfTheTargetStartsTheGateOver() async throws {
        let f = try F()
        let archive = try await Self.markedInLaunchOne(f, account: Self.accountA)
        try await Self.reimport(try await Self.backup(f), f)
        let (second, holding) = try await Self.nextLaunch(f)
        #expect(holding.states[uuid(1)] == .takenOver(recorded: true, kind: .inserted, target: uuid(1)))
        var report = await Self.release(holding, f, archive: archive)
        #expect(report.released == 0 && report.restarted == 1 && report.waitingForExport == 1)
        #expect(try await Self.entry(second, f)?.firstExportLaunch == nil)
        #expect(try F.documents(f.fallback).count == 1)
        Self.export(f, owner: second, store: try f.stores.archive)
        report = await Self.release(holding, f, archive: archive)
        #expect(report.released == 0 && report.waitingForLaterLaunch == 1)
        let (_, later) = try await Self.nextLaunch(f)
        #expect(await Self.release(later, f, archive: archive).released == 1)
    }

    /// P1b of the second review: in launch 2 the export's start is observed, the target is deleted and imported again
    /// while it runs, and the export ends. No export started after the new row existed, so nothing is released.
    /// Counter-proof: the earlier rule of pklnx/dokumentum-legacy#438 (released 1, the fallback empty).
    @Test func aTargetInsertedAgainDuringARunningExportStartsTheGateOver() async throws {
        let f = try F()
        let archive = try await Self.markedInLaunchOne(f, account: Self.accountA)
        let folder = try await Self.backup(f)
        let second = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL)
        let holding = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: second).holding)
        #expect(await Self.release(holding, f, archive: archive).waitingForExport == 1)
        let identifier = UUID()
        let store = try f.stores.archive
        second.exports.observe(
            CloudSyncEvent(
                identifier: identifier, kind: .exporting, started: .now, ended: nil, succeeded: false,
                storeIdentifier: store))
        try await Self.reimport(folder, f)
        second.exports.observe(
            CloudSyncEvent(
                identifier: identifier, kind: .exporting, started: .now, ended: .now, succeeded: true,
                storeIdentifier: store))
        let report = await Self.release(holding, f, archive: archive)
        #expect(report.released == 0 && report.restarted == 1)
        #expect(try F.documents(f.fallback).count == 1)
    }

    /// P2 of the second review: launch 2 runs a pass, the target leaves the archive, and a take-over inserts it again
    /// but dies between its save and its entry (or its entry write fails): the old entry and mark stay in the file.
    /// Launch 3 observes one export; the pass binds the entry to the new row and releases nothing. Counter-proof:
    /// the earlier rule of pklnx/dokumentum-legacy#438 (released 1).
    @Test(arguments: ["killed", "write fails"])
    func aReTakeOverThatDiesBeforeItsEntryStartsTheGateOver(how: String) async throws {
        let f = try F()
        let archive = try await Self.markedInLaunchOne(f, account: Self.accountA)
        let failing = Mutex(false)
        var hooks = FallbackTakeoverRecordStore.Hooks()
        hooks.write = { data, url, options in
            if failing.withLock({ $0 }) { throw POSIXError(.ENOSPC) }
            try data.write(to: url, options: options)
        }
        let second = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL, hooks: hooks)
        let holding = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: second).holding)
        #expect(await Self.release(holding, f, archive: archive).waitingForExport == 1)
        try Self.deleteArchiveRows(uuid(1), in: f.primary)
        var run = FallbackArchive.Hooks()
        run.inspectAfterRun = false
        if how == "killed" {
            run.importer.afterSave = { step, _ in if case .document = step { throw POSIXError(.EINTR) } }
        } else {
            failing.withLock { $0 = true }
        }
        #expect(await f.takeOver(holding, hooks: run).imported == 1)
        let stale = try #require(
            await FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL).read(for: try f.stores).record)
        #expect(stale.entries[uuid(1).uuidString]?.firstExportLaunch != nil, "the old mark stayed in the file")

        let (third, later) = try await Self.nextLaunch(f)
        let report = await Self.release(later, f, archive: archive)
        #expect(report.released == 0 && report.restarted == 1 && report.waitingForExport == 1)
        #expect(try await Self.entry(third, f)?.firstExportLaunch == nil)
        #expect(try F.documents(f.fallback).count == 1)
    }

    /// An entry written before the binding (no `targetRows`), with a mark of an earlier launch under the current
    /// account, is never released on that mark: the pass binds it and starts its gate over. Counter-proof: the earlier
    /// rule of pklnx/dokumentum-legacy#438 (released 1).
    @Test func anEntryWithoutRowsStartsOver() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let stores = try f.stores
        var record = try #require(await f.record.read(for: stores).record)
        record.entries[uuid(1).uuidString]?.targetRows = nil
        record.entries[uuid(1).uuidString]?.firstExportLaunch = UUID()
        record.entries[uuid(1).uuidString]?.firstExportAccount = Self.accountA
        try ArchiveFormat.encoder().encode(record).write(to: f.record.url)
        let archive = FallbackReleaseGate.Archive.cloudKit(storeIdentifier: stores.archive)
        let (second, holding) = try await Self.nextLaunch(f)
        let report = await Self.release(holding, f, archive: archive)
        #expect(report.released == 0 && report.restarted == 1)
        let bound = try await Self.entry(second, f)
        #expect(bound?.firstExportLaunch == nil && bound?.targetRows?.count == 1)
        #expect(try F.documents(f.fallback).count == 1)
    }

    /// The row identities are the same for the same row in another container on the store file, and differ for a row
    /// deleted and inserted again with the same `instanceID`.
    @Test func theRowIdentitiesFollowTheRowNotTheInstance() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let first = try FallbackArchive.rowIdentities(of: uuid(1), in: f.primary)
        #expect(first.count == 1)
        let reopened = TestSupport.keepAlive(
            try ArchiveStore.open(
                ArchiveStore.configuration(for: .local, at: f.folder.appending(path: "Primary.store"))))
        #expect(try FallbackArchive.rowIdentities(of: uuid(1), in: reopened) == first)
        #expect(await f.record.read(for: try f.stores).record?.entries[uuid(1).uuidString]?.targetRows == first)
        try await Self.reimport(try await Self.backup(f), f)
        let again = try FallbackArchive.rowIdentities(of: uuid(1), in: f.primary)
        #expect(again.count == 1 && again != first)
    }

    /// D-N1 of the second delta review: the step compares the rows it reads with the entry's. A bound entry with an
    /// open gate; inside the step, before its reads, the target's row is deleted and a new row of the same `instanceID`
    /// inserted (a row replaced after the pass bound the entry): the document is kept. Counter-proof: drop the step's
    /// row check (the first row holds on the new row and the document is released).
    @Test func aRowReplacedInsideTheStepKeepsTheDocument() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let holding = try await f.inspect()
        #expect(try await Self.entry(f.record, f)?.targetRows?.count == 1)
        var hooks = FallbackArchive.ReleaseHooks()
        hooks.beforeDecision = { instance in
            try Self.deleteArchiveRows(instance, in: f.primary)
            let context = ModelContext(f.primary)
            context.autosaveEnabled = false
            let document = Document(id: uuid(1001), title: "Inserted again", createdAt: .now)
            document.instanceID = instance
            context.insert(document)
            try context.save()
        }
        let report = await Self.release(holding, f, hooks: hooks)
        #expect(report.released == 0 && report.kept == 1)
        #expect(try F.documents(f.fallback).count == 1)
    }

    // MARK: - D3 of the delta review of pklnx/dokumentum-legacy#438: an account change in one launch

    /// One launch sees account A, observes an export, then sees account B: the export observed before counts for
    /// nothing under B (`accountSeen` appends `accountChanged`). Counter-proof: drop that append (the export marks
    /// under B).
    @Test func anAccountChangeInOneLaunchDiscardsEarlierExports() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let archive = FallbackReleaseGate.Archive.cloudKit(storeIdentifier: try f.stores.archive)
        let second = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL)
        let holding = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: second).holding)
        #expect(await Self.release(holding, f, archive: archive, account: Self.accountA).waitingForExport == 1)
        Self.export(f, owner: second, store: try f.stores.archive)
        let report = await Self.release(holding, f, archive: archive, account: "ACCOUNT-B")
        #expect(report.waitingForExport == 1 && report.waitingForLaterLaunch == 0)
        #expect(try await Self.entry(second, f)?.firstExportLaunch == nil)
    }

    // MARK: - N1 of the review of pklnx/dokumentum-legacy#438: the step's own checks

    /// The step checks both files' store identifiers against the record's: a valid record naming other stores (the
    /// holding's identifiers too) releases nothing. Counter-proof: drop the step's identifier check.
    @Test func aRecordNamingOtherStoresReleasesNothing() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let holding = try await f.inspect()
        let others = FallbackTakeoverRecordStore.Stores(fallback: UUID().uuidString, archive: UUID().uuidString)
        let entries = try #require(await f.record.read(for: try f.stores).record?.entries)
        let record = FallbackTakeoverRecord(
            fallbackStore: others.fallback, archiveStore: others.archive, entries: entries)
        try ArchiveFormat.encoder().encode(record).write(to: f.record.url)
        let owner = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL)
        let other = FallbackArchive.Holding(
            fallbackURL: holding.fallbackURL, container: holding.container, record: owner, stores: others,
            recordStatus: .valid, picks: holding.picks, states: holding.states)
        let report = await Self.release(other, f)
        #expect(report.recordStatus == .valid)
        #expect(report.released == 0 && report.kept == 1)
        #expect(try F.documents(f.fallback).count == 1)
    }

    /// The step asks the gate again as it reads the entry: an entry written after the pass asked (here logged in the
    /// step's seam) waits for an export after it. Counter-proof: drop the step's gate check.
    @Test func anEntryWrittenAfterThePassAskedWaits() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        let store = try f.stores.archive
        let archive = FallbackReleaseGate.Archive.cloudKit(storeIdentifier: store)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        Self.export(f, owner: f.record, store: store)
        #expect(await Self.release(try await f.inspect(), f, archive: archive).waitingForLaterLaunch == 1)
        let next = FallbackTakeoverRecordStore(fallbackURL: f.fallbackURL)
        let later = try #require(
            await FallbackArchive.inspect(fallbackURL: f.fallbackURL, primary: f.primary, record: next).holding)
        Self.export(f, owner: next, store: store)
        var hooks = FallbackArchive.ReleaseHooks()
        hooks.beforeDecision = { instance in next.exports.entriesWritten([instance]) }
        let report = await Self.release(later, f, archive: archive, hooks: hooks)
        #expect(report.released == 0 && report.kept == 1)
        #expect(try F.documents(f.fallback).count == 1)
    }

    // MARK: - R3

    /// R3 (B1, N9). Take over; edit the fallback's document at t1; touch the archive's row through a real repair
    /// pass (`MergeApplier`'s re-point) with its `now` at t2 > t1; the gate is complete (a local archive) → not
    /// released, offered as changed. Counter-proof: rev 1's date rule (release when the fallback's `modifiedAt` is not
    /// after the archive row's).
    @Test func anEditedFallbackDocumentIsNeverReleasedAfterARepairTouchedTheArchiveRow() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        try F.edit(uuid(1), in: f.fallback) { document in
            let sender = Correspondent(name: "Sender")
            document.modelContext?.insert(sender)
            document.correspondent = sender
        }
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let t1 = Date(timeIntervalSince1970: 1_800_000_000)
        let t2 = t1.addingTimeInterval(3_600)
        try F.edit(uuid(1), in: f.fallback) {
            $0.title = "Edited in the fallback at t1"
            $0.modifiedAt = t1
        }
        // The repair re-points the archive's copy to another correspondent, stamped t2.
        let archive = ModelContext(f.primary)
        archive.autosaveEnabled = false
        let other = Correspondent(name: "Other")
        archive.insert(other)
        let instance = uuid(1)
        let document = try #require(
            DocumentCopies.pick(
                try archive.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instance }))))
        let from = try #require(document.correspondent?.instanceID)
        var records = RowRecords()
        _ = records.add(document)
        for record in try archive.fetch(FetchDescriptor<Correspondent>()) { _ = records.add(record) }
        _ = records.add(other)
        try MergeApplier.apply(
            .repoint(reference: .correspondent(document: uuid(1)), from: from, to: other.instanceID), to: records,
            now: t2)
        try archive.save()
        #expect(try #require(F.documents(f.primary).first).modifiedAt >= t2)

        let holding = try await f.inspect()
        #expect(holding.states[uuid(1)] == .changed)
        let report = await Self.release(holding, f)
        #expect(report.released == 0)
        #expect(try F.documents(f.fallback).count == 1)
        #expect(try await f.inspect().counts.changed == 1)
    }

    // MARK: - R4

    /// R4. Nothing is released without a valid record: missing, junk, or one for another archive store, even with the
    /// gate open (a local archive) and the content equal in both files. Counter-proof: fall back to the content compare
    /// for the release.
    @Test(arguments: ["missing", "junk", "foreign"])
    func nothingIsReleasedWithoutAValidRecord(record: String) async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let holding = try await f.inspect()
        let stores = try f.stores
        switch record {
        case "missing":
            try FileManager.default.removeItem(at: f.record.url)
        case "junk":
            try Data("junk".utf8).write(to: f.record.url)
        default:
            let foreign = FallbackTakeoverRecord(
                fallbackStore: stores.fallback, archiveStore: UUID().uuidString,
                entries: try #require(await f.record.read(for: stores).record?.entries))
            try ArchiveFormat.encoder().encode(foreign).write(to: f.record.url)
        }
        let bytes = try? Data(contentsOf: f.record.url)
        let report = await Self.release(holding, f)
        #expect(report.released == 0)
        #expect(report.recordStatus != .valid)
        #expect(try F.documents(f.fallback).count == 1)
        #expect((try? Data(contentsOf: f.record.url)) == bytes, "the release wrote the record")
    }

    /// The pass refuses a record owner of another fallback file (N5 of the review of pklnx/dokumentum-legacy#430), even with that file's
    /// valid record naming the same documents. Counter-proof: drop the owner's check.
    @Test func anOwnerOfAnotherFallbackReleasesNothing() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let holding = try await f.inspect()
        let other = FallbackTakeoverRecordStore(fallbackURL: f.folder.appending(path: "Other.store"))
        try await other.addEntries(
            try #require(await f.record.read(for: try f.stores).record?.entries), for: try f.stores)
        let foreign = FallbackArchive.Holding(
            fallbackURL: holding.fallbackURL, container: holding.container, record: other, stores: holding.stores,
            recordStatus: .valid, picks: holding.picks, states: holding.states)
        #expect(await Self.release(foreign, f).released == 0)
        #expect(try F.documents(f.fallback).count == 1)
        #expect(await Self.release(holding, f).released == 1)
    }

    // MARK: - R5

    /// R5 (N9). The archive's row is deleted inside the step, after the gate and before the decision (an account change
    /// purging it): the document is kept and reads as pending again. Counter-proof: decide from the inspection's state
    /// instead of reading the archive's row in the step.
    @Test func anArchiveRowGoneBetweenTheGateAndTheStepIsKept() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        #expect(await f.takeOver(try await f.inspect()).imported == 1)
        let holding = try await f.inspect()
        #expect(holding.states[uuid(1)] == .takenOver(recorded: true, kind: .inserted, target: uuid(1)))
        var hooks = FallbackArchive.ReleaseHooks()
        hooks.beforeDecision = { instance in try Self.deleteArchiveRows(instance, in: f.primary) }
        let report = await Self.release(holding, f, hooks: hooks)
        #expect(report.released == 0 && report.kept == 1)
        #expect(try F.documents(f.fallback).count == 1)
        #expect(try F.documents(f.primary).isEmpty)
        #expect(try await f.inspect().counts.pending == 1)
    }

    // MARK: - R6

    /// R6. A pending, a changed and an unrecorded pick are never released, nor a recorded one that changes in the
    /// fallback between the inspection and the step. Counter-proof: release every pick whose target the archive holds.
    @Test func aPendingChangedOrUnrecordedPickIsNeverReleased() async throws {
        let f = try F()
        for instance in 2...4 { try F.seed(instance, in: f.fallback) }
        #expect(await f.takeOver(try await f.inspect()).imported == 3)
        // The inspection's view: all three taken over and recorded. What follows happens after it.
        let holding = try await f.inspect()
        #expect(holding.counts.recorded == 3)
        // Pending: a document the archive never got.
        try F.seed(1, in: f.fallback)
        // Changed: edited in the fallback after its take-over.
        try F.edit(uuid(2), in: f.fallback) {
            $0.notes = "Edited after the take-over"
            $0.modifiedAt += 1
        }
        // Unrecorded: the archive holds equal content, but its entry is gone.
        try await f.record.removeEntry(uuid(3), for: try f.stores)
        let states = try FallbackArchive.classify(
            FallbackArchive.readPicks(f.fallback), primary: f.primary,
            record: await f.record.read(for: try f.stores).record)
        #expect(states[uuid(1)] == .pending && states[uuid(2)] == .changed)
        #expect(states[uuid(3)] == .takenOver(recorded: false, kind: .present, target: uuid(3)))
        // Recorded, then changed inside the step before its decision.
        var hooks = FallbackArchive.ReleaseHooks()
        hooks.beforeDecision = { instance in
            guard instance == uuid(4) else { return }
            try F.edit(uuid(4), in: f.fallback) {
                $0.title = "Edited between the inspection and the step"
                $0.modifiedAt += 1
            }
        }
        let report = await Self.release(holding, f, hooks: hooks)
        #expect(report.released == 0)
        #expect(Set(try F.documents(f.fallback).map(\.instanceID)) == [uuid(1), uuid(2), uuid(3), uuid(4)])
        #expect(try F.documents(f.primary).count == 3)
    }

    // MARK: - R8

    /// R8 (residual N7, and N3 of the review of pklnx/dokumentum-legacy#430). A taken-over document deleted in the archive before its release
    /// (the Trash emptied, the trash purge, an account change) is kept and offered again as pending; the other one is
    /// released. And the dedupe's loser of two copies that share an `id`: kept, and offered as **changed**, so a new
    /// take-over forks it under a new `id` (an extra copy, never a loss). Counter-proof: release on the record's
    /// fingerprint without the archive's row.
    @Test func aDocumentDeletedInTheArchiveBeforeTheReleaseIsOfferedAgain() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback, trash: true)
        try F.seed(2, in: f.fallback)
        #expect(await f.takeOver(try await f.inspect()).imported == 2)
        try Self.deleteArchiveRows(uuid(1), in: f.primary)
        let report = await Self.release(try await f.inspect(), f)
        #expect(report.released == 1)
        #expect(try F.documents(f.fallback).map(\.instanceID) == [uuid(1)])
        let again = try await f.inspect()
        #expect(again.states[uuid(1)] == .pending && again.counts.inTrash == 1)

        // Two copies of one id; the archive's dedupe keeps one.
        let g = try F()
        try F.seed(5, in: g.fallback)
        try F.seed(6, in: g.fallback)
        try F.edit(uuid(6), in: g.fallback) { $0.id = uuid(1005) }
        #expect(await g.takeOver(try await g.inspect()).imported == 2)
        try Self.deleteArchiveRows(uuid(6), in: g.primary)
        #expect(await Self.release(try await g.inspect(), g).released == 1)
        let loser = try await g.inspect()
        #expect(loser.states[uuid(6)] == .changed)
        #expect(await g.takeOver(loser).forked == 1)
        let rows = try F.documents(g.primary)
        #expect(rows.count == 2 && Set(rows.map(\.id)).count == 2, "the fork has a new id")
    }
}
