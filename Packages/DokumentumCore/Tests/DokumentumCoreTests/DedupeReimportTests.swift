import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Re-import after the dedupe (body test 13 of #38; #32, part 3b, pklnx/dokumentum-legacy#362; fixed by pklnx/dokumentum-legacy#381). An archive holds two documents
/// of one `id` with different `instanceID`s (an export of a store that held both). After an import and the dedupe, a
/// second import skips both: the keeper's `instanceID` is present, and the deleted loser is another copy of an `id` the
/// store holds (`ArchiveImportPlan.Unit.anotherCopy`), listed with the present ones, also when it differs from the
/// store's copy (maintainer decision of 2026-11-22). The store stays as it is, so the dedupe finds nothing to do.
///
/// K is instance 1 and L instance 2, of one `id`. The archives are what the exporter writes for a source store; the
/// stores are on disk (`DedupeStoreFixture`), and the dedupe runs through `CheckedRepair`.
struct DedupeReimportTests {
    typealias F = ArchiveImportFixtures
    typealias E = ArchiveExportFixtures

    /// The `id` of the group in every test.
    static let groupID = UUID(uuidString: "00000000-0000-4000-b000-000000000381")!

    static let keeper = DedupeSpec("K", instance: 1, token: 1)
    static let loser = DedupeSpec("L", instance: 2, token: 1)

    /// The archive of a source store that holds `specs`, all of `groupID`.
    static func archive(_ specs: [DedupeSpec]) async throws -> URL {
        let source = try DedupeStoreFixture()
        defer { source.remove() }
        try source.insert(specs, id: groupID)
        return try await F.archive(of: source.container)
    }

    /// T1: the pinned case flips. Import both, the dedupe deletes L, and the second import inserts nothing: K is
    /// present and L another copy. The store is unchanged, and the next dedupe applies nothing.
    @Test func aDeletedLoserOfAnotherInstanceIsNotImportedAgain() async throws {
        let folder = try await Self.archive([Self.keeper, Self.loser])

        let target = try DedupeStoreFixture()
        defer { target.remove() }
        let first = try await F.importing(folder, into: target.container)
        #expect(first.report.imported == 2)
        let dedupe = try await CheckedRepair.run(target.store, dedupe: DedupeGate(mode: .noGate))
        #expect(dedupe.report.dedupe.applied.count == 1, "\(dedupe.report.dedupe)")
        #expect(try Self.instances(target) == [instance(1)])
        let before = try target.states()

        let second = try await F.importing(folder, into: target.container)
        #expect(second.summary.new == 0 && second.summary.present.count == 2 && second.summary.anotherCopies == 1)
        #expect(second.report.present.map(\.instanceID) == [instance(1), instance(2)])
        #expect(second.report.anotherCopies == 1, "the loser is skipped by its id")
        #expect(second.report.imported == 0 && second.report.saves == 0)
        #expect(try target.states() == before)
        #expect(try target.blobCounts() == [1, 0, 1])

        let again = try await CheckedRepair.run(target.store, dedupe: DedupeGate(mode: .noGate))
        #expect(again.report.dedupe.applied.isEmpty)
        #expect(try target.states() == before)
    }

    /// The archive is imported again into `target`; the import inserts nothing, lists both copies, and leaves every
    /// row as it was; the dedupe then applies and holds nothing (`CheckedRepair` checks that nothing is held).
    static func expectSkipped(
        _ folder: URL, into target: DedupeStoreFixture, present: [UUID] = [instance(1), instance(2)],
        inTrash: [UUID] = [], sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let before = try target.states()
        let (summary, report) = try await F.importing(folder, into: target.container)
        #expect(summary.new == 0 && summary.anotherCopies == 1, sourceLocation: sourceLocation)
        #expect(report.imported == 0 && report.anotherCopies == 1, sourceLocation: sourceLocation)
        #expect(report.present.map(\.instanceID) == present, sourceLocation: sourceLocation)
        #expect(report.presentInTrash.map(\.instanceID) == inTrash, sourceLocation: sourceLocation)
        #expect(summary.present == report.present && summary.presentInTrash == report.presentInTrash)
        #expect(try target.states() == before, "every row unchanged", sourceLocation: sourceLocation)
        let dedupe = try await CheckedRepair.run(
            target.store, dedupe: DedupeGate(mode: .noGate), sourceLocation: sourceLocation)
        #expect(dedupe.report.dedupe.applied.isEmpty, sourceLocation: sourceLocation)
        #expect(dedupe.report.dedupe.counts.deferredConflict == 0, sourceLocation: sourceLocation)
        #expect(dedupe.report.dedupe.counts.deferredTrash == 0, sourceLocation: sourceLocation)
    }

    /// T3 (probe B): the store's K was edited after the archive was made; the archive's L is older. L is skipped and
    /// listed, and K keeps the edit. Inserted, L would stay beside K for good (`deferredConflict`).
    @Test func anOlderCopyAgainstAnEditedKeeperIsSkipped() async throws {
        let folder = try await Self.archive([Self.keeper, Self.loser])
        let target = try DedupeStoreFixture()
        defer { target.remove() }
        try target.insert(
            [Self.keeper.with { ($0.title, $0.modifiedAt) = ("Brief, edited", dedupeStart.addingTimeInterval(60)) }],
            id: Self.groupID)
        try await Self.expectSkipped(folder, into: target)
    }

    /// T4 (probe C): the archive's L is newer than the store's K and has another title. L is skipped and listed.
    @Test func aNewerRetitledCopyIsSkipped() async throws {
        let folder = try await Self.archive([
            Self.keeper,
            Self.loser.with { ($0.title, $0.modifiedAt) = ("Brief, newer", dedupeStart.addingTimeInterval(60)) },
        ])
        let target = try DedupeStoreFixture()
        defer { target.remove() }
        try target.insert([Self.keeper], id: Self.groupID)
        try await Self.expectSkipped(folder, into: target)
    }

    /// T5 (probe D): the store's K is in the Trash, the archive's K and L are live. Both are listed under "In the
    /// Trash here" (K by its `instanceID`, L because every entry of the `id` is trashed), and nothing comes back live.
    @Test func aCopyOfATrashedKeeperIsListedInTheTrash() async throws {
        let folder = try await Self.archive([Self.keeper, Self.loser])
        let target = try DedupeStoreFixture()
        defer { target.remove() }
        try target.insert([Self.keeper.with { $0.deletedAt = dedupeStart.addingTimeInterval(60) }], id: Self.groupID)
        try await Self.expectSkipped(folder, into: target, present: [], inTrash: [instance(1), instance(2)])
    }

    /// T2 in the store layer: of the store's entries of the `id`, K is live and M (instance 3) is trashed. The archive's
    /// live L is listed as present, not in the Trash: "in the Trash here" needs every entry trashed. M is written first,
    /// so the store's first row of the `id` is a trashed one: a rule that read the first entry's trash state would fail
    /// here.
    @Test func aCopyOfAnIDWithOneLiveEntryIsListedAsPresent() async throws {
        let folder = try await Self.archive([Self.loser])
        let target = try DedupeStoreFixture()
        defer { target.remove() }
        try target.insert(
            [DedupeSpec("M", instance: 3, token: 2).with { $0.deletedAt = dedupeStart }, Self.keeper],
            id: Self.groupID)
        let (summary, report) = try await F.importing(folder, into: target.container)
        #expect(summary.present.map(\.instanceID) == [instance(2)] && summary.presentInTrash.isEmpty)
        #expect(report.present.map(\.instanceID) == [instance(2)] && report.presentInTrash.isEmpty)
        #expect(report.anotherCopies == 1 && report.imported == 0)
    }

    /// T2 in the store layer, the Trash side (pklnx/dokumentum-legacy#391): the store holds two rows of instance 3, one `instanceID` of the
    /// `id`, the newer one the pick (pklnx/dokumentum-legacy#339) and trashed, the older one live. The trash state of the `id` is read from the
    /// picks, one entry per `instanceID` (`DocumentCopies`), not from every row: the copy the list shows is trashed, so
    /// the archive's live L is listed under "In the Trash here". The live M2 is written before the pick M, so the store's
    /// first row of the `instanceID` is not the pick: a rule that took the first row in fetch order would fail here.
    @Test func aCopyOfAnIDWithATrashedPickIsListedInTheTrash() async throws {
        let folder = try await Self.archive([Self.loser])
        let target = try DedupeStoreFixture()
        defer { target.remove() }
        try target.insert(
            [
                DedupeSpec("M2", instance: 3, token: 2),
                DedupeSpec("M", instance: 3, token: 3).with {
                    ($0.modifiedAt, $0.deletedAt) = (dedupeStart.addingTimeInterval(60), dedupeStart)
                },
            ],
            id: Self.groupID)
        let before = try target.states()
        let (summary, report) = try await F.importing(folder, into: target.container)
        #expect(summary.presentInTrash.map(\.instanceID) == [instance(2)] && summary.present.isEmpty)
        #expect(report.presentInTrash.map(\.instanceID) == [instance(2)] && report.present.isEmpty)
        #expect(report.anotherCopies == 1 && report.imported == 0)
        #expect(try target.states() == before)
    }

    /// T6 (N8): K is trashed and purged by the purge's own rule, so only L is left. The archive's K is another copy of
    /// L's `id`: skipped, and the store is unchanged.
    @Test func afterAPurgeOfOneInstanceItIsNotRestored() async throws {
        let folder = try await Self.archive([Self.keeper, Self.loser])
        let target = try DedupeStoreFixture()
        defer { target.remove() }
        #expect(try await F.importing(folder, into: target.container).report.imported == 2)
        try purgeAsDue([instance(1)], in: target.container, now: purgeDue)
        #expect(try Self.instances(target) == [instance(2)])
        try await Self.expectSkipped(folder, into: target)
    }

    /// T6, a regression guard: once the purge removed every row of the `id`, the archive restores both copies (P5).
    /// Removing the grouping of pklnx/dokumentum-legacy#381 fails it: decided and saved one member at a time, the second member would meet the
    /// first one's saved row of the `id` and stay out.
    @Test func afterAPurgeOfEveryRowBothAreRestored() async throws {
        let folder = try await Self.archive([Self.keeper, Self.loser])
        let target = try DedupeStoreFixture()
        defer { target.remove() }
        #expect(try await F.importing(folder, into: target.container).report.imported == 2)
        try purgeAsDue([instance(1), instance(2)], in: target.container, now: purgeDue)
        #expect(try Self.instances(target).isEmpty)
        let (summary, report) = try await F.importing(folder, into: target.container)
        #expect(summary.new == 2 && report.imported == 2 && report.anotherCopies == 0)
        #expect(try Self.instances(target) == [instance(1), instance(2)])
    }

    /// T12 (N3, a named residual): L's PDF is damaged at the first import, so K is inserted and L listed as damaged.
    /// Once the archive is repaired, every later import skips L by its `id` and lists it as present: L is left out for
    /// good, and listed, so nothing is lost silently (the archive keeps it).
    @Test func aMemberLeftOutOfAFirstImportStaysOut() async throws {
        let folder = try await Self.archive([Self.keeper, Self.loser])
        let name = try #require(try E.documents(in: folder)[instance(2).uuidString]?.name)
        let pdf = folder.appending(path: "documents").appending(path: name).appending(path: "document.pdf")
        let original = try Data(contentsOf: pdf)
        var damaged = original
        damaged[10] ^= 0xFF
        try damaged.write(to: pdf)

        let target = try DedupeStoreFixture()
        defer { target.remove() }
        let first = try await F.importing(folder, into: target.container)
        #expect(first.report.imported == 1 && first.report.damaged.map(\.item.instanceID) == [instance(2)])

        try original.write(to: pdf)
        let before = try target.states()
        let (summary, report) = try await F.importing(folder, into: target.container)
        #expect(summary.new == 0 && summary.damaged.isEmpty)
        #expect(report.imported == 0 && report.anotherCopies == 1)
        #expect(report.present.map(\.instanceID) == [instance(1), instance(2)])
        #expect(try target.states() == before)
    }

    private static func instances(_ store: DedupeStoreFixture) throws -> Set<UUID> {
        Set(try ModelContext(store.container).fetch(FetchDescriptor<Document>()).map(\.instanceID))
    }
}
