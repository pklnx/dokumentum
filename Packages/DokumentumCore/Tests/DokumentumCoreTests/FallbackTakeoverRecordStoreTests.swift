import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import Synchronization
import Testing

@testable import DokumentumCore

struct FallbackTakeoverRecordStoreTests {
    typealias F = FallbackFixtures
    static let stores = FallbackTakeoverRecordStore.Stores(fallback: "fallback", archive: "archive")

    @Test func theFirstRecordWriteCreatesTheFile() async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let owner = FallbackTakeoverRecordStore(fallbackURL: folder.appending(path: "Dokumentum-local.store"))
        #expect(!FileManager.default.fileExists(atPath: owner.url.path))
        try await owner.addEntries([uuid(1).uuidString: F.entry], for: Self.stores)
        #expect(FileManager.default.fileExists(atPath: owner.url.path))
        let read = FallbackTakeoverRecord.read(
            try Data(contentsOf: owner.url), fallbackStore: "fallback", archiveStore: "archive")
        #expect(read.status == .valid)
        #expect(read.record?.entries[uuid(1).uuidString] == F.entry)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: owner.url)) as? [String: Any])
        let entries = try #require(json["entries"] as? [String: [String: Any]])
        #expect(entries[uuid(1).uuidString]?["firstExportLaunch"] is NSNull)
        let launch = UUID()
        try await owner.markFirstExport([uuid(1)], launch: launch, for: Self.stores)
        try await owner.addEntries([uuid(1).uuidString: F.entry, uuid(2).uuidString: F.entry], for: Self.stores)
        try await owner.markFirstExport([uuid(1)], launch: UUID(), for: Self.stores)
        #expect(await owner.read(for: Self.stores).record?.entries[uuid(1).uuidString]?.firstExportLaunch == launch)
        try await owner.removeEntry(uuid(2), for: Self.stores)
        #expect(await owner.read(for: Self.stores).record?.entries.count == 1)
        try await owner.replaceInvalid(with: [:], for: Self.stores)
        #expect(await owner.read(for: Self.stores).record?.entries.count == 1, "Valid evidence is not replaced")
    }

    @Test func theRecordWriterRefusesALivePathInTests() async throws {
        let standIn = try TestSupport.makeTemporaryDirectory()
        let calls = Mutex<[URL]>([])
        var hooks = FallbackTakeoverRecordStore.Hooks()
        hooks.liveFolder = standIn
        hooks.write = { _, url, _ in calls.withLock { $0.append(url) } }
        let owner = FallbackTakeoverRecordStore(
            fallbackURL: standIn.appending(path: "Dokumentum-local.store"), hooks: hooks)
        do {
            try await owner.addEntries([uuid(1).uuidString: F.entry], for: Self.stores)
            Issue.record("Expected LiveStorePathRefused")
        } catch is ArchiveStore.LiveStorePathRefused {
            // Expected, before the spy. A mutation can only call the spy, never write a real live path.
        }
        #expect(calls.withLock { $0 }.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: standIn.path).isEmpty)
    }

    @Test func theRecordIsReplacedAtomically() async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let url = folder.appending(path: "Dokumentum-local.store")
        let initial = FallbackTakeoverRecordStore(fallbackURL: url)
        try await initial.addEntries([uuid(1).uuidString: F.entry], for: Self.stores)
        let before = try Data(contentsOf: initial.url)
        var hooks = FallbackTakeoverRecordStore.Hooks()
        hooks.write = { data, target, options in
            #expect(options.contains(.atomic))
            // Model a mid-write failure: an in-place writer has already truncated the destination.
            if !options.contains(.atomic) { try data.prefix(7).write(to: target) }
            throw POSIXError(.EIO)
        }
        let owner = FallbackTakeoverRecordStore(fallbackURL: url, hooks: hooks)
        do {
            try await owner.addEntries([uuid(2).uuidString: F.entry], for: Self.stores)
            Issue.record("Injected write succeeded")
        } catch {}
        #expect(try Data(contentsOf: owner.url) == before)
        #expect(
            FallbackTakeoverRecord.read(before, fallbackStore: "fallback", archiveStore: "archive").status == .valid)
    }

    @Test func anExportObservationDuringATakeOverKeepsBothChanges() async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let url = folder.appending(path: "Dokumentum-local.store")
        let initial = FallbackTakeoverRecordStore(fallbackURL: url)
        try await initial.addEntries([uuid(1).uuidString: F.entry], for: Self.stores)
        let launch = UUID()
        let owner = Mutex<FallbackTakeoverRecordStore?>(nil)
        let mark = Mutex<Task<Void, any Error>?>(nil)
        let entered = DispatchSemaphore(value: 0)
        let marked = DispatchSemaphore(value: 0)
        // Both tasks prefer threads of their own, and the actor's default executor follows that
        // preference: the hook blocks only the add task's thread, never the cooperative pool (also in
        // the one-thread run), and nothing between the hook and its release waits for a pool turn.
        let addExecutor = TestSupport.OwnThreadExecutor(name: "FallbackRecordAdd")
        let markExecutor = TestSupport.OwnThreadExecutor(name: "FallbackRecordMark")
        var hooks = FallbackTakeoverRecordStore.Hooks()
        // Between addEntries' read and its write: start markFirstExport, then a negative check
        // (testing.md, "Waiting in tests"). The synchronous actor method cannot enter while addEntries
        // holds the actor; a reentrant mutation enters and finishes before the stale add resumes. The
        // bound is the same for the code and its mutation.
        hooks.afterRead = {
            #expect(!TestSupport.isOnCooperativePool, "The held hook runs on the cooperative pool")
            guard let store = owner.withLock({ $0 }) else { return }
            let task = Task(executorPreference: markExecutor) {
                defer { marked.signal() }
                try await store.markFirstExport([uuid(1)], launch: launch, for: Self.stores)
            }
            mark.withLock { $0 = task }
            if entered.wait(timeout: .now() + 2 * TestSupport.timeoutScale) == .success {
                _ = marked.wait(timeout: .now() + 30 * TestSupport.timeoutScale)
            }
        }
        hooks.markEntered = { entered.signal() }
        let store = FallbackTakeoverRecordStore(fallbackURL: url, hooks: hooks)
        owner.withLock { $0 = store }
        let add = Task(executorPreference: addExecutor) {
            try await store.addEntries([uuid(2).uuidString: F.entry], for: Self.stores)
        }
        await TestSupport.waitForEnd(of: add, timeout: .seconds(60), "addEntries did not finish")
        try await add.value
        let started = try #require(mark.withLock { $0 }, "addEntries did not reach its hook")
        await TestSupport.waitForEnd(of: started, timeout: .seconds(60), "markFirstExport did not finish")
        try await started.value
        let record = try #require(await store.read(for: Self.stores).record)
        #expect(record.entries.count == 2)
        #expect(record.entries[uuid(1).uuidString]?.firstExportLaunch == launch)
        #expect(record.entries[uuid(2).uuidString] == F.entry)
    }

    /// N6 of the review of pklnx/dokumentum-legacy#430 (part 3): the export mark and the removal of an entry change a valid record only. On a
    /// missing, damaged or foreign record they refuse (`NotValid`) and write nothing: no file appears, and the bytes
    /// stay. Counter-proof: let them start from a fresh empty record, as `addEntries` does.
    @Test(arguments: ["missing", "damaged", "foreign"])
    func theMarkAndTheRemovalRefuseARecordThatIsNotValid(state: String) async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let owner = FallbackTakeoverRecordStore(fallbackURL: folder.appending(path: "Dokumentum-local.store"))
        switch state {
        case "damaged":
            try Data("junk".utf8).write(to: owner.url)
        case "foreign":
            let foreign = FallbackTakeoverRecord(
                fallbackStore: "fallback", archiveStore: "another archive", entries: [uuid(1).uuidString: F.entry])
            try ArchiveFormat.encoder().encode(foreign).write(to: owner.url)
        default:
            break
        }
        let before = try? Data(contentsOf: owner.url)
        for change in ["mark", "remove"] {
            do {
                if change == "mark" {
                    try await owner.markFirstExport([uuid(1)], launch: UUID(), for: Self.stores)
                } else {
                    try await owner.removeEntry(uuid(1), for: Self.stores)
                }
                Issue.record("\(change) on a \(state) record did not refuse")
            } catch let refusal as FallbackTakeoverRecordStore.NotValid {
                #expect(refusal.status != .valid)
            }
            #expect((try? Data(contentsOf: owner.url)) == before, "\(change) wrote a \(state) record")
        }
        #expect(try await owner.release(uuid(1), for: Self.stores) { _ in true } == false)
        #expect((try? Data(contentsOf: owner.url)) == before)
    }

    /// The release gate's order (part 3): the owner logs an entry after its write, and only the entries a write set:
    /// evidence seen again unchanged, the export mark and a removal log nothing.
    @Test func theOwnerLogsTheEntriesItWrites() async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let owner = FallbackTakeoverRecordStore(fallbackURL: folder.appending(path: "Dokumentum-local.store"))
        func written() -> [UUID] {
            owner.exports.observations.compactMap {
                if case .entryWritten(let instance, _) = $0 { instance } else { nil }
            }
        }
        try await owner.addEntries([uuid(1).uuidString: F.entry], for: Self.stores)
        #expect(written() == [uuid(1)])
        try await owner.addEntries([uuid(1).uuidString: F.entry, uuid(2).uuidString: F.entry], for: Self.stores)
        #expect(written() == [uuid(1), uuid(2)])
        try await owner.markFirstExport([uuid(1)], launch: owner.exports.launch, for: Self.stores)
        try await owner.removeEntry(uuid(2), for: Self.stores)
        #expect(written() == [uuid(1), uuid(2)])
        var changed = F.entry
        changed.fingerprint = String(repeating: "b", count: 64)
        try await owner.addEntries([uuid(1).uuidString: changed], for: Self.stores)
        #expect(written() == [uuid(1), uuid(2), uuid(1)])
        #expect(await owner.read(for: Self.stores).record?.entries[uuid(1).uuidString]?.firstExportLaunch == nil)
    }

    /// D-N2 of the second delta review: a re-observation (`inserted == false`) of an entry equal in fingerprint, kind and
    /// target but bound to other archive rows is new evidence: it replaces the stored one with its marks cleared and is
    /// logged as written. Unreachable from the app today (see the comment in `addEntries`); this pins the owner's rule.
    /// Counter-proof: leave the rows out of the comparison (the old mark and rows stay).
    @Test func aReObservationForOtherRowsIsNewEvidence() async throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        let owner = FallbackTakeoverRecordStore(fallbackURL: folder.appending(path: "Dokumentum-local.store"))
        var entry = F.entry
        entry.targetRows = ["row 1"]
        try await owner.addEntries([uuid(1).uuidString: entry], for: Self.stores)
        try await owner.markFirstExport([uuid(1)], launch: UUID(), account: "ACCOUNT-A", for: Self.stores)
        try await owner.addEntries([uuid(1).uuidString: entry], for: Self.stores)
        #expect(await owner.read(for: Self.stores).record?.entries[uuid(1).uuidString]?.firstExportLaunch != nil)
        var moved = entry
        moved.targetRows = ["row 2"]
        try await owner.addEntries([uuid(1).uuidString: moved], for: Self.stores)
        let stored = await owner.read(for: Self.stores).record?.entries[uuid(1).uuidString]
        #expect(stored?.targetRows == ["row 2"])
        #expect(stored?.firstExportLaunch == nil && stored?.firstExportAccount == nil)
        let written = owner.exports.observations.filter {
            if case .entryWritten(uuid(1), _) = $0 { true } else { false }
        }
        #expect(written.count == 2)
    }
}
