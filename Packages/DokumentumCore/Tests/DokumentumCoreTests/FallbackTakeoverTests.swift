import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

@Suite(.offThePool)
struct FallbackTakeoverTests {
    typealias F = FallbackFixtures

    @Test func fallbackDocumentsRemainReachableAfterThePrimaryRecovers() async throws {
        let f = try F()
        let (store, opened) = await MainActor.run {
            let fallback = ArchiveStore.makeContainer(
                for: .local, at: f.folder.appending(path: "Failed.store"), fallbackURL: f.fallbackURL,
                opener: { configuration in
                    guard FallbackArchive.sameFile(configuration.url, f.fallbackURL) else { throw POSIXError(.EIO) }
                    #expect(configuration.cloudKitContainerIdentifier == nil)
                    return f.fallback
                }
            ).requireOpened()
            return (fallback.store, fallback.container)
        }
        #expect(store == .localFallback)
        try F.seed(1, in: opened)
        try F.seed(2, in: opened, trash: true)
        try F.seed(9, in: f.primary, title: "Archive's own")
        let context = ModelContext(f.fallback)
        context.autosaveEnabled = false
        let fresh = Tag(name: "New")
        let same = Tag(name: "Same")
        context.insert(fresh)
        context.insert(same)
        let document = try #require(try context.fetch(FetchDescriptor<Document>()).first { $0.instanceID == uuid(1) })
        document.tags = [fresh, same]
        let filter = try #require(SavedViewCriteria(text: "", tokens: [.tag(same.instanceID)])).storedValue
        let view = SavedView(name: "Fallback view", filter: filter, sortOrder: 1024)
        context.insert(view)
        try context.save()
        let primaryContext = ModelContext(f.primary)
        let existing = Tag(name: "Same")
        existing.colorHex = "#123456"
        primaryContext.insert(existing)
        try primaryContext.save()
        let own = try #require(try FallbackArchive.readPick(uuid(9), in: f.primary))
        let before = try FallbackArchive.readPicks(f.fallback)
        let holding = try await f.inspect()
        #expect(holding.counts.pending == 2 && holding.counts.inTrash == 1)
        let committed = Mutex<[(ArchiveImporter.Step, [UUID])]>([])
        var hooks = FallbackArchive.Hooks()
        hooks.importer.afterSave = { step, inserted in committed.withLock { $0.append((step, inserted)) } }
        let result = await f.takeOver(holding, hooks: hooks)
        #expect(result.end == .finished)
        #expect(result.imported == 2 && result.inTrash == 1 && result.forked == 0)
        #expect(committed.withLock { $0.map(\.0) } == [.tags, .document(uuid(1)), .document(uuid(2)), .savedViews])
        #expect(committed.withLock { $0.map(\.1) } == [[], [uuid(1)], [uuid(2)], []])
        for pick in before {
            let copied = try #require(try FallbackArchive.readPick(pick.instanceID, in: f.primary))
            #expect(copied.fingerprint == pick.fingerprint)
        }
        #expect(try FallbackArchive.readPick(uuid(9), in: f.primary) == own)
        let copied = try #require(try F.documents(f.primary).first { $0.instanceID == uuid(1) })
        #expect(copied.file?.pdfData == document.file?.pdfData)
        #expect(copied.text?.extractedText == "Unique text 1")
        #expect(copied.notes == "Unique note 1")
        #expect(Set((copied.tags ?? []).map(\.instanceID)) == [fresh.instanceID, existing.instanceID])
        #expect((copied.tags ?? []).first { $0.instanceID == existing.instanceID }?.colorHex == "#123456")
        let views = try ModelContext(f.primary).fetch(FetchDescriptor<SavedView>())
        #expect(views.count == 1)
        #expect(views.first?.filter == SavedViewCriteria(text: "", tokens: [.tag(existing.instanceID)])?.storedValue)
        let after = try await f.inspect()
        #expect(after.counts.pending == 0 && after.counts.recorded == 2)
        let record = try #require(await f.record.read(for: try f.stores).record)
        #expect(record.entries.count == 2)
        for pick in before {
            #expect(
                record.entries[pick.instanceID.uuidString]
                    == .init(
                        fingerprint: pick.fingerprint, kind: .inserted, target: pick.instanceID,
                        targetRows: try FallbackArchive.rowIdentities(of: pick.instanceID, in: f.primary)))
        }
        #expect(try F.documents(f.fallback).count == 2)
    }

    @Test func aSecondTakeOverInsertsNothing() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        let first = await f.takeOver(try await f.inspect())
        #expect(first.imported == 1)
        try F.edit(uuid(1), in: f.fallback) { $0.title = "Edited fallback" }
        let fork = await f.takeOver(try await f.inspect())
        #expect(fork.forked == 1)
        let second = await f.takeOver(try await f.inspect())
        #expect(second.imported == 0 && second.forked == 0)
        #expect(try F.documents(f.primary).count == 2)
        #expect(try F.documents(f.fallback).count == 1)
    }

    @Test func aChangedDocumentIsForkedOnce() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        _ = await f.takeOver(try await f.inspect())
        let original = try #require(try FallbackArchive.readPick(uuid(1), in: f.primary))
        try F.edit(uuid(1), in: f.fallback) {
            $0.title = "First edit"
            $0.modifiedAt += 1
        }
        let changed = try await f.inspect()
        let identity = FallbackTakeoverPlan.forkIdentity(try #require(changed.picks.first))
        let first = await f.takeOver(changed)
        #expect(first.forked == 1)
        let fork = try #require(try F.documents(f.primary).first { $0.instanceID == identity.documentInstanceID })
        #expect(fork.id == identity.documentID)
        #expect(fork.file?.id == identity.fileID && fork.file?.instanceID == identity.fileInstanceID)
        #expect(fork.text?.id == identity.textID && fork.text?.instanceID == identity.textInstanceID)
        #expect(try FallbackArchive.readPick(uuid(1), in: f.primary) == original)
        #expect(try await f.inspect().counts.changed == 0)
        #expect(await f.takeOver(try await f.inspect()).forked == 0)
        try F.edit(uuid(1), in: f.fallback) {
            $0.title = "Second edit"
            $0.modifiedAt += 1
        }
        #expect(await f.takeOver(try await f.inspect()).forked == 1)
        #expect(try F.documents(f.primary).count == 3)
    }

    @Test func aKillHalfwayLeavesWholeDocumentsAndContinues() async throws {
        let f = try F()
        for id in 1...3 { try F.seed(id, in: f.fallback) }
        // Two members of one id must commit together.
        try F.edit(uuid(2), in: f.fallback) { $0.id = uuid(1001) }
        var hooks = FallbackArchive.Hooks()
        hooks.inspectAfterRun = false
        hooks.importer.afterSave = { step, inserted in
            if case .document = step {
                #expect(inserted.count == 2)
                throw POSIXError(.EINTR)
            }
        }
        let first = await f.takeOver(try await f.inspect(), hooks: hooks)
        guard case .failed = first.end else {
            Issue.record("Kill did not stop the run")
            return
        }
        #expect(first.imported == 2)
        let rows = try F.documents(f.primary)
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.file?.pdfData != nil && $0.text?.extractedText.isEmpty == false })
        #expect(try F.documents(f.fallback).count == 3)
        let continued = await f.takeOver(try await f.inspect())
        #expect(continued.end == .finished && continued.imported == 1)
        #expect(try F.documents(f.primary).count == 3)
    }

    /// Review B1 of pklnx/dokumentum-legacy#433: a second run after a partial one counts only the documents it takes over. Three documents, a
    /// first run that fails after its second document; the next inspection offers 1, and the second run's progress has
    /// the total 1 throughout and ends at 1 of 1, as its result says. The first run's total is its offer, 3.
    /// Counter-proof: hand the importer's progress through unchanged (the folder's 3 documents) → total 3.
    @Test func theProgressCountsTheOfferedDocumentsOnly() async throws {
        let f = try F()
        for id in 1...3 { try F.seed(id, in: f.fallback) }
        let saves = Mutex(0)
        var failing = FallbackArchive.Hooks()
        failing.importer.afterSave = { step, _ in
            guard case .document = step else { return }
            if saves.withLock({ count in
                count += 1
                return count
            }) == 2 {
                throw POSIXError(.EIO)
            }
        }
        let firstProgress = Mutex<[ArchiveImportProgress]>([])
        let first = await FallbackArchive.takeOver(
            try await f.inspect(), into: f.primary, deviceID: "TEST", gate: { .open },
            progress: { value in firstProgress.withLock { $0.append(value) } }, hooks: failing)
        guard case .failed = first.end else {
            Issue.record("the first run did not fail: \(first.end)")
            return
        }
        #expect(first.imported == 2)
        #expect(firstProgress.withLock { $0 }.allSatisfy { $0.total == 3 })

        let holding = try await f.inspect()
        #expect(holding.counts.offered == 1)
        let progress = Mutex<[ArchiveImportProgress]>([])
        let second = await FallbackArchive.takeOver(
            holding, into: f.primary, deviceID: "TEST", gate: { .open },
            progress: { value in progress.withLock { $0.append(value) } })
        let shown = progress.withLock { $0 }
        #expect(second.end == .finished && second.imported == 1)
        #expect(!shown.isEmpty && shown.allSatisfy { $0.total == 1 }, "\(shown)")
        #expect(shown.last == ArchiveImportProgress(done: 1, total: 1), "\(shown)")
        #expect(shown.map(\.done) == shown.map(\.done).sorted(), "the progress went back: \(shown)")
    }

    @Test func aKillBeforeTheRecordEntryIsRecordedByTheNextInspection() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        var hooks = FallbackArchive.Hooks()
        hooks.inspectAfterRun = false
        hooks.importer.afterSave = { step, _ in if case .document = step { throw POSIXError(.EINTR) } }
        let first = await f.takeOver(try await f.inspect(), hooks: hooks)
        #expect(first.imported == 1)
        #expect(await f.record.read(for: try f.stores).record == nil)
        let recovered = try await f.inspect()
        #expect(recovered.counts.offered == 0 && recovered.counts.recorded == 1)
        #expect(await f.record.read(for: try f.stores).record?.entries[uuid(1).uuidString]?.kind == .present)
    }

    @Test(arguments: [false, true])
    func aMemberSkippedBecauseACopyArrivedGetsNoEntry(byID: Bool) async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        try F.seed(2, in: f.fallback)
        let holding = try await f.inspect()
        let saved = Mutex<[UUID]>([])
        var hooks = FallbackArchive.Hooks()
        hooks.importer.beforeDocument = { instance in
            guard instance == uuid(1) else { return }
            try F.seed(1, in: f.primary, title: "Sync's other content")
            if byID { try F.edit(uuid(1), in: f.primary) { $0.instanceID = uuid(99) } }
        }
        hooks.importer.afterSave = { _, inserted in saved.withLock { $0 += inserted } }
        let report = await f.takeOver(holding, hooks: hooks)
        #expect(report.imported == 1)
        #expect(saved.withLock { $0 } == [uuid(2)])
        #expect(await f.record.read(for: try f.stores).record?.entries[uuid(1).uuidString] == nil)
        #expect(try await f.inspect().states[uuid(1)] == .changed)
    }

    @Test(arguments: ["finished", "failed", "cancelled", "blocked"])
    func theTemporaryFolderIsGoneOnEveryEnd(end: String) async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        let holding = try await f.inspect()
        let created = Mutex<URL?>(nil)
        let reads = Mutex(0)
        var hooks = FallbackArchive.Hooks()
        hooks.temporaryParent = f.folder
        let leftover = f.folder.appending(path: "DokumentumTakeover-\(try f.stores.fallback)")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: false)
        try Data("left by the killed run".utf8).write(to: leftover.appending(path: "old"))
        hooks.temporaryCreated = { url in
            created.withLock { $0 = url }
            #expect(!FileManager.default.fileExists(atPath: url.appending(path: "old").path))
            if end == "failed" { throw POSIXError(.EIO) }
            if end == "cancelled" { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let configured = hooks
        let task = Task {
            await FallbackArchive.takeOver(
                holding, into: f.primary, deviceID: "TEST",
                gate: {
                    let call = reads.withLock { value in
                        value += 1
                        return value
                    }
                    return end == "blocked" && call == 2 ? .blocked : .open
                }, hooks: configured)
        }
        await TestSupport.waitForEnd(of: task)
        let report = await task.value
        let url = try #require(created.withLock { $0 })
        #expect(!FileManager.default.fileExists(atPath: url.path))
        switch end {
        case "finished": #expect(report.end == .finished)
        case "cancelled": #expect(report.end == .cancelled)
        case "blocked": #expect(report.end == .blocked)
        default:
            guard case .failed = report.end else {
                Issue.record("Expected failure")
                return
            }
        }
    }

    @Test func aBlockedGateWritesNothing() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        let holding = try await f.inspect()
        let created = Mutex(false)
        var hooks = FallbackArchive.Hooks()
        hooks.temporaryCreated = { _ in created.withLock { $0 = true } }
        let report = await FallbackArchive.takeOver(
            holding, into: f.primary, deviceID: "TEST", gate: { .blocked }, hooks: hooks)
        #expect(report.end == .blocked)
        #expect(try F.documents(f.primary).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.record.url.path))
        #expect(!created.withLock { $0 })
    }

    @Test func aFailedRecordWriteStopsBeforeTheNextGroup() async throws {
        var recordHooks = FallbackTakeoverRecordStore.Hooks()
        recordHooks.write = { _, _, _ in throw POSIXError(.EIO) }
        let f = try F(recordHooks: recordHooks)
        for id in 1...3 { try F.seed(id, in: f.fallback) }
        let report = await f.takeOver(try await f.inspect())
        guard case .failed = report.end else {
            Issue.record("Record failure did not stop take-over")
            return
        }
        #expect(report.imported == 1)
        #expect(try F.documents(f.primary).count == 1)
        #expect(try F.documents(f.fallback).count == 3)
        #expect(!FileManager.default.fileExists(atPath: f.record.url.path))
    }

    @Test func aSourceEditedDuringTakeOverGetsNoEntry() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        let holding = try await f.inspect()
        var hooks = FallbackArchive.Hooks()
        hooks.importer.afterSave = { step, _ in
            if case .document = step {
                try F.edit(uuid(1), in: f.fallback) { $0.notes = "Written during the take-over" }
            }
        }
        let report = await f.takeOver(holding, hooks: hooks)
        #expect(report.end == .finished && report.imported == 1)
        #expect(await f.record.read(for: try f.stores).record?.entries[uuid(1).uuidString] == nil)
        #expect(try await f.inspect().states[uuid(1)] == .changed)
        #expect(try F.documents(f.primary).first?.notes == "Unique note 1")
        #expect(try F.documents(f.fallback).first?.notes == "Written during the take-over")
    }
}
