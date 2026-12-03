import CoreData
import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

/// The purge's gate decision (pklnx/dokumentum-legacy#16, part 1b; plan §2, B1 and N4), the whole table: choice × opened store × a `-UITest*`
/// launch × a test run. Nothing in a test, a `-UITest*` launch or an in-memory store may purge.
struct TrashPurgeModeTests {
    static let choices: [StoreChoice] = [.inMemory(seed: false), .inMemory(seed: true), .cloudKit, .local]
    static let opened: [ArchiveStore.OpenedStore] = [.inMemory, .sampleData, .cloudKit, .local, .localFallback]
    /// Every UI test argument the app knows, `-UITestLocalStore` (on disk) included, and a plain launch.
    static let uiTestArguments = [
        "-UITestSeed", "-UITestEmptyStore", "-UITestLocalStore", "-UITestToday", "-UITestOpenDocument",
        "-UITestImportLetter", "-UITestSyncStatus", "-UITestFailingSaves",
    ]

    /// The expected mode of a plain launch, written out case by case.
    static func expected(_ choice: StoreChoice, _ opened: ArchiveStore.OpenedStore) -> TrashPurgeMode? {
        switch (choice, opened) {
        case (.local, .local), (.local, .localFallback): .noGate
        case (.cloudKit, .cloudKit): .importGate
        case (.cloudKit, .local), (.cloudKit, .localFallback), (.local, .cloudKit): .never
        default: nil
        }
    }

    @Test func theWholeTable() {
        var purging = 0
        for choice in Self.choices {
            for opened in Self.opened {
                for isRunningTests in [false, true] {
                    for argument in [nil] + Self.uiTestArguments {
                        let arguments = ["Dokumentum"] + (argument.map { [$0, "YES"] } ?? [])
                        let mode = TrashPurgeMode.decide(
                            choice: choice, opened: opened, arguments: arguments, isRunningTests: isRunningTests)
                        let label = "\(choice) opened \(opened.rawValue), tests \(isRunningTests), \(arguments)"
                        if isRunningTests || argument != nil {
                            #expect(mode == nil, "\(label)")
                        } else {
                            #expect(mode == Self.expected(choice, opened), "\(label)")
                        }
                        if mode == .noGate || mode == .importGate { purging += 1 }
                    }
                }
            }
        }
        #expect(purging == 3, "only the three on-disk launches without tests purge")
    }

    /// B1: a CloudKit choice whose store opened locally never purges; a local choice purges with no gate; CloudKit
    /// purges with the gate. Counter-proof: decide by `opened` alone, and the first two cases purge.
    @Test func theFallbackOfACloudKitChoiceNeverPurges() {
        let decide = { (choice: StoreChoice, opened: ArchiveStore.OpenedStore) in
            TrashPurgeMode.decide(choice: choice, opened: opened, arguments: ["Dokumentum"], isRunningTests: false)
        }
        #expect(decide(.cloudKit, .local) == .never)
        #expect(decide(.cloudKit, .localFallback) == .never)
        #expect(decide(.local, .local) == .noGate)
        #expect(decide(.local, .localFallback) == .noGate)
        #expect(decide(.cloudKit, .cloudKit) == .importGate)
    }

    /// N4: `-UITestLocalStore` opens a store on disk with the choice `.local`, and still starts no purge.
    @Test func aUITestLocalStoreLaunchStartsNoPurge() {
        let arguments = ["Dokumentum", "-UITestLocalStore", "YES"]
        #expect(
            TrashPurgeMode.decide(choice: .local, opened: .local, arguments: arguments, isRunningTests: false) == nil)
    }

    /// T3b (pklnx/dokumentum-legacy#54, PR B): a refused launch runs on `refusedLaunchChoice`, which starts no purge whatever store is named
    /// next to it; the requested choice would. Counter-proof: make `refusedLaunchChoice` `.local`, and the first
    /// loop fails.
    @Test func aRefusedChoiceStartsNoTrashPurge() {
        for opened in Self.opened {
            #expect(
                TrashPurgeMode.decide(
                    choice: ArchiveStore.refusedLaunchChoice, opened: opened, arguments: ["Dokumentum"],
                    isRunningTests: false) == nil, "opened \(opened.rawValue)")
        }
        #expect(
            TrashPurgeMode.decide(
                choice: .cloudKit, opened: .cloudKit, arguments: ["Dokumentum"], isRunningTests: false)
                == .importGate)
    }

    /// This test process is a test run: the app's own call passes `TestEnvironment.isRunningTests`.
    @Test func thisProcessIsATestRun() {
        #expect(TestEnvironment.isRunningTests)
    }
}

