import CoreData
import CryptoKit
import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

/// The downgrade guard (pklnx/dokumentum-legacy#54, item 1): a store that a newer build wrote, that matches no known model or that
/// cannot be read is refused and left untouched: no migration, no empty store, no fallback store. Every test that
/// calls `check` turns the SQL log on first (pklnx/dokumentum-legacy#275). Temporary folders only; a CloudKit configuration is never
/// opened (the spy openers open in-memory containers only).
@MainActor
struct StoreDowngradeGuardTests {
    // MARK: Future stores

    /// A store written by a build with a newer model, made with Core Data from a copy of the current model.
    enum Future: CaseIterable, CustomStringConvertible {
        /// (a) an optional attribute on `Document`, the default version identifier.
        case attribute
        /// (b) a whole extra entity, version identifier 99.0.0.
        case entityWithNewIdentifier
        /// (c) the attribute, version identifier 99.0.0.
        case attributeWithNewIdentifier
        /// (d) the extra entity, the default version identifier.
        case entity
        /// (e) the attribute, with the current version's own identifier: changed, but not newer.
        case attributeWithCurrentIdentifier

        var expected: StoreRefused.Reason {
            switch self {
            case .attribute, .entity, .attributeWithCurrentIdentifier: .incompatible
            case .entityWithNewIdentifier, .attributeWithNewIdentifier: .tooNew
            }
        }

        var description: String {
            switch self {
            case .attribute: "(a) attribute"
            case .entityWithNewIdentifier: "(b) entity, 99.0.0"
            case .attributeWithNewIdentifier: "(c) attribute, 99.0.0"
            case .entity: "(d) entity"
            case .attributeWithCurrentIdentifier: "(e) attribute, current identifier"
            }
        }

