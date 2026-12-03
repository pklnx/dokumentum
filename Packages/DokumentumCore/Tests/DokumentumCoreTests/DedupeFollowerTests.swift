import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// What follows a dedupe delete (#32, part 3b, pklnx/dokumentum-legacy#362; plan rev 4 on #38, 1.4, "Followers"): the search index,
/// Spotlight's document list and the reminders. Deleting a copy that shares its `instanceID` with the keeper drops
/// nothing; a loser with another `instanceID` drops only its own; when the loser's text was the one the search index
/// held, the index moves to the keeper's text. *Counter-proof:* an applier that deletes by `id` (every row of the group)
/// fails each test.
@MainActor
struct DedupeFollowerTests {
    /// A processed copy with a text of its own and a deadline.
    nonisolated static func copy(_ name: String, instance: Int, token: Int, text: String, modified: TimeInterval = 0)
        -> DedupeSpec
    {
        DedupeSpec(name, instance: instance, token: token).with {
            $0.textSourceRaw = "vision"
            $0.extractedText = text
            $0.deadlineDay = "2027-01-15"
            $0.modifiedAt = dedupeStart.addingTimeInterval(modified)
        }
    }

    /// L is the later edited copy of K's `instanceID`, so the search index holds L's text. L goes; the index then holds
    /// K's text, Spotlight still lists the document and its reminder stays.
    @Test func deletingACopyOfTheKeepersInstanceDropsNothing() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([
            Self.copy("K", instance: 1, token: 1, text: "alphawort"),
            Self.copy("L", instance: 1, token: 2, text: "betawort", modified: 10),
        ])
        let running = try await SearchIndexerOwnerTests.run(on: store.container)
        defer { running.stop() }
        #expect(await running.indexer.search("betawort").matches == [instance(1)], "the owner is L, the pick")
        #expect(try Self.spotlight(store) == [instance(1)])
        #expect(try Self.reminders(store) == [instance(1)])

        let report = try store.run()
        #expect(report.dedupe.applied.count == 1)
        await running.recorder.ready.wait(for: 2)

        #expect(await running.indexer.search("alphawort").matches == [instance(1)], "the index moved to K's text")
        #expect(await running.indexer.search("betawort").matches == [])
        #expect(await running.indexer.search("Brief").matches == [instance(1)])
        #expect(try Self.spotlight(store) == [instance(1)])
        #expect(try Self.reminders(store) == [instance(1)])
    }

    /// L is instance 2: only instance 2 leaves the index, Spotlight's list and the reminders.
    @Test func deletingALoserOfAnotherInstanceDropsOnlyThatInstance() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try store.insert([
            Self.copy("K", instance: 1, token: 1, text: "alphawort"),
            Self.copy("L", instance: 2, token: 1, text: "betawort"),
        ])
        let running = try await SearchIndexerOwnerTests.run(on: store.container)
        defer { running.stop() }
        #expect(Set(await running.indexer.search("Brief").matches) == [instance(1), instance(2)])
        #expect(try Self.spotlight(store) == [instance(1), instance(2)])
        #expect(try Self.reminders(store) == [instance(1), instance(2)])

        let report = try store.run()
        #expect(report.dedupe.applied.count == 1)
        await running.recorder.ready.wait(for: 2)

        #expect(await running.indexer.search("Brief").matches == [instance(1)])
        #expect(await running.indexer.search("alphawort").matches == [instance(1)])
        #expect(await running.indexer.search("betawort").matches == [])
        #expect(try Self.spotlight(store) == [instance(1)])
        #expect(try Self.reminders(store) == [instance(1)])
    }

    /// The `instanceID`s Spotlight would index (the live list, one per `instanceID`).
    static func spotlight(_ store: DedupeStoreFixture) throws -> Set<UUID> {
        Set(try SpotlightStoreReader.documents(in: ModelContext(store.container)).keys)
    }

    /// The `instanceID`s the reminders would schedule.
    static func reminders(_ store: DedupeStoreFixture) throws -> Set<UUID> {
        Set(try ReminderStoreReader.read(in: store.container).map(\.instanceID))
    }
}
