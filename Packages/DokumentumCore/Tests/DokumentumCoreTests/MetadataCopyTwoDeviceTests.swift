import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The issue's three-step scenario of pklnx/dokumentum-legacy#331 on two stores (test 3; `sync-repair.md`, "Metadata copies"): A and B import
/// one folder whose documents carry tag T, correspondent C and type Y, so each holds its own copy of each. B uploads
/// only its tag, correspondent and type and sleeps before its documents; A receives them one by one and runs the repair,
/// pass 6 with `.noGate` included, on every partial view. B then links T on a document that lacked it (a link to T_B
/// made after A saw T_B) and uploads everything. **No link is lost on either device, and no metadata row is deleted**,
/// whatever the seeded tokens and order. The counter-proof is a variant of the schedule, not a seam in the code: A
/// deletes T_B, which no document on A links at that time, and the delete takes T from B's documents: the B5 loss that
/// keeping the copies avoids. Every case runs off the cooperative pool (`OffThePool`).
@Suite(.offThePool)
struct MetadataCopyTwoDeviceTests {
    typealias World = TwoDeviceWorld

    static let names = (tag: "T-Steuer", correspondent: "C-Amt", type: "Y-Bescheid")
    static var tag: UUID { MetadataNames.instanceID(names.tag) }
    static var correspondent: UUID { MetadataNames.instanceID(names.correspondent) }
    static var type: UUID { MetadataNames.instanceID(names.type) }

    /// The `id` of the folder's document `number`.
    static func document(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-b000-%012d", 331_000 + number))!
    }

    /// The folder: d1 and d2 with T, C and Y; d3 with C and Y only. One-page PDFs, dated at day −30.
    static func folder(_ world: World) async throws -> URL {
        let source = try DedupeStoreFixture()
        defer { source.remove() }
        let date = world.day(-30.0)
        for number in 1...3 {
            let spec = DedupeSpec("d\(number)", instance: number, token: 1).with {
                ($0.createdAt, $0.modifiedAt) = (date, date)
                $0.pdf = TestPDF.make(pages: ["d\(number)"])
                $0.contentHash = "hash-d\(number)"
                $0.originalFileName = "d\(number).pdf"
                $0.title = "d\(number)"
                $0.tags = number == 3 ? [] : [names.tag]
                $0.correspondent = names.correspondent
                $0.documentType = names.type
            }
            try source.insert([spec], id: document(number))
        }
        return try await ArchiveImportFixtures.archive(of: source.container)
    }

    /// The record names of a device's own tag, correspondent and type.
    static func metadataNames(on device: String) -> [String] {
        [
            "\(device)-tag:\(tag.uuidString)", "\(device)-correspondent:\(correspondent.uuidString)",
            "\(device)-type:\(type.uuidString)",
        ]
    }