        func model() throws -> NSManagedObjectModel {
            let base = try #require(
                NSManagedObjectModel.makeManagedObjectModel(for: DokumentumMigrationPlan.current.models))
            let model = try #require(base.copy() as? NSManagedObjectModel)
            let attribute = NSAttributeDescription()
            attribute.name = "futureNote"
            attribute.attributeType = .stringAttributeType
            attribute.isOptional = true
            switch self {
            case .attribute, .attributeWithNewIdentifier, .attributeWithCurrentIdentifier:
                let document = try #require(model.entitiesByName["Document"])
                document.properties += [attribute]
            case .entity, .entityWithNewIdentifier:
                let entity = NSEntityDescription()
                entity.name = "FutureEntity"
                entity.properties = [attribute]
                model.entities += [entity]
            }
            switch self {
            case .entityWithNewIdentifier, .attributeWithNewIdentifier: model.versionIdentifiers = ["99.0.0"]
            case .attributeWithCurrentIdentifier:
                let current = DokumentumMigrationPlan.current.versionIdentifier
                model.versionIdentifiers = ["\(current.major).\(current.minor).\(current.patch)"]
            case .attribute, .entity: break
            }
            return model
        }
    }

    /// A store being written with `model`. `coordinator` stays alive until `close()`, so a copy made before holds a
    /// live `-wal`; `close()` checkpoints it.
    struct WrittenStore {
        let url: URL
        let coordinator: NSPersistentStoreCoordinator
        let store: NSPersistentStore

        func close() throws { try coordinator.remove(store) }
    }

    /// Writes one document with `model` into a new store file at `url` and keeps the store open.
    static func write(model: NSManagedObjectModel, at url: URL) throws -> WrittenStore {
        SQLLog.enable()
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try TestSupport.addTestStore(to: coordinator, at: url)
        let context = NSManagedObjectContext(.privateQueue)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            let document = NSEntityDescription.insertNewObject(forEntityName: "Document", into: context)
            document.setValue(UUID(), forKey: "id")
            document.setValue(UUID(), forKey: "instanceID")
            document.setValue("Reisepass", forKey: "title")
            try context.save()
        }
        return WrittenStore(url: url, coordinator: coordinator, store: store)
    }

    /// The store of `future` in a new folder: checkpointed (the writer is closed), or with a live `-wal`: a copy of
    /// the store and its `-wal` made while the writer is alive. Nothing is lost by the copy: the folder's files are
    /// the whole state.
    static func futureStore(_ future: Future, liveWAL: Bool) throws -> URL {
        SQLLog.enable()
        let source = try TestSupport.makeTemporaryDirectory().appending(path: "Source.store")
        let written = try write(model: future.model(), at: source)
        defer { try? written.close() }
        guard liveWAL else {
            try written.close()
            return source
        }
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "Live.store")
        try FileManager.default.copyItem(at: source, to: url)
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: source.path + "-wal"), to: URL(fileURLWithPath: url.path + "-wal"))
        // The variant is only a live `-wal` if the `-wal` holds data.
        #expect(try size(of: URL(fileURLWithPath: url.path + "-wal")) > 0)
        return url
    }

    nonisolated static func size(of url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
    }

    /// The SHA-256 of the file at `path`, or "missing".
    nonisolated static func hash(of path: String) -> String {
        guard let data = FileManager.default.contents(atPath: path) else { return "missing" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// What a refused open must leave alone: the store and its `-wal`, the entity hashes and the store's UUID.
    struct Fingerprint: Equatable {
        let store: String
        let wal: String
        let entityHashes: [String: Data]
        let storeUUID: String?

        init(_ url: URL) throws {
            store = StoreDowngradeGuardTests.hash(of: url.path)
            wal = StoreDowngradeGuardTests.hash(of: url.path + "-wal")
            let metadata = try StoreCompatibility.readStoreMetadata(at: url)
            entityHashes = try #require(metadata[NSStoreModelVersionHashesKey] as? [String: Data])
            storeUUID = metadata[NSStoreUUIDKey] as? String
        }
    }

    /// Opens a new in-memory container for a spy to hand back where the code under test must not have called it.
    nonisolated static func inMemoryContainer() throws -> ModelContainer {
        SQLLog.enable()
        return try TestSupport.keepAlive(ArchiveStore.open(ArchiveStore.configuration(for: .inMemory(seed: false))))
    }

    /// An opener that records its calls and returns an in-memory container, so a mutation that lets a call
    /// through fails an assertion instead of ending in `fatalError`. `script` makes call `index` throw.
    final class OpenerSpy {
        private(set) var calls: [ModelConfiguration] = []
        let script: (_ index: Int, _ configuration: ModelConfiguration) -> (any Error)?

        init(script: @escaping (Int, ModelConfiguration) -> (any Error)? = { _, _ in nil }) {
            self.script = script
        }

        func open(_ configuration: ModelConfiguration) throws -> ModelContainer {
            calls.append(configuration)
            if let error = script(calls.count - 1, configuration) { throw error }
            return try StoreDowngradeGuardTests.inMemoryContainer()
        }
    }

    // MARK: Test 1: open

    @Test(arguments: Future.allCases, [false, true])
    func aNewerStoreIsRefusedAndLeftUntouched(future: Future, liveWAL: Bool) throws {
        let url = try Self.futureStore(future, liveWAL: liveWAL)
        let before = try Fingerprint(url)
        #expect(try StoreCompatibility.check(at: url) == (future.expected == .tooNew ? .tooNew : .incompatible))
        do {
            _ = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
            Issue.record("the store was opened")
        } catch let refused as StoreRefused {
            #expect(refused.reason == future.expected)
        } catch {
            Issue.record("expected StoreRefused, got \(Log.code(of: error))")
        }
        #expect(try Fingerprint(url) == before)
    }

    // MARK: Tests 2 to 4: makeContainer

    @Test(arguments: [StoreChoice.cloudKit, .local], [Future.entityWithNewIdentifier, .attribute])
    func aRefusedLaunchDoesNotFallBack(choice: StoreChoice, future: Future) throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let url = folder.appending(path: "Archive.store")
        let fallback = folder.appending(path: "Archive-local.store")
        let written = try Self.write(model: future.model(), at: url)
        try written.close()
        let before = try Fingerprint(url)
        let spy = OpenerSpy()
        let result = ArchiveStore.makeContainer(
            for: choice, at: url, fallbackURL: fallback, opener: { try spy.open($0) })
        #expect(result.refusal == StoreRefused(future.expected))
        #expect(result.refusedFile == .primary)
        #expect(result.opened == nil)
        #expect(spy.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fallback.path))
        #expect(try Fingerprint(url) == before)
    }

    @Test func aNewerFallbackStoreIsRefused() throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        // A missing store in a real folder (`absent`), which the spy fails by URL: the first store cannot be opened.
        // (A file as the parent no longer gets this far: the primary check refuses it, pklnx/dokumentum-legacy#352.)
        let url = folder.appending(path: "Archive.store")
        let fallback = folder.appending(path: "Fallback.store")
        let written = try Self.write(model: Future.entityWithNewIdentifier.model(), at: fallback)
        try written.close()
        let before = try Fingerprint(fallback)
        // The first store fails like an unopenable one; any call at the fallback would succeed, so it shows.
        let spy = OpenerSpy(script: { _, configuration in
            configuration.url == url ? CocoaError(.fileWriteUnknown) : nil
        })
        let result = ArchiveStore.makeContainer(
            for: .local, at: url, fallbackURL: fallback, opener: { try spy.open($0) })
        #expect(result.refusal == StoreRefused(.tooNew))
        #expect(result.refusedFile == .fallback)
        #expect(spy.calls.map(\.url) == [url])
        #expect(try Fingerprint(fallback) == before)
    }

    /// A `StoreRefused` from the opener (for example from `open`, if the file changed between the check and the
    /// open) is a refusal at each of the three steps, and no later step runs. The later steps would succeed. It names
    /// the file of its step: the CloudKit and the local step the archive's, the fallback step the second fallback's
    /// (T2, `makeContainerNamesTheRefusedFile`).
    @Test func makeContainerNamesTheRefusedFile() throws {
        let refusal = StoreRefused(.tooNew)
        let unopenable = CocoaError(.fileWriteUnknown)
        let scenarios: [(String, StoreChoice, [any Error], Int, StoreFile)] = [
            ("first step", .cloudKit, [refusal], 1, .primary),
            ("local step", .cloudKit, [unopenable, refusal], 2, .primary),
            ("fallback step", .local, [unopenable, refusal], 2, .fallback),
        ]
        for (name, choice, errors, expectedCalls, expectedFile) in scenarios {
            let folder = try TestSupport.makeTemporaryDirectory()
            let spy = OpenerSpy(script: { index, _ in index < errors.count ? errors[index] : nil })
            let result = ArchiveStore.makeContainer(
                for: choice, at: folder.appending(path: "A.store"), fallbackURL: folder.appending(path: "B.store"),
                opener: { try spy.open($0) })
            #expect(result.refusal == refusal, "\(name)")
            #expect(result.refusedFile == expectedFile, "\(name)")
            #expect(spy.calls.count == expectedCalls, "\(name): \(spy.calls.count) calls")
        }
    }

    // MARK: Test 5: check edge cases

    private func storeFolder() throws -> URL {
        SQLLog.enable()
        return try TestSupport.makeTemporaryDirectory()
    }

    /// ENOENT under a folder that exists is a first launch: a missing file in a real folder, a missing folder two
    /// levels deep, a missing file under a valid folder link, and a 0-byte file (pklnx/dokumentum-legacy#352).
    @Test func aMissingStoreIsAbsent() throws {
        let folder = try storeFolder()
        #expect(try StoreCompatibility.check(at: folder.appending(path: "Missing.store")) == .absent)
        #expect(try StoreCompatibility.check(at: folder.appending(path: "A/B/Missing.store")) == .absent)
        let real = folder.appending(path: "Real", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = folder.appending(path: "Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(try StoreCompatibility.check(at: link.appending(path: "Missing.store")) == .absent)
        #expect(try StoreCompatibility.check(at: link.appending(path: "Deeper/Missing.store")) == .absent)
        let empty = folder.appending(path: "Empty.store")
        try Data().write(to: empty)
        #expect(try StoreCompatibility.check(at: empty) == .absent)
    }

    @Test func junkBytesAreUnreadable() throws {
        let folder = try storeFolder()
        let junk = folder.appending(path: "Junk.store")
        try Data("this is not a database, but it is not empty either".utf8).write(to: junk)
        guard case .unreadable = try StoreCompatibility.check(at: junk) else {
            Issue.record("junk was not unreadable")
            return
        }
    }

    @Test func aDirectoryAtTheStorePathIsUnreadable() throws {
        let folder = try storeFolder()
        let directory = folder.appending(path: "Dir.store", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(try StoreCompatibility.check(at: directory) == .unreadable(code: StoreCompatibility.notAFile))
    }

    /// An existing store that the process may not read answers 260 on the metadata read, like a missing file.
    /// It must never count as a first launch (review B1 of pklnx/dokumentum-legacy#54).
    @Test(.enabled(if: getuid() != 0))
    func anUnreadableStoreIsNeverAbsent() throws {
        let folder = try storeFolder()
        let url = folder.appending(path: "Archive.store")
        try Self.write(model: Future.attribute.model(), at: url).close()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        guard case .unreadable = try StoreCompatibility.check(at: url) else {
            Issue.record("a store with mode 000 was not unreadable")
            return
        }
    }

    /// Every stat error but ENOENT is `unreadable`, with the exact code: a folder that cannot be searched (13), a
    /// parent that is a file (20), a link loop (62), a name that is too long (63). None of them is a first launch
    /// (pklnx/dokumentum-legacy#352). Only the EACCES row needs a user other than root.
    @Test func aStatErrorIsUnreadable() throws {
        let folder = try storeFolder()
        if getuid() != 0 {
            let inner = folder.appending(path: "Inner", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            let url = inner.appending(path: "Archive.store")
            try Self.write(model: Future.attribute.model(), at: url).close()
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: inner.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inner.path) }
            #expect(try StoreCompatibility.check(at: url) == .unreadable(code: "NSPOSIXErrorDomain 13"))
        }

        let blocker = folder.appending(path: "Blocker")
        try Data("a file".utf8).write(to: blocker)
        #expect(
            try StoreCompatibility.check(at: blocker.appending(path: "Archive.store"))
                == .unreadable(code: "NSPOSIXErrorDomain 20"))

        let loop = folder.appending(path: "Loop")
        try FileManager.default.createSymbolicLink(at: loop, withDestinationURL: loop)
        #expect(
            try StoreCompatibility.check(at: loop.appending(path: "Archive.store"))
                == .unreadable(code: "NSPOSIXErrorDomain 62"))

        let tooLong = folder.appending(path: String(repeating: "x", count: 300))
        #expect(try StoreCompatibility.check(at: tooLong) == .unreadable(code: "NSPOSIXErrorDomain 63"))
    }

    /// A link at the store path is never followed: a dangling one (the target or its folder is missing) and a valid
    /// one to a compatible store are all `notAFile`, so no empty store opens beside it (pklnx/dokumentum-legacy#352, pklnx/dokumentum-legacy#328).
    @Test func aLinkAtTheStorePathIsNotAFile() throws {
        let folder = try storeFolder()
        let notAFile = StoreCompatibility.Verdict.unreadable(code: StoreCompatibility.notAFile)
        let dangling = folder.appending(path: "Dangling.store")
        try FileManager.default.createSymbolicLink(
            at: dangling, withDestinationURL: folder.appending(path: "Missing.store"))
        #expect(try StoreCompatibility.check(at: dangling) == notAFile)
        let noFolder = folder.appending(path: "NoFolder.store")
        try FileManager.default.createSymbolicLink(
            at: noFolder, withDestinationURL: folder.appending(path: "Nowhere/Missing.store"))
        #expect(try StoreCompatibility.check(at: noFolder) == notAFile)
        let target = folder.appending(path: "Target.store")
        try StoreMigrationTests.writeCoreDataStore(
            at: target, models: DokumentumMigrationPlan.current.models, documentID: UUID())
        #expect(try StoreCompatibility.check(at: target) == .compatible(isCurrent: true))
        let valid = folder.appending(path: "Valid.store")
        try FileManager.default.createSymbolicLink(at: valid, withDestinationURL: target)
        #expect(try StoreCompatibility.check(at: valid) == notAFile)
    }

    /// A link in the store's folder path that does not resolve (a gone volume) is `brokenLink`, directly and one
    /// folder deeper (pklnx/dokumentum-legacy#352).
    @Test func aBrokenFolderLinkIsUnreadable() throws {
        let folder = try storeFolder()
        let gone = folder.appending(path: "GoneVolume/Mount")
        let link = folder.appending(path: "Volume")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: gone)
        let broken = StoreCompatibility.Verdict.unreadable(code: StoreCompatibility.brokenLink)
        #expect(try StoreCompatibility.check(at: link.appending(path: "Archive.store")) == broken)
        #expect(try StoreCompatibility.check(at: link.appending(path: "Deeper/Archive.store")) == broken)
    }

    // MARK: Unreadable stores are refused

    /// A store that cannot be read, through `makeContainer` for both disk choices and through `open`: refused as
    /// `unreadable`, the opener never called, no fallback file, the file's bytes unchanged. Without the refusal both
    /// opens would fail and the fallback file would open empty (plan review B1 of pklnx/dokumentum-legacy#54). `lock` takes away all
    /// permissions of the file for the calls.
    private func expectUnreadableIsRefused(at url: URL, in folder: URL, lock: Bool) throws {
        let before = Self.hash(of: url.path)
        #expect(before != "missing")
        func setMode(_ mode: Int) {
            try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        if lock { setMode(0o000) }
        defer { setMode(0o644) }
        for choice in [StoreChoice.cloudKit, .local] {
            let fallback = folder.appending(path: "Fallback-\(choice).store")
            let spy = OpenerSpy()
            let result = ArchiveStore.makeContainer(
                for: choice, at: url, fallbackURL: fallback, opener: { try spy.open($0) })
            #expect(result.refusal == StoreRefused(.unreadable), "\(choice)")
            #expect(result.refusedFile == .primary, "\(choice)")
            #expect(result.opened == nil, "\(choice)")
            #expect(spy.calls.isEmpty, "\(choice)")
            #expect(!FileManager.default.fileExists(atPath: fallback.path), "\(choice)")
        }
        #expect(throws: StoreRefused(.unreadable)) {
            _ = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
        }
        setMode(0o644)
        #expect(Self.hash(of: url.path) == before)
    }

    @Test func junkBytesAreRefusedAsUnreadable() throws {
        let folder = try storeFolder()
        let url = folder.appending(path: "Archive.store")
        try Data("this is not a database, but it is not empty either".utf8).write(to: url)
        try expectUnreadableIsRefused(at: url, in: folder, lock: false)
    }

    @Test(.enabled(if: getuid() != 0))
    func aStoreWithModeZeroIsRefusedAsUnreadable() throws {
        let folder = try storeFolder()
        let url = folder.appending(path: "Archive.store")
        try Self.write(model: Future.attribute.model(), at: url).close()
        try expectUnreadableIsRefused(at: url, in: folder, lock: true)
    }

    // MARK: A stat error is refused before any open (pklnx/dokumentum-legacy#352)

    /// A store path that cannot be stat'ed: the folder has mode 000, the parent is a file, a link sits dangling at the
    /// store path, a link in the folder path is broken. `restore` undoes a mode change.
    private struct StatErrorCase {
        let name: String
        let url: URL
        var restore: () -> Void = {}
        var rearm: () -> Void = {}
    }

    private func statErrorCases(in folder: URL) throws -> [StatErrorCase] {
        var cases: [StatErrorCase] = []
        if getuid() != 0 {
            let locked = folder.appending(path: "Locked", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
            cases.append(
                StatErrorCase(
                    name: "folder with mode 000", url: locked.appending(path: "Archive.store"),
                    restore: {
                        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
                    },
                    rearm: {
                        try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
                    }))
        }
        let blocker = folder.appending(path: "Blocker")
        try Data("a file".utf8).write(to: blocker)
        cases.append(StatErrorCase(name: "parent is a file", url: blocker.appending(path: "Archive.store")))
        let dangling = folder.appending(path: "Dangling.store")
        try FileManager.default.createSymbolicLink(
            at: dangling, withDestinationURL: folder.appending(path: "Nowhere/Archive.store"))
        cases.append(StatErrorCase(name: "dangling link at the store path", url: dangling))
        let volume = folder.appending(path: "Volume")
        try FileManager.default.createSymbolicLink(
            at: volume, withDestinationURL: folder.appending(path: "GoneVolume/Mount"))
        cases.append(StatErrorCase(name: "broken folder link", url: volume.appending(path: "Archive.store")))
        return cases
    }

    /// Each stat error is refused as `unreadable` at the primary step, for both disk choices and through `open`:
    /// the opener is never called and the temporary folder's listing does not change. (The spy opener writes no
    /// file; `aDanglingStoreLinkGetsNoEmptyFallback` covers the real opener.)
    @Test(arguments: [StoreChoice.cloudKit, .local])
    func aStatErrorIsRefusedBeforeAnyOpen(choice: StoreChoice) throws {
        let folder = try storeFolder()
        let cases = try statErrorCases(in: folder)
        defer {
            for row in cases { row.restore() }
        }
        // A folder with mode 000 cannot be listed, so each listing restores the rows first and arms them again.
        func listing() throws -> [String] {
            for row in cases { row.restore() }
            defer { for row in cases { row.rearm() } }
            return try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
        }
        let before = try listing()
        for row in cases {
            let spy = OpenerSpy()
            let fallback = folder.appending(path: "Fallback-\(choice).store")
            let result = ArchiveStore.makeContainer(
                for: choice, at: row.url, fallbackURL: fallback, opener: { try spy.open($0) })
            #expect(result.refusal == StoreRefused(.unreadable), "\(row.name)")
            #expect(result.refusedFile == .primary, "\(row.name)")
            #expect(result.opened == nil, "\(row.name)")
            #expect(spy.calls.isEmpty, "\(row.name)")
            #expect(!FileManager.default.fileExists(atPath: fallback.path), "\(row.name)")
            #expect(
                throws: StoreRefused(.unreadable), "\(row.name)",
                performing: { _ = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: row.url)) })
        }
        let after = try listing()
        #expect(after == before, "before \(before), after \(after)")
    }

    /// The real opener at a dangling link: refused, with no `Archive-local.store` beside it and nothing made at the
    /// link's target. Before pklnx/dokumentum-legacy#352 the dangling link read as `absent`, the open failed, and the second fallback
    /// opened an empty store.
    @Test func aDanglingStoreLinkGetsNoEmptyFallback() throws {
        let folder = try storeFolder()
        let url = folder.appending(path: "Archive.store")
        let fallback = folder.appending(path: "Archive-local.store")
        let target = folder.appending(path: "Nowhere/Archive.store")
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        let result = ArchiveStore.makeContainer(for: .local, at: url, fallbackURL: fallback)
        #expect(result.refusal == StoreRefused(.unreadable))
        #expect(result.refusedFile == .primary)
        #expect(result.opened == nil)
        #expect(!FileManager.default.fileExists(atPath: fallback.path))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(!FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path))
    }

    // MARK: A failing check refuses

    /// Only `LiveStorePathRefused` means "decide nothing here"; any other error of the check refuses as
    /// `unreadable` at both checks, with no opener call at the step it guards (the gate never fails open).
    @Test(arguments: [StoreChoice.cloudKit, .local])
    func aFailingCheckIsARefusalNotAPass(choice: StoreChoice) throws {
        let folder = try storeFolder()
        let url = folder.appending(path: "Archive.store")
        let fallback = folder.appending(path: "Fallback.store")
        let failing: (URL) throws -> StoreCompatibility.Verdict = { _ in throw CocoaError(.fileReadUnknown) }

        let first = OpenerSpy()
        let result = ArchiveStore.makeContainer(
            for: choice, at: url, fallbackURL: fallback, opener: { try first.open($0) }, check: failing)
        #expect(result.refusal == StoreRefused(.unreadable))
        #expect(result.refusedFile == .primary)
        #expect(first.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fallback.path))

        // The fallback's check: the first check passes, the first steps fail, the fallback's check throws.
        let second = OpenerSpy(script: { _, configuration in
            configuration.url == url ? CocoaError(.fileWriteUnknown) : nil
        })
        let atFallback = ArchiveStore.makeContainer(
            for: choice, at: url, fallbackURL: fallback, opener: { try second.open($0) },
            check: { $0 == fallback ? try failing($0) : .absent })
        #expect(atFallback.refusal == StoreRefused(.unreadable))
        #expect(atFallback.refusedFile == .fallback)
        #expect(second.calls.count == (choice == .cloudKit ? 2 : 1))
        #expect(!second.calls.contains { $0.url == fallback })
    }

    @Test func aLivePathCheckIsSkippedNotRefused() throws {
        let folder = try storeFolder()
        let spy = OpenerSpy()
        let result = ArchiveStore.makeContainer(
            for: .local, at: folder.appending(path: "Archive.store"),
            fallbackURL: folder.appending(path: "Fallback.store"), opener: { try spy.open($0) },
            check: { throw ArchiveStore.LiveStorePathRefused(url: $0) })
        #expect(result.opened?.store == .local)
        #expect(spy.calls.count == 1)
    }

    // MARK: Test 6: the live path

    @Test func checkRefusesTheLivePathBeforeReading() {
        SQLLog.enable()
        for url in [ArchiveStore.storeURL, ArchiveStore.fallbackStoreURL] {
            var reads = 0
            #expect(throws: ArchiveStore.LiveStorePathRefused.self) {
                _ = try StoreCompatibility.check(
                    at: url, isRunningTests: true,
                    readMetadata: { _ in
                        reads += 1
                        return [:]
                    })
            }
            #expect(reads == 0)
        }
    }

    // MARK: Test 7: compatible stores

    @Test(arguments: [
        (DokumentumSchemaV1.self as any VersionedSchema.Type, false),
        (DokumentumSchemaV2.self, false),
        (DokumentumSchemaV3.self, false),
        (DokumentumSchemaV4.self, false),
        (DokumentumSchemaV5.self, true),
    ])
    func aStoreOfEachVersionIsCompatible(version: any VersionedSchema.Type, isCurrent: Bool) throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "Archive.store")
        try StoreMigrationTests.writeCoreDataStore(at: url, models: version.models, documentID: UUID())
        #expect(try StoreCompatibility.check(at: url) == .compatible(isCurrent: isCurrent))
    }

    /// A store that SwiftData wrote through `ArchiveStore.open`, also as a copy made while its `-wal` is live,
    /// matches the current version only, and carries the current version's identifier.
    @Test func aStoreWrittenThroughOpenIsCompatibleWithTheCurrentVersion() throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "Archive.store")
        let container = try TestSupport.makeContainerOnDisk(at: url)
        let context = ModelContext(container)
        context.insert(Document(title: "Reisepass"))
        try context.save()
        let copy = try TestSupport.makeTemporaryDirectory().appending(path: "Copy.store")
        try FileManager.default.copyItem(at: url, to: copy)
        let wal = URL(fileURLWithPath: url.path + "-wal")
        try FileManager.default.copyItem(at: wal, to: URL(fileURLWithPath: copy.path + "-wal"))
        // The copy is only a live `-wal` if the `-wal` holds data.
        #expect(try Self.size(of: wal) > 0)

        #expect(try StoreCompatibility.check(at: copy) == .compatible(isCurrent: true))
        #expect(try StoreCompatibility.check(at: url) == .compatible(isCurrent: true))
        withExtendedLifetime(container) {}
    }

    /// Pins the identifier that SwiftData writes for the current version: the guard reads it to tell a newer store
    /// from an incompatible one.
    @Test func aStoreWrittenThroughOpenCarriesTheCurrentIdentifier() throws {
        SQLLog.enable()
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "Archive.store")
        let container = try TestSupport.makeContainerOnDisk(at: url)
        let current = DokumentumMigrationPlan.current.versionIdentifier
        let identifiers = StoreCompatibility.identifiers(in: try StoreCompatibility.readStoreMetadata(at: url))
        #expect(identifiers == ["\(current.major).\(current.minor).\(current.patch)"])
        withExtendedLifetime(container) {}
    }
}
