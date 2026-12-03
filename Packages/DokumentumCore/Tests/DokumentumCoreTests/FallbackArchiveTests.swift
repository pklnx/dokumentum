import CoreData
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

@Suite(.offThePool)
struct FallbackArchiveTests {
    typealias F = FallbackFixtures

    @Test func aFallbackWrittenBeforeThisChangeIsOffered() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        #expect(!FileManager.default.fileExists(atPath: f.record.url.path))
        let holding = try await f.inspect()
        #expect(holding.counts.pending == 1)
        #expect(holding.recordStatus == .missing)
    }

    @Test func noFallbackFileCreatesNothing() async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let url = folder.appending(path: "Absent/Dokumentum-local.store")
        let primary = try TestSupport.makeContainerOnDisk()
        let record = FallbackArchive.makeRecordStore(fallbackURL: url)
        let calls = Mutex(0)
        let inspection = await FallbackArchive.inspect(
            fallbackURL: url, primary: primary, record: record,
            opener: { _ in
                calls.withLock { $0 += 1 }
                return try TestSupport.makeContainer()
            })
        guard case .none = inspection else {
            Issue.record("Absent fallback was not none")
            return
        }
        #expect(calls.withLock { $0 } == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func aRefusedFallbackIsLeftAlone() async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let url = folder.appending(path: "Dokumentum-local.store")
        let bytes = Data("not a store".utf8)
        try bytes.write(to: url)
        let primary = try TestSupport.makeContainerOnDisk()
        for verdict in [StoreCompatibility.Verdict.tooNew, .incompatible, .unreadable(code: "EIO")] {
            let calls = Mutex(0)
            let inspection = await FallbackArchive.inspect(
                fallbackURL: url, primary: primary,
                record: FallbackArchive.makeRecordStore(fallbackURL: url), check: { _ in verdict },
                opener: { _ in
                    calls.withLock { $0 += 1 }
                    return try TestSupport.makeContainer()
                })
            guard case .unavailable = inspection else {
                Issue.record("Refusal was ignored")
                continue
            }
            #expect(calls.withLock { $0 } == 0)
            #expect(try Data(contentsOf: url) == bytes)
        }
        let failedCheck = await FallbackArchive.inspect(
            fallbackURL: url, primary: primary,
            record: FallbackArchive.makeRecordStore(fallbackURL: url), check: { _ in throw POSIXError(.EIO) })
        guard case .unavailable = failedCheck else {
            Issue.record("Throwing check was ignored")
            return
        }
        let failedOpen = await FallbackArchive.inspect(
            fallbackURL: url, primary: primary,
            record: FallbackArchive.makeRecordStore(fallbackURL: url), check: { _ in .compatible(isCurrent: true) },
            opener: { _ in throw POSIXError(.EIO) })
        guard case .unavailable = failedOpen else {
            Issue.record("Throwing open was ignored")
            return
        }
    }

    @Test @MainActor func anOlderCompatibleFallbackIsMigratedAndCounted() async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let url = folder.appending(path: "Dokumentum-local.store")
        let model = try #require(NSManagedObjectModel.makeManagedObjectModel(for: DokumentumSchemaV1.models))
        let old = try StoreDowngradeGuardTests.write(model: model, at: url)
        try old.close()
        #expect(try StoreCompatibility.check(at: url) == .compatible(isCurrent: false))
        let result = await FallbackArchive.inspect(
            fallbackURL: url, primary: try TestSupport.makeContainerOnDisk(),
            record: FallbackArchive.makeRecordStore(fallbackURL: url),
            opener: { TestSupport.keepAlive(try ArchiveStore.open($0)) })
        #expect(result.holding?.counts.pending == 1)
        #expect(try StoreCompatibility.check(at: url) == .compatible(isCurrent: true))
    }

    @Test func inspectionSavesNothing() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        let before = try ArchiveImportFixtures.rows(f.fallback)
        let saves = Mutex(0)
        let token = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) {
            note in
            guard let context = note.object as? ModelContext,
                context.container.configurations.contains(where: { FallbackArchive.sameFile($0.url, f.fallbackURL) })
            else { return }
            saves.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        _ = try await f.inspect()
        #expect(saves.withLock { $0 } == 0)
        #expect(try ArchiveImportFixtures.rows(f.fallback) == before)
    }

    @Test @MainActor func theLaunchResultNamesTheLaunchesFallback() async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let url = folder.appending(path: "Primary.store")
        let fallback = folder.appending(path: "Dokumentum-local.store")
        let container = try TestSupport.makeContainer()
        for choice in [StoreChoice.local, .cloudKit, .inMemory(seed: false)] {
            let result = ArchiveStore.launchResult(
                from: .opened(.init(container: container, store: .local)),
                requested: choice, url: url, fallbackURL: fallback)
            #expect(result.fallbackURL == (choice.isOnDisk ? fallback : nil))
        }
        let refused = ArchiveStore.launchResult(
            from: .refused(StoreRefused(.tooNew), at: .primary),
            requested: .local, url: url, fallbackURL: fallback)
        #expect(refused.fallbackURL == nil)
        let primary = try TestSupport.makeContainerOnDisk(at: url)
        let alias = folder.appending(path: "Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        for same in [url, alias.appending(path: "Primary.store")] {
            let inspection = await FallbackArchive.inspect(
                fallbackURL: same, primary: primary, record: FallbackArchive.makeRecordStore(fallbackURL: same),
                opener: { _ in
                    Issue.record("The primary was opened as a fallback")
                    return primary
                })
            guard case .none = inspection else {
                Issue.record("The primary was inspected as a fallback")
                continue
            }
        }
    }

    @Test func anUnreadableRecordIsLeftAloneAndReleasesNothing() async throws {
        for injected in [false, true] {
            var hooks = FallbackTakeoverRecordStore.Hooks()
            if injected { hooks.read = { _ in throw POSIXError(.EIO) } }
            let f = try F(recordHooks: hooks)
            try F.seed(1, in: f.fallback)
            let bytes = Data("protected evidence".utf8)
            try bytes.write(to: f.record.url)
            if !injected {
                try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: f.record.url.path)
            }
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.record.url.path)
            }
            let holding = try await f.inspect()
            guard case .unavailable = holding.recordStatus else {
                Issue.record("Unreadable record was replaceable")
                continue
            }
            #expect(holding.counts.recorded == 0)
            let report = await f.takeOver(holding)
            guard case .failed = report.end else {
                Issue.record("Unavailable record allowed take-over")
                continue
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.record.url.path)
            #expect(try Data(contentsOf: f.record.url) == bytes)
            #expect(try F.documents(f.primary).isEmpty)
        }
    }

    @Test func aDamagedRecordIsReplacedByTheInspection() async throws {
        let f = try F()
        try F.seed(1, in: f.fallback)
        try F.seed(2, in: f.fallback)
        try F.seed(3, in: f.fallback)
        let folder = try await ArchiveImportFixtures.archive(of: f.fallback)
        _ = try await ArchiveImportFixtures.importing(folder, into: f.primary)
        try F.edit(uuid(2), in: f.primary) { $0.title = "Changed archive" }
        // Row 2: a fork of current content, with no original row required.
        let source = try #require(try FallbackArchive.readPick(uuid(3), in: f.fallback))
        let fork = FallbackTakeoverPlan.forkIdentity(source)
        try F.edit(uuid(3), in: f.primary) {
            $0.id = fork.documentID
            $0.instanceID = fork.documentInstanceID
        }
        try Data("junk".utf8).write(to: f.record.url)
        let holding = try await f.inspect()
        #expect(holding.recordStatus == .valid)
        #expect(holding.counts.recorded == 2 && holding.counts.changed == 1)
        let snapshot = await f.record.read(for: try f.stores)
        #expect(snapshot.record?.entries.count == 2)
        #expect(snapshot.record?.entries[uuid(1).uuidString]?.kind == .present)
        #expect(snapshot.record?.entries[uuid(1).uuidString]?.target == uuid(1))
        #expect(snapshot.record?.entries[uuid(3).uuidString]?.kind == .forked)
        #expect(snapshot.record?.entries[uuid(3).uuidString]?.target == fork.documentInstanceID)
    }

    @Test func theFingerprintIgnoresAssignedBlobs() throws {
        let f = try F()
        let context = ModelContext(f.fallback)
        context.autosaveEnabled = false
        let first = Document(id: uuid(100), title: "No link", createdAt: at(1))
        first.instanceID = uuid(1)
        let sibling = Document(id: uuid(100), title: "Sibling", createdAt: at(2))
        sibling.instanceID = uuid(2)
        context.insert(first)
        context.insert(sibling)
        for index in 1...2 {
            let file = DocumentFile(documentID: first.id, pdfData: Data("PDF \(index)".utf8), createdAt: at(index))
            file.instanceID = uuid(10 + index)
            context.insert(file)
        }
        try context.save()
        let before = try #require(try FallbackArchive.readPick(first.instanceID, in: f.fallback))
        // Simulate an assignment change without deleting a row: the sibling now sorts before this pick.
        sibling.createdAt = at(0)
        try context.save()
        let after = try #require(try FallbackArchive.readPick(first.instanceID, in: f.fallback))
        #expect(before.fingerprint == after.fingerprint)
        #expect(try ArchiveExporter.plan(in: f.fallback).assigned[first.instanceID]?[.file] == uuid(12))
    }
}