/// Where the scheduler gets its own store's identifier (delta plan review item 3): the store file's metadata
/// (`NSStoreUUIDKey`). A wrong value would keep the gate shut forever, so it is checked against what Core Data itself
/// names the store: the `NSPersistentStoreRemoteChange` of a save (the store the CloudKit import events name too,
/// `NSPersistentCloudKitContainer.Event.storeIdentifier`) and the persistent history's transactions.
struct StoreIdentifierTests {
    @Test func theIdentifierIsTheOneTheStoreNamesInItsNotifications() async throws {
        let store = try TemporaryStore()
        defer { store.remove() }
        let identifier = try #require(ArchiveStore.storeIdentifier(of: store.container))
        #expect(UUID(uuidString: identifier) != nil, "\(identifier)")
        let storeURL = try #require(store.container.configurations.first?.url)

        let notified = TestSignal()
        let named = MutexBox<[String]>([])
        let token = NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange, object: nil, queue: nil
        ) { notification in
            guard let url = notification.userInfo?[StoreChangeObserver.storeURLKey] as? URL,
                StoreChangeObserver.isSameStore(url, storeURL)
            else { return }
            named.mutate { $0.append(notification.userInfo?[NSStoreUUIDKey] as? String ?? "") }
            notified.fire()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let context = ModelContext(store.container)
        context.insert(DokumentumCore.Tag(name: "Tax"))
        try context.save()
        #expect(await notified.wait(for: 1, timeout: .seconds(60)))
        #expect(named.value.first == identifier)

        let transactions = try ModelContext(store.container).fetchHistory(
            HistoryDescriptor<DefaultHistoryTransaction>())
        #expect(!transactions.isEmpty)
        #expect(transactions.allSatisfy { $0.storeIdentifier == identifier }, "\(transactions.map(\.storeIdentifier))")
        // Read again after the save, and from a second container on the same file: the same value.
        #expect(ArchiveStore.storeIdentifier(of: store.container) == identifier)
        let reopened = try TestSupport.makeContainerOnDisk(at: storeURL)
        #expect(ArchiveStore.storeIdentifier(of: reopened) == identifier)
    }

    @Test func twoStoresHaveTwoIdentifiersAndAnInMemoryStoreNone() throws {
        let first = try TemporaryStore()
        let second = try TemporaryStore()
        defer {
            first.remove()
            second.remove()
        }
        let one = try #require(ArchiveStore.storeIdentifier(of: first.container))
        let other = try #require(ArchiveStore.storeIdentifier(of: second.container))
        #expect(one != other)
        #expect(ArchiveStore.storeIdentifier(of: try TestSupport.makeContainer()) == nil)
    }

    /// The import events carry the identifier through the plain-value mapping, and its start.
    @Test func theImportEventCarriesItsStartAndStore() {
        let start = Date(timeIntervalSinceReferenceDate: 830_000_000)
        let event = CloudSyncEvent(
            kind: .importing, started: start, ended: start + 5, succeeded: true, storeIdentifier: "STORE")
        #expect(
            CloudImportEvents.importEnd(of: event)
                == CloudImportEvent(succeeded: true, started: start, storeIdentifier: "STORE"))
        #expect(
            CloudImportEvents.importEnd(
                type: .import, startDate: start, endDate: start + 5, succeeded: false, storeIdentifier: "S")
                == CloudImportEvent(succeeded: false, started: start, storeIdentifier: "S"))
    }
}

/// A value behind a lock, for a notification observer.
final class MutexBox<Value: Sendable>: @unchecked Sendable {
    private var stored: Value
    private let lock = NSLock()

    init(_ value: Value) { stored = value }

    var value: Value { lock.withLock { stored } }

    func mutate(_ change: (inout Value) -> Void) {
        lock.withLock { change(&stored) }
    }
}