    /// Plays the scenario; with `deletesTheHiddenCopy`, A deletes T_B after its runs on the partial views.
    static func play(_ world: World, deletesTheHiddenCopy: Bool) async throws {
        let folder = try await folder(world)
        try await world.importArchive(folder, into: world.a, at: world.day(0.0))
        try await world.importArchive(folder, into: world.b, at: world.day(0.0))
        // 1. B uploads its tag, correspondent and type, and sleeps before its documents.
        let metadata = Set(metadataNames(on: "B"))
        try world.export(from: world.b, at: world.day(0.01), holding: .allBut(metadata))
        // 2. A receives them one by one in a seeded order and runs the repair on every partial view.
        var received: Set<String> = []
        for (step, name) in world.shuffled(Array(metadata).sorted()).enumerated() {
            received.insert(name)
            let date = world.day(0.02 + Double(step) / 1_000)
            try world.receive(on: world.a, at: date, holding: .allBut(received))
            try world.run(world.a, at: date)
            try world.check("A's run with \(received.count) of B's records")
        }
        if deletesTheHiddenCopy {
            // The variant: T_B is linked by no document on A now; A deletes it.
            try world.write(on: world.a, at: world.day(0.03)) { context in
                context.delete(try world.row("B-tag:\(tag.uuidString)", of: world.a, in: context) as DokumentumCore.Tag)
            }
        }
        // 3. B links T on d3 (its own copy T_B), wakes and uploads everything; full rounds until one changes nothing.
        try world.write(on: world.b, at: world.day(0.04)) { context in
            let id = document(3)
            let row = try #require(
                try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.id == id })).first)
            let instance = tag
            let tags = try context.fetch(
                FetchDescriptor<DokumentumCore.Tag>(predicate: #Predicate { $0.instanceID == instance }))
            #expect(tags.count == 1, "B holds only its own copy of T")
            row.tags = (row.tags ?? []) + tags
            row.touch(world.day(0.04))
        }
        var quiet = false
        for number in 1...10 where !quiet {
            let date = world.day(0.1 + Double(number) / 1_000)
            var changes = try world.export(from: world.a, at: date)
            changes += try world.receive(on: world.b, at: date)
            changes += try world.run(world.b, at: date).count
            changes += try world.export(from: world.b, at: date)
            changes += try world.receive(on: world.a, at: date)
            changes += try world.run(world.a, at: date).count
            try world.check("the round at day \(world.days(date))")
            quiet = changes == 0
        }
        #expect(quiet, "no round was quiet. \(world.trace)")
    }

    /// The documents of `device` that do not show T, C and Y (library snapshot: one row per `instanceID`, the pick),
    /// by title.
    static func documentsWithoutTheirMetadata(on device: SimulatedDevice) throws -> [String] {
        let snapshot = try StoreLibrarySource.read(in: ModelContext(device.fixture.container))
        return snapshot.documents.filter { row in
            !row.tagIDs.contains(tag) || row.correspondent?.instanceID != correspondent
                || row.documentType?.instanceID != type
        }.map(\.title).sorted()
    }

    /// Test 3: for seeds 0 to 29, every document shows T, C and Y on both stores; both stores hold two rows of each
    /// `instanceID`, so no metadata row was deleted, and pick the same one; the two-device end check holds with its
    /// defaults: passes 1 to 5 never write (the copies need no repair) and so break no `RepairInvariants`.
    @Test(arguments: 0..<30)
    func noLinkIsLostAndNoCopyIsDeleted(seed: Int) async throws {
        let world = try World(seed: UInt64(seed), mode: .noGate)
        defer { world.remove() }

        try await Self.play(world, deletesTheHiddenCopy: false)

        var picks: [String: [UUID?]] = [:]
        for device in [world.a, world.b] {
            #expect(try Self.documentsWithoutTheirMetadata(on: device).isEmpty, "\(device.label). \(world.trace)")
            #expect(
                try StoreLibrarySource.read(in: ModelContext(device.fixture.container)).documents.count == 3,
                "\(device.label)")
            let context = ModelContext(device.fixture.container)
            let (tagID, correspondentID, typeID) = (Self.tag, Self.correspondent, Self.type)
            let tags = try context.fetch(
                FetchDescriptor<DokumentumCore.Tag>(predicate: #Predicate { $0.instanceID == tagID }))
            let correspondents = try context.fetch(
                FetchDescriptor<Correspondent>(predicate: #Predicate { $0.instanceID == correspondentID }))
            let types = try context.fetch(
                FetchDescriptor<DocumentType>(predicate: #Predicate { $0.instanceID == typeID }))
            let counts: [Int] = [tags.count, correspondents.count, types.count]
            #expect(counts == [2, 2, 2], "\(device.label): a metadata row was deleted")
            picks[device.label] = [
                MetadataCopies.pick(tags)?.tiebreaker, MetadataCopies.pick(correspondents)?.tiebreaker,
                MetadataCopies.pick(types)?.tiebreaker,
            ]
        }
        #expect(picks["A"] == picks["B"], "both stores show the same pick")
        try await world.endCheck(World.Expected())
    }

    /// Test 3's counter-proof (N4 of the plan review of pklnx/dokumentum-legacy#331), a variant of the schedule: A deletes T_B, the copy no
    /// document on A links at that time, and the delete reaches B. B's d3, which links T_B, loses T on both stores (and
    /// so does every document whose shown copy is B's): the B5 loss. Pinned for a few seeds, so the scenario keeps
    /// showing what a delete would cost.
    @Test(arguments: 0..<3)
    func aDeleteOfTheUnreferencedCopyLosesTheTag(seed: Int) async throws {
        let world = try World(seed: UInt64(seed), mode: .noGate)
        defer { world.remove() }
        world.checksEveryStep = false

        try await Self.play(world, deletesTheHiddenCopy: true)

        for device in [world.a, world.b] {
            let lost = try Self.documentsWithoutTheirMetadata(on: device)
            // d3 always; d1 and d2 too where the copy the list shows is B's (by seed).
            #expect(lost.contains("d3"), "\(device.label): \(lost). \(world.trace)")
        }
    }
}
