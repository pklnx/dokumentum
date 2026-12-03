import CoreData
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The dedupe on two devices (#32, part 3d, pklnx/dokumentum-legacy#364; `sync-repair.md`, "The two-device simulation"): two stores on disk
/// and a simulated cloud between them (`DedupeTwoDeviceFixtures.swift`). H1 to H4 guard the harness against being kind
/// by mistake; S1 and S1b show two devices that import one folder keep the same row; S2 to S6 and S8 the settle's bound
/// on two stores; S7, race (d) and N18 the residuals, pinned.
///
/// `K(i1, t1, m 0)` in a comment is a `done` row of instance 1, token 1, `modifiedAt` day 0 (`DedupeSpec` defaults
/// otherwise); all rows of one case share one `id`. Days are `world.day(_:)`, always with `Double` literals. Every case
/// runs off the cooperative pool (`OffThePool`).
@Suite(.offThePool)
struct DedupeTwoDeviceTests {
    typealias World = TwoDeviceWorld
    typealias Step = SimulatedStep

    /// The `id` of every case's group.
    static let group = UUID(uuidString: "00000000-0000-4000-b000-000000000364")!
    static let minute: TimeInterval = 60

    /// A row of the case's group made at `modified`.
    static func row(_ label: String, instance: Int, token: Int, modified: Date) -> DedupeSpec {
        DedupeSpec(label, instance: instance, token: token).with { $0.modifiedAt = modified }
    }

    /// The record name of the tag `name` made on `device` (`DedupeStoreFixture.tag`).
    static func tagName(_ name: String, on device: String) -> String {
        "\(device)-tag:\(MetadataNames.instanceID(name).uuidString)"
    }

    /// The document rows of `device` by record name.
    static func rows(_ device: SimulatedDevice) throws -> [String: DedupeSnapshot<String>] {
        try device.snapshots(withPendingLinks: false)
    }
}

// MARK: H1 to H4, the harness

extension DedupeTwoDeviceTests {
    /// H1: a record carries every attribute and relationship of its entity but the inverses, read from the current
    /// schema (as `RowStateTests` does), so a field added to the model fails this until the simulation carries it.
    /// *Counter-proof (harness):* drop `notes` from the document's record; the test names the field.
    @Test func h1EveryFieldIsCarried() throws {
        let world = try World()
        defer { world.remove() }
        try world.insert(
            [
                DedupeSpec("K", token: 1).with {
                    $0.tags = ["Steuer"]
                    $0.correspondent = "Amt"
                    $0.documentType = "Bescheid"
                }
            ], id: Self.group, on: world.a, at: world.day(0.0))
        let records = try world.a.scan()
        let model = try #require(
            NSManagedObjectModel.makeManagedObjectModel(for: DokumentumMigrationPlan.current.models))
        #expect(
            Set(model.entities.compactMap(\.name)) == Set(SimulatedEntity.allCases.map(\.rawValue)).union(["SavedView"])
        )
        for entity in SimulatedEntity.allCases {
            let description = try #require(model.entitiesByName[entity.rawValue])
            let fields = Set(description.attributesByName.keys).union(description.relationshipsByName.keys)
                .subtracting(SimulatedEntity.inverses[entity.rawValue] ?? [])
            let carried = records.values.filter { $0.entity == entity }
            #expect(carried.count == 1, "\(entity.rawValue)")
            for record in carried {
                let keys = Set(record.fields.keys)
                let (missing, unknown) = (fields.subtracting(keys).sorted(), keys.subtracting(fields).sorted())
                #expect(keys == fields, "\(entity.rawValue): not carried \(missing), unknown \(unknown)")
            }
        }
    }

    /// The whole row state of every row of `device`, by record name, without the per-device identifiers (a
    /// document's blob links are `persistentModelID`s), and the blobs' bytes.
    static func states(_ device: SimulatedDevice) throws -> [String: String] {
        let context = ModelContext(device.fixture.container)
        let rows = try SimulatedDevice.Rows(context)
        var states: [String: String] = [:]
        func add(_ row: any PersistentModel, _ state: RowState, _ bytes: Data? = nil) throws {
            let name = try #require(device.name(of: row.persistentModelID))
            var state = state
            if case .document(var document) = state {
                (document.file, document.thumbnail, document.text) = (nil, nil, nil)
                state = .document(document)
            }
            states[name] = "\(state) \(bytes?.base64EncodedString() ?? "")"
        }
        for row in rows.documents { try add(row, RowState.capture(row)) }
        for row in rows.files { try add(row, RowState.capture(row), row.pdfData) }
        for row in rows.thumbnails { try add(row, RowState.capture(row), row.imageData) }
        for row in rows.texts { try add(row, RowState.capture(row)) }
        for row in rows.tags { try add(row, RowState.capture(row)) }
        for row in rows.correspondents { try add(row, RowState.capture(row)) }
        for row in rows.types { try add(row, RowState.capture(row)) }
        return states
    }

    /// H2: a document with every field off its default, exported by A and imported by B, reads the same on B: equal
    /// `RowState`s, except the identifiers, for the document, its blobs and its metadata, each with every field set to
    /// a value of its own (`createdAt` and `documentDate` apart). *Counter-proofs (harness):* decode `deadlineSetAt`
    /// into `deadlineDoneAt`; decode `documentDate` from `createdAt`.
    @Test func h2ARowReadsTheSameOnTheOtherDevice() throws {
        let world = try World()
        defer { world.remove() }
        let date = world.day(0.0)
        try world.insert(
            [
                DedupeSpec("K", token: 1).with {
                    $0.tags = ["Steuer"]
                    $0.correspondent = "Amt"
                    $0.documentType = "Bescheid"
                    $0.notes = "Notiz"
                    $0.deletedAt = date
                    $0.deadlineDay = "2027-03-01"
                    $0.modifiedAt = date
                }
            ], id: Self.group, on: world.a, at: date)
        try world.edit(world.name("K"), on: world.a, at: date) { document, _ in
            document.isFavorite = true
            document.archiveSerialNumber = 42
            document.isInbox = false
            document.deadlineLabel = "Frist"
            document.deadlineSetAt = date.addingTimeInterval(-3 * Self.minute)
            document.deadlineDoneAt = date.addingTimeInterval(-2 * Self.minute)
            document.deadlineDismissedDay = "2027-03-02"
            document.processingDeviceID = "DEVICE-A"
            document.processingClaimedAt = date.addingTimeInterval(-Self.minute)
            document.documentDate = date.addingTimeInterval(-5 * Self.minute)
        }
        // Every metadata field off its default too, and a parent for the tag.
        try world.write(on: world.a, at: date) { context in
            let tag = try DedupeStoreFixture.tag("Steuer", in: context)
            (tag.colorHex, tag.matchModeRaw, tag.matchPattern) = ("#FF0000", "any", "Steuer")
            (tag.mergedIntoID, tag.mergedAt) = (UUID(), date.addingTimeInterval(-6 * Self.minute))
            tag.parent = try DedupeStoreFixture.tag("Eltern", in: context)
            let correspondent = try DedupeStoreFixture.correspondent("Amt", in: context)
            (correspondent.matchModeRaw, correspondent.matchPattern) = ("exact", "Finanzamt")
            (correspondent.mergedIntoID, correspondent.mergedAt) = (UUID(), date.addingTimeInterval(-7 * Self.minute))
            let type = try DedupeStoreFixture.documentType("Bescheid", in: context)
            (type.matchModeRaw, type.matchPattern) = ("regex", "Bescheid.*")
            (type.mergedIntoID, type.mergedAt) = (UUID(), date.addingTimeInterval(-8 * Self.minute))
        }
        try world.export(from: world.a, at: date)
        try world.receive(on: world.b, at: world.day(0.1))
        let onA = try Self.states(world.a)
        let onB = try Self.states(world.b)
        #expect(onA.count == 8)
        #expect(onB == onA)
    }

    /// H3: B's document arrives before its tag: it reads no tag; the tag arrives: it reads the tag, and B has nothing to
    /// export. *Counter-proof (harness):* no resolution of a pending link; the second read fails.
    @Test func h3APendingLinkIsFilledInWhenItsRecordArrives() throws {
        let world = try World()
        defer { world.remove() }
        try world.insert(
            [DedupeSpec("K", token: 1).with { $0.tags = ["Steuer"] }], id: Self.group, on: world.a,
            at: world.day(0.0))
        let tag = Self.tagName("Steuer", on: "A")
        try world.export(from: world.a, at: world.day(0.0), holding: .names([tag]))
        try world.receive(on: world.b, at: world.day(0.1))
        #expect(try Self.rows(world.b)[world.name("K")]?.tags == [])
        #expect(try world.export(from: world.b, at: world.day(0.1)) == 0, "a pending link was sent as nil")

        try world.export(from: world.a, at: world.day(0.2))
        try world.receive(on: world.b, at: world.day(0.3))
        #expect(try Self.rows(world.b)[world.name("K")]?.tags == [MetadataNames.instanceID("Steuer")])
        #expect(try world.export(from: world.b, at: world.day(0.3)) == 0, "B sent back what it received")
        #expect(world.b.pending.isEmpty)
    }

    /// H4: a delete wins. A deletes D, B edits D before it receives the delete: after both sync neither holds D and the
    /// cloud dropped B's update. Then B deletes E and, before B exports, A's update of E reaches B: it is not applied,
    /// and after B's export neither holds E. *Counter-proof (harness):* the cloud applies an update after a delete; D
    /// comes back on A.
    @Test func h4ADeleteWinsAndAnUpdateForALocalDeleteIsNotApplied() throws {
        let world = try World()
        defer { world.remove() }
        let other = UUID(uuidString: "00000000-0000-4000-b000-000000000365")!
        try world.insert([DedupeSpec("D", token: 1)], id: Self.group, on: world.a, at: world.day(0.0))
        try world.insert([DedupeSpec("E", token: 1)], id: other, on: world.a, at: world.day(0.0))
        try world.export(from: world.a, at: world.day(0.0))
        try world.receive(on: world.b, at: world.day(0.1))
        let (d, e) = (world.name("D"), world.name("E"))

        try world.write(on: world.a, at: world.day(1.0)) { context in
            context.delete(try world.row(d, of: world.a, in: context) as Document)
        }
        try world.export(from: world.a, at: world.day(1.0))
        try world.edit(d, on: world.b, at: world.day(1.1)) { document, _ in document.notes = "B" }
        try world.export(from: world.b, at: world.day(1.2))
        for (device, day) in [(world.a, 1.3), (world.b, 1.3)] { try world.receive(on: device, at: world.day(day)) }
        #expect(try Self.rows(world.a)[d] == nil, "D came back on A")
        #expect(try Self.rows(world.b)[d] == nil)
        #expect(world.cloud.droppedByDelete == 1)

        try world.write(on: world.b, at: world.day(2.0)) { context in
            context.delete(try world.row(e, of: world.b, in: context) as Document)
        }
        try world.edit(e, on: world.a, at: world.day(2.1)) { document, _ in document.notes = "A" }
        try world.export(from: world.a, at: world.day(2.1))
        try world.receive(on: world.b, at: world.day(2.2))
        #expect(try Self.rows(world.b)[e] == nil)
        #expect(world.b.counters.updateForLocalDelete == 1)
        try world.export(from: world.b, at: world.day(2.3))
        try world.receive(on: world.a, at: world.day(2.4))
        #expect(try Self.rows(world.a)[e] == nil)
        #expect(world.cloud.droppedByDelete == 1)
        #expect(world.a.counters == SimulatedDevice.Counters() && world.b.counters.overwrittenLocalChange == 0)
    }
}

// MARK: S1 and S1b, two devices that import one folder

extension DedupeTwoDeviceTests {
    /// The `id`s of S1's five documents.
    static func s1Document(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-b000-%012d", 364_000 + number))!
    }

    /// S1's folder: five `done` documents with a real one-page PDF each (so each device makes its own thumbnail), all
    /// dated at the archive's day −30: d1 plain; d2 in two `instanceID`s; d3 with a tag and a correspondent; d4 in two
    /// `instanceID`s with a tag; d5 trashed at day −20.
    static func s1Folder(_ world: World) async throws -> URL {
        let source = try DedupeStoreFixture()
        defer { source.remove() }
        let date = world.day(-30.0)
        let pdfs = Dictionary(uniqueKeysWithValues: (1...5).map { ("d\($0)", TestPDF.make(pages: ["d\($0)"])) })
        func spec(_ label: String, _ document: String, instance: Int) -> DedupeSpec {
            DedupeSpec(label, instance: instance, token: 1).with {
                ($0.createdAt, $0.modifiedAt) = (date, date)
                $0.pdf = pdfs[document] ?? Data()
                $0.contentHash = "hash-\(document)"
                $0.originalFileName = "\(document).pdf"
                $0.title = document
            }
        }
        try source.insert([spec("d1", "d1", instance: 1)], id: s1Document(1))
        try source.insert([spec("d2a", "d2", instance: 2), spec("d2b", "d2", instance: 3)], id: s1Document(2))
        try source.insert(
            [
                spec("d3", "d3", instance: 4).with {
                    $0.tags = ["Steuer"]
                    $0.correspondent = "Amt"
                }
            ], id: s1Document(3))
        try source.insert(
            [spec("d4a", "d4", instance: 5), spec("d4b", "d4", instance: 6)].map { spec in
                spec.with { $0.tags = ["Haus"] }
            },
            id: s1Document(4))
        try source.insert(
            [spec("d5", "d5", instance: 7).with { $0.deletedAt = world.day(-20.0) }], id: s1Document(5))
        return try await ArchiveImportFixtures.archive(of: source.container)
    }

    /// S1's schedule for the world's seed: A and B import the folder at day 0, before either receives anything (pklnx/dokumentum-legacy#381);
    /// by seed each runs or not before its first export; then 6 to 10 seeded steps, each an export of a seeded subset of
    /// one device's records or an import of a seeded subset of its queue in seeded order followed by that device's
    /// runs. Step k is at `stepDay(k)`. Then `rounds` (`nil`: until a round changes nothing, at day 0).
    static func s1Play(_ world: World, stepDay: (Int) -> Double, rounds days: ClosedRange<Int>?) async throws {
        let folder = try await s1Folder(world)
        try await world.importArchive(folder, into: world.a, at: world.day(0.0))
        try world.check("A's archive import")
        try await world.importArchive(folder, into: world.b, at: world.day(0.0))
        try world.check("B's archive import")
        for device in [world.a, world.b] where world.randomBool() {
            try world.run(device, at: world.day(0.0))
            try world.check("\(device.label)'s first run")
        }
        for step in 1...world.randomInt(6...10) {
            let device = world.randomBool() ? world.a : world.b
            let date = world.day(stepDay(step))
            if world.randomBool() {
                try world.export(from: device, at: date, holding: SimulatedHold { _ in world.randomBool() })
            } else {
                try world.receive(
                    on: device, at: date, holding: SimulatedHold { _ in world.randomBool() }, shuffled: true)
                try world.run(device, at: date)
            }
            try world.check("step \(step) on \(device.label)")
        }
        // Full rounds: A exports, B imports and runs, B exports, A imports and runs.
        func round(at date: Date) throws -> Int {
            var changes = try world.export(from: world.a, at: date)
            changes += try world.receive(on: world.b, at: date)
            changes += try world.run(world.b, at: date).count
            changes += try world.export(from: world.b, at: date)
            changes += try world.receive(on: world.a, at: date)
            changes += try world.run(world.a, at: date).count
            try world.check("the round at day \(world.days(date))")
            return changes
        }
        if let days {
            for day in days { _ = try round(at: world.day(Double(day))) }
        } else {
            var quiet = false
            for number in 1...10 where !quiet {
                quiet = try round(at: world.day(0.1 + Double(number) / 1_000)) == 0
            }
            #expect(quiet, "S1: no round was quiet. \(world.trace)")
        }
    }

    /// S1's end on both devices: one row per `id`, the full view's minimal row, as it was imported (seeded); every
    /// deferral count of the last run 0.
    static func s1End(_ world: World, sourceLocation: SourceLocation = #_sourceLocation) throws {
        for device in [world.a, world.b] {
            let rows = try rows(device)
            let groups = Dictionary(grouping: rows.values, by: \.id)
            #expect(
                groups.count == 5 && groups.values.allSatisfy { $0.count == 1 },
                "\(device.label) holds \(rows.keys.sorted()). \(world.trace)", sourceLocation: sourceLocation)
            for (id, kept) in groups {
                let minimal = world.minimalRows(of: id)
                #expect(minimal.count == 1, "\(minimal)", sourceLocation: sourceLocation)
                #expect(
                    kept.map(\.key) == minimal,
                    "\(device.label) kept \(kept.map(\.key)), not \(minimal). \(world.trace)",
                    sourceLocation: sourceLocation)
                #expect(
                    kept.first == minimal.first.flatMap { world.full[$0] }, "a keeper was written to",
                    sourceLocation: sourceLocation)
            }
            let last = world.runs.last { $0.device == device.label }
            #expect(
                last?.report.dedupe.counts.isZero == true,
                "\(device.label): \(String(describing: last?.report.dedupe))",
                sourceLocation: sourceLocation)
        }
    }

    /// S1: two devices that import one folder and delete at once on whatever view they hold (`.noGate`, the worst case
    /// for convergence), in any delivery order, keep the same row, the full view's minimal one, and change nothing
    /// else: the order (`instanceID`, token) is the same everywhere, a minimal row is never deleted, and a delete
    /// addresses one row. Safe without the settle only because importer copies of one folder are equal.
    /// *Counter-proofs:* `Document.init` leaves the token `nil` and the harness does not seed (two rows stay, tied);
    /// `DedupeSnapshot.precedes` by `Key` within an `instanceID` (each device keeps its own copy); the applier deletes
    /// every fetched row of a loser's `instanceID` (the keeper copy goes too).
    @Test(arguments: 0..<30)
    func s1TwoDevicesThatImportOneFolderKeepTheSameRow(seed: Int) async throws {
        let world = try World(seed: UInt64(seed), mode: .noGate)
        defer { world.remove() }
        try await Self.s1Play(world, stepDay: { Double($0) / 1_000 }, rounds: nil)
        try Self.s1End(world)
        // Pass 4 writes in the measured seeds only; `RepairInvariants` reports I5 on some of those writes (pklnx/dokumentum-legacy#408).
        #expect((world.repairWrites > 0) == Self.s1WritingSeeds.contains(seed), "repair writes \(world.repairWrites)")
        let reported = world.runs.flatMap(\.repairViolations).map(\.invariant.rawValue)
        #expect(
            Set(reported) == (Self.s1SeedsWithI5.contains(seed) ? ["i5"] : []),
            "\(world.runs.flatMap(\.repairViolations))")
        try await world.endCheck(World.Expected(repairWrites: nil, noRepairViolations: false))
    }

    /// The S1 seeds in which pass 4 links a blob that arrived before its document to a sibling copy of its `id`
    /// (measured; pklnx/dokumentum-legacy#408). Like every pinned seed here, they rest on the standard library's seeded `shuffle(using:)` and
    /// `random(in:using:)`, whose algorithms are not promised across toolchains: a new Xcode may move them.
    static let s1WritingSeeds: Set<Int> = [14, 24, 27, 28]
    /// The writing seeds whose writes `RepairInvariants` reports as I5 (measured; pklnx/dokumentum-legacy#408).
    static let s1SeedsWithI5: Set<Int> = [14, 24, 28]

    /// S1b: the same set-up and steps with the settle (`.importGate`, seven days), step k on day k/2, then daily rounds
    /// on days 6 to 30. No device deletes from a group earlier than an import that starts seven days after that
    /// device's last change of the group, and the end is S1's: the full view's minimal rows. *Counter-proof:*
    /// `DedupeSettle.plan` keeps the stored `firstSeen` when the fingerprint changes (no restart).
    @Test(arguments: 0..<10)
    func s1WithTheSettleEndsAsAtOnce(seed: Int) async throws {
        let world = try World(seed: UInt64(seed), mode: .importGate)
        defer { world.remove() }
        try await Self.s1Play(world, stepDay: { Double($0) / 2 }, rounds: 6...30)
        #expect(!world.deletes.isEmpty)
        for delete in world.deletes {
            let change = try #require(delete.lastChange, "\(delete.name): no change of its group recorded")
            let start = try #require(delete.importStart, "\(delete.name): deleted without an import")
            let (deleted, imported, changed) = (world.days(delete.at), world.days(start), world.days(change))
            #expect(
                start >= change.addingTimeInterval(DedupeGate.standardSettle),
                "\(delete.device) deleted \(delete.name) at \(deleted) (import \(imported)), changed at \(changed)")
        }
        try Self.s1End(world)
        try await world.endCheck()
    }
}

// MARK: S2 to S6 and S8, the settle's bound on two stores

extension DedupeTwoDeviceTests {
    /// A harness insert of `specs` on `device` at `day` (the rows are made there then).
    static func making(_ specs: @escaping (World) -> [DedupeSpec], on device: String, at day: Double) -> Step {
        Step(day, "\(device) makes rows") { world, date in
            try world.insert(specs(world), id: group, on: world.device(device), at: date)
        }
    }

    /// A user's edit of the row `label` on `device` at `day`; its `modifiedAt` becomes `day`.
    static func editing(
        _ label: String, on device: String, at day: Double, _ change: @escaping (Document, ModelContext) throws -> Void
    ) -> Step {
        Step(day, "\(device) edits \(label)") { world, date in
            try world.edit(world.name(label), on: world.device(device), at: date) { document, context in
                try change(document, context)
                document.modifiedAt = date
            }
        }
    }

    /// The labels of the rows `device` holds.
    static func labels(_ world: World, on device: SimulatedDevice) throws -> Set<String> {
        let rows = try rows(device)
        return Set(world.names.filter { rows[$0.value] != nil }.keys)
    }

    /// S2 and S7's schedule. A imported K(i1, t1, m −30) and L(i2, t1, m −30), equal, at day 0; B made X(i1, t2,
    /// m −0.5) with tag T while offline (it imported the same folder before it synced, pklnx/dokumentum-legacy#381's residual): X is shown for
    /// i1, later than K. A runs at 0.0 (sighting 0.0) and syncs daily 1 to 14; B's exports are held until `heldFor`,
    /// then it exports X and T; B syncs daily from 8.
    static func s2Schedule(heldFor: Double) -> [Step] {
        [
            making(
                { world in
                    [row("X", instance: 1, token: 2, modified: world.day(-0.5)).with { $0.tags = ["T"] }]
                }, on: "B", at: -0.5),
            making(
                { world in
                    [
                        row("K", instance: 1, token: 1, modified: world.day(-30.0)),
                        row("L", instance: 2, token: 1, modified: world.day(-30.0)),
                    ]
                }, on: "A", at: 0.0),
            World.runOnly("A", at: 0.0),
            World.exportOnly("B", at: heldFor),
        ] + World.daily("A", 1...14) + World.daily("B", 8...14)
    }

    /// S2: a row not yet received holds the delete. X was made before A's sighting and is on the server before the
    /// import that would release L (day 7.0), so that import fetches it at the latest and the run after it sees it: X
    /// is `lossy`, L `conflict` (L's entry would merge into an i1 entry that shows T). Six days and 21 hours is the edge
    /// inside the bound. *Counter-proofs:* `DedupeSettle.mayGo` with `importStart >= firstSeen` (A deletes L at day 1);
    /// a settle of six days (A deletes L at day 6.0, before X arrives, for 6 d 21 h).
    @Test(arguments: [6.0, 6.875])
    func s2ARowNotYetReceivedHoldsTheDelete(heldFor: Double) async throws {
        let world = try World()
        defer { world.remove() }
        try await world.play(Self.s2Schedule(heldFor: heldFor))
        #expect(world.deletes.isEmpty, "\(world.trace)")
        for device in [world.a, world.b] { #expect(try Self.labels(world, on: device) == ["K", "L", "X"]) }
        try await world.endCheck()
    }

    /// S3: an edit not yet received holds the delete. K(i1, t1, m −1) and L(i1, t2, m −1+1min), equal, made on A at day
    /// −1 and received by B at −0.9: L is shown and the plan deletes L. B is offline from −0.5; at −0.2 it sets L's notes
    /// (L is B's pick) and exports at 3.0. A runs at 0.0 (sighting 0.0, L still equal) and syncs daily: at day 3 L
    /// arrives, differs and is shown (`conflict`). An edit made before A's sighting and on the server before A's
    /// releasing import reaches A in time. *Counter-proof:* `DedupeSettle.mayGo` with `importStart >= firstSeen`.
    @Test func s3AnEditNotYetReceivedHoldsTheDelete() async throws {
        let world = try World()
        defer { world.remove() }
        try await world.play(
            [
                Self.making(
                    { world in
                        [
                            Self.row("K", instance: 1, token: 1, modified: world.day(-1.0)),
                            Self.row(
                                "L", instance: 1, token: 2, modified: world.day(-1.0).addingTimeInterval(Self.minute)),
                        ]
                    }, on: "A", at: -1.0),
                World.exportOnly("A", at: -1.0),
                World.importOnly("B", at: -0.9),
                Self.editing("L", on: "B", at: -0.2) { document, _ in document.notes = "Neu" },
                World.runOnly("A", at: 0.0),
                World.exportOnly("B", at: 3.0),
            ] + World.daily("A", 1...14) + World.daily("B", 4...14))
        #expect(world.deletes.isEmpty, "\(world.trace)")
        for device in [world.a, world.b] {
            #expect(try Self.labels(world, on: device) == ["K", "L"])
            #expect(try Self.rows(device)[world.name("L")]?.notes == "Neu")
        }
        try await world.endCheck()
    }

    /// S4: a link not yet received holds the delete. K and L as in S3, on both from day −1. At −0.5 B makes tag T and
    /// tags L; it exports L at 1.0 and holds T's record until 3.0. On A at day 1, L with a later date and a pending link
    /// reads no tag, still a subset: the plan still deletes L, and the fingerprint restarts the settle at 1.0. At day 3
    /// T arrives, the link fills in, and L is `lossy`. *Counter-proofs:* `DedupeSettle.mayGo` with
    /// `importStart >= firstSeen` (A deletes L at day 1, before T arrives; T is then on no document); no pending-link
    /// resolution (harness; "A's L holds T from day 3" fails).
    @Test func s4ATagNotYetReceivedHoldsTheDelete() async throws {
        let world = try World()
        defer { world.remove() }
        let tag = Self.tagName("T", on: "B")
        let t = MetadataNames.instanceID("T")
        world.afterStep = { world, step in
            guard step.hasPrefix("A sync"), let l = try Self.rows(world.a)[world.name("L")], let day = world.lastDay
            else { return }
            if day >= 3.0 {
                #expect(l.tags == [t], "A's L at day \(day): \(l.tags)")
            } else if day >= 1.0 {
                #expect(l.tags.isEmpty, "A's L at day \(day): \(l.tags)")
            }
        }
        try await world.play(
            [
                Self.making(
                    { world in
                        [
                            Self.row("K", instance: 1, token: 1, modified: world.day(-1.0)),
                            Self.row(
                                "L", instance: 1, token: 2, modified: world.day(-1.0).addingTimeInterval(Self.minute)),
                        ]
                    }, on: "A", at: -1.0),
                World.exportOnly("A", at: -1.0),
                World.importOnly("B", at: -0.9),
                Self.editing("L", on: "B", at: -0.5) { document, context in
                    document.tags = [try DedupeStoreFixture.tag("T", in: context)]
                },
                World.runOnly("A", at: 0.0),
                World.exportOnly("B", at: 1.0, holding: .names([tag])),
                World.exportOnly("B", at: 3.0),
            ] + World.daily("A", 1...14) + World.daily("B", 4...14))
        #expect(world.deletes.isEmpty, "\(world.trace)")
        for device in [world.a, world.b] {
            #expect(try Self.labels(world, on: device) == ["K", "L"])
            #expect(try Self.rows(device)[world.name("L")]?.tags == [t])
        }
        try await world.endCheck()
    }

    /// S5: a change of any row of the group starts the settle again. A makes K(i1, t1, m 0), L(i1, t2, m 0+1min, equal)
    /// and S(i2, t1, m 0, another title: `conflict`) at 0.0 and runs (sighting 0.0). B receives them at 0.1 and goes
    /// offline; E1 at 1.0 (S's notes), E2 at 2.0 (L's notes, L is B's pick); B exports S at 6.4 and L at 7.4. On A: at
    /// 6.5 S changed, the settle restarts; 7.0 releases nothing (6.5 + 7 > 7.0); at 8.0 L arrives with E2, differs and is
    /// shown (`conflict`). The restart on any row of the group moves the sighting after E2 was made, so E2 falls under
    /// the bound. *Counter-proof:* `DedupePass.perform` fingerprints only the rows the group's operations name (A deletes
    /// L at 7.0; E2 is lost).
    @Test func s5AChangeOfAnyRowStartsTheSettleAgain() async throws {
        let world = try World()
        defer { world.remove() }
        try await world.play(
            [
                Self.making(
                    { world in
                        [
                            Self.row("K", instance: 1, token: 1, modified: world.day(0.0)),
                            Self.row(
                                "L", instance: 1, token: 2, modified: world.day(0.0).addingTimeInterval(Self.minute)),
                            Self.row("S", instance: 2, token: 1, modified: world.day(0.0)).with { $0.title = "Anders" },
                        ]
                    }, on: "A", at: 0.0),
                World.runOnly("A", at: 0.0),
                World.exportOnly("A", at: 0.0),
                World.sync("B", at: 0.1),
                Self.editing("S", on: "B", at: 1.0) { document, _ in document.notes = "E1" },
                Self.editing("L", on: "B", at: 2.0) { document, _ in document.notes = "E2" },
                Step(6.4, "B exports S") { world, date in
                    try world.export(from: world.b, at: date, holding: .allBut([world.name("S")]))
                },
                World.exportOnly("B", at: 7.4),
            ] + World.daily("A", 1...6) + [World.sync("A", at: 6.5)] + World.daily("A", 7...14)
                + World.daily("B", 8...14))
        #expect(world.deletes.isEmpty, "\(world.trace)")
        for device in [world.a, world.b] {
            #expect(try Self.labels(world, on: device) == ["K", "L", "S"])
            let rows = try Self.rows(device)
            #expect(rows[world.name("L")]?.notes == "E2" && rows[world.name("S")]?.notes == "E1")
        }
        try await world.endCheck()
    }

    /// S6: a partial group goes whole. At 0.0 A makes K(i1, t1, m 0, tag T) and L(i2, t1, m 0+1min, tag T: shown for
    /// i2); B made X(i2, t2, m −0.1, no tag: older than K, hidden) before. B exports X at 0.0 holding X's thumbnail
    /// until 3.0; B's imports are held until 11.0 (its own complete view plans the same and would release at day 7). A
    /// imports at 0.0 and runs (sighting 0.0): `L->K, X->K` together (L may go only if no row of i2 stays); at 3.0 the
    /// thumbnail arrives, the fingerprint changes, the settle restarts; at 10.0 L and X go in one save. At no time does
    /// i2 show X without T. *Counter-proof:* `DedupePass.perform` settles per operation and applies only released
    /// operations (L goes alone at 7.0; the oracle reports D4).
    @Test func s6AGroupGoesWhole() async throws {
        let world = try World()
        defer { world.remove() }
        try await world.play(
            [
                Self.making(
                    { world in [Self.row("X", instance: 2, token: 2, modified: world.day(-0.1))] }, on: "B", at: -0.1),
                Self.making(
                    { world in
                        [
                            Self.row("K", instance: 1, token: 1, modified: world.day(0.0)).with { $0.tags = ["T"] },
                            Self.row(
                                "L", instance: 2, token: 1, modified: world.day(0.0).addingTimeInterval(Self.minute)
                            )
                            .with { $0.tags = ["T"] },
                        ]
                    }, on: "A", at: 0.0),
                Step(0.0, "B exports X without its thumbnail") { world, date in
                    try world.export(from: world.b, at: date, holding: .names([world.name("X") + ".thumbnail"]))
                },
                World.sync("A", at: 0.0),
                World.exportOnly("B", at: 3.0),
            ] + World.daily("A", 1...14) + World.daily("B", 11...14))
        let deletes = world.deletes.map { "\($0.name)@\($0.device)\(world.days($0.at))" }
        #expect(deletes.sorted() == ["\(world.name("L"))@A10.0", "\(world.name("X"))@A10.0"], "\(world.trace)")
        let release = try #require(world.runs.first { !$0.deleted.isEmpty })
        #expect(release.report.dedupe.saves == 1, "L and X went in \(release.report.dedupe.saves) saves")
        for device in [world.a, world.b] { #expect(try Self.labels(world, on: device) == ["K"]) }
        try await world.endCheck()
    }

    /// S8's schedule for one seed: a group of 3 to 4 equal rows in 2 instances, made on A at day −1 with seeded tokens
    /// and received by B at −0.9; both run at 0.0 (sightings); during days 0 to 1, 1 to 4 seeded edits, each on the
    /// editing device's pick of a seeded instance (each instance edited on one seeded device; add or remove a tag, set or clear the notes, change the title), each
    /// edit's export held for a seeded 0 to `maxHold` days; both sync daily 1 to 30, holding what is still held.
    static func s8(_ world: World, maxHold: Int) async throws {
        let tags = ["S8a", "S8b"]
        let rowCount = world.randomInt(3...4)
        let instances = [1, 2] + (2..<rowCount).map { _ in world.randomInt(1...2) }
        let tokens = world.shuffled(Array(1...9)).prefix(rowCount)
        let holds = S8Holds()
        func holding(_ device: String, at date: Date) -> SimulatedHold {
            let held = holds.until[device] ?? [:]
            return SimulatedHold { (held[$0] ?? .distantPast) > date }
        }
        var steps: [Step] = [
            Step(-1.0, "A makes the group") { world, date in
                try world.write(on: world.a, at: date) { context in
                    for tag in tags { _ = try DedupeStoreFixture.tag(tag, in: context) }
                }
                try world.insert(
                    zip(instances, tokens).enumerated().map { index, row in
                        Self.row("R\(index)", instance: row.0, token: row.1, modified: date)
                    }, id: Self.group, on: world.a, at: date)
                try world.export(from: world.a, at: date)
            },
            World.importOnly("B", at: -0.9),
            World.runOnly("A", at: 0.0),
            World.runOnly("B", at: 0.0),
        ]
        // Each instance is edited on one device, so no record is edited on both (the cloud's "the later export wins"
        // is not what the case tests): every overwrite counter stays 0.
        let editor = [1: world.randomBool() ? "A" : "B", 2: world.randomBool() ? "A" : "B"]
        for _ in 1...world.randomInt(1...4) {
            let day = Double(world.randomInt(1...95)) / 100
            let instanceNumber = world.randomInt(1...2)
            let device = editor[instanceNumber] ?? "A"
            let kind = world.randomInt(0...2)
            let hold = Double(world.randomInt(0...(maxHold * 24))) / 24
            let choice = world.randomBool()
            steps.append(
                Step(day, "\(device) edits instance \(instanceNumber)") { world, date in
                    let simulated = world.device(device)
                    let rows = try Self.rows(simulated).values.filter { $0.instanceID == instance(instanceNumber) }
                        .sorted { $0.key < $1.key }
                    let copies = rows.map {
                        CopyOrder.Copy(instanceID: $0.instanceID, modifiedAt: $0.modifiedAt, tiebreaker: $0.tiebreaker)
                    }
                    guard let pick = CopyOrder.pick(copies) else { return }
                    let name = rows[pick].key
                    try world.edit(name, on: simulated, at: date) { document, context in
                        switch kind {
                        case 0:
                            let held = Set((document.tags ?? []).map(\.name))
                            if let present = tags.first(where: held.contains), choice {
                                document.tags = (document.tags ?? []).filter { $0.name != present }
                            } else if let missing = tags.first(where: { !held.contains($0) }) {
                                let tag =
                                    try world.row(Self.tagName(missing, on: "A"), of: simulated, in: context)
                                    as DokumentumCore.Tag
                                document.tags = (document.tags ?? []) + [tag]
                            }
                        case 1: document.notes = choice || document.notes.isEmpty ? "n\(day)" : ""
                        default: document.title = "t\(day)"
                        }
                        document.modifiedAt = date
                    }
                    let release = date.addingTimeInterval(hold * 86_400)
                    holds.until[device, default: [:]][name] = max(holds.until[device]?[name] ?? .distantPast, release)
                })
            steps.append(
                Step(day + hold, "\(device) exports an edit") { world, date in
                    try world.export(from: world.device(device), at: date, holding: holding(device, at: date))
                })
        }
        for day in 1...30 {
            for device in ["A", "B"] {
                steps.append(
                    Step(Double(day), "\(device) sync") { world, date in
                        let simulated = world.device(device)
                        try world.receive(on: simulated, at: date)
                        try world.run(simulated, at: date)
                        try world.export(from: simulated, at: date, holding: holding(device, at: date))
                    })
            }
        }
        try await world.play(steps)
    }

    /// S8: random edits on the editing device's pick, exported up to five days late, lose nothing: a change on the
    /// server before the releasing import starts is never lost, whether it was made before or after the sighting (it
    /// arrives before the release, and the group is deferred). The oracle runs after every step. *Counter-proof:*
    /// `DedupeSettle.mayGo` with `importStart >= firstSeen` (violations in some seeds).
    @Test(arguments: 0..<20)
    func s8EditsInsideTheBoundLoseNothing(seed: Int) async throws {
        let world = try World(seed: UInt64(1_000 + seed))
        defer { world.remove() }
        try await Self.s8(world, maxHold: 5)
        try await world.endCheck()
    }

    /// S8's mirror: the same seeds with exports up to ten days late. Whether the oracle faults a seed's end is pinned per
    /// seed as measured, so the case shows it can see a loss. *Counter-proof:* `DedupeSettle.mayGo`, `.importGate`:
    /// `false` (no delete, no violation: the pin fails).
    @Test(arguments: 0..<20)
    func s8EditsBeyondTheBoundAreSeen(seed: Int) async throws {
        let world = try World(seed: UInt64(1_000 + seed))
        defer { world.remove() }
        world.checksEveryStep = false
        try await Self.s8(world, maxHold: 10)
        let found = world.violations()
        #expect(!found.isEmpty == Self.s8MirrorFaulted.contains(seed), "seed \(seed): \(found). \(world.trace)")
        try await world.endCheck(World.Expected(oracleOnFinalRows: false, checksCounters: false))
    }

    /// Until when each device holds the export of each record it edited.
    final class S8Holds {
        var until: [String: [String: Date]] = [:]
    }

    /// The mirror's faulted seeds, as measured (pklnx/dokumentum-legacy#364): 9 of 20. Seeded draws: see `s1WritingSeeds`.
    static let s8MirrorFaulted = [1, 2, 5, 7, 9, 14, 15, 17, 19]
}

// MARK: S7, race (d) and N18, pinned

extension DedupeTwoDeviceTests {
    /// S7: beyond the bound the residual happens. S2's set-up and schedule with B's exports held until `heldFor` (7 d
    /// 2 h, 8 d) after A's sighting: X was made before A's sighting and was not on the server before the releasing
    /// import started, cause (i). A deletes L at the import of 7.0; B receives the delete and holds K and X; the
    /// oracle reports exactly 2 × D4 (L was the row shown for its instance and differs from X in tags; the entry of L
    /// is gone, and X, shown for its keepers' instance, differs from it in tags). *Counter-proof:* a settle of nine
    /// days (no delete at 7.0: the pin fails).
    @Test(arguments: [7.083, 8.0])
    func s7BeyondTheBoundTheResidualHappens(heldFor: Double) async throws {
        let world = try World()
        defer { world.remove() }
        world.checksEveryStep = false
        try await world.play(Self.s2Schedule(heldFor: heldFor))
        #expect(world.deleteDays("A") == [world.name("L"): 7.0], "\(world.trace)")
        #expect(world.deleteDays("B").isEmpty)
        for device in [world.a, world.b] { #expect(try Self.labels(world, on: device) == ["K", "X"]) }
        #expect(world.violationCounts() == ["D4": 2], "\(world.violations())")
        try await world.endCheck(World.Expected(oracleOnFinalRows: false))
    }

    /// Race (d), the main residual (cause (ii)): an edit made after the other device's sighting reaches the server only
    /// after that device's delete, and the delete wins. B makes K(i1, t1, m 0) and L(i1, t2, m 0+1min, equal) at 0.0,
    /// runs (sighting 0.0) and exports; its import of 7.0 releases: B deletes L and exports the delete at 7.02. A
    /// received them at 0.1 (sighting 0.1); at 7.05 A's user sets L's notes (L is A's pick) and A exports at 7.06; A's
    /// next import (7.1) brings the delete. No settle length bounds it. *Counter-proof:* `DedupeSettle.mayGo`,
    /// `.importGate`: `false` (B never deletes: the pin fails).
    @Test func raceDAnEditAfterTheSightingIsLostToTheDelete() async throws {
        let world = try World()
        defer { world.remove() }
        world.checksEveryStep = false
        try await world.play(
            [
                Self.making(
                    { world in
                        [
                            Self.row("K", instance: 1, token: 1, modified: world.day(0.0)),
                            Self.row(
                                "L", instance: 1, token: 2, modified: world.day(0.0).addingTimeInterval(Self.minute)),
                        ]
                    }, on: "B", at: 0.0),
                World.runOnly("B", at: 0.0),
                World.exportOnly("B", at: 0.0),
                World.sync("A", at: 0.1),
                World.sync("B", at: 7.0, exportHolding: nil),
                World.exportOnly("B", at: 7.02),
                Self.editing("L", on: "A", at: 7.05) { document, _ in document.notes = "edit" },
                World.exportOnly("A", at: 7.06),
                World.sync("A", at: 7.1),
                World.sync("B", at: 7.1),
            ] + World.daily("B", 1...6) + World.daily("B", 8...14) + World.daily("A", 1...7) + World.daily("A", 8...14))
        #expect(world.deleteDays("B") == [world.name("L"): 7.0], "\(world.trace)")
        #expect(world.deleteDays("A").isEmpty)
        for device in [world.a, world.b] {
            let rows = try Self.rows(device)
            #expect(Set(rows.keys) == [world.name("K")])
            #expect(!rows.values.contains { $0.notes == "edit" }, "the edit is on a row of \(device.label)")
        }
        #expect(world.violationCounts() == ["D4": 4, "D5": 1], "\(world.violations())")
        try await world.endCheck(World.Expected(droppedByDelete: 1, oracleOnFinalRows: false))
    }

    /// N18's schedule. B makes m(i1, t1, m −1) at −1.0; A makes K(i2, t1, m 0) and L(i3, t1, m 0, tag T) at 0.0 and
    /// exports. B imports at 0.1 and runs (its view m, K, L plans `K->m`, L is `lossy`; sighting 0.1), syncs daily 1 to 7,
    /// releases at its import of 7.1 (B deletes K), then syncs daily 8 to 14. At 0.2 A's user tags K with T (K′) and A
    /// runs (its view K′, L plans `L->K′`; sighting 0.2); A's export of K′ is held until 7.15; A syncs daily 1 to 7,
    /// releases at 7.2 (A deletes L) and syncs daily 8 to 14. With `bExportsFail`, B's exports fail from −1.0 until 7.5
    /// (cause (i)); otherwise B exports after each run.
    static func n18Schedule(bExportsFail: Bool) -> [Step] {
        let bHold: SimulatedHold? = bExportsFail ? .everything : .nothing
        var steps: [Step] = [
            making({ world in [row("m", instance: 1, token: 1, modified: world.day(-1.0))] }, on: "B", at: -1.0),
            making(
                { world in
                    [
                        row("K", instance: 2, token: 1, modified: world.day(0.0)),
                        row("L", instance: 3, token: 1, modified: world.day(0.0)).with { $0.tags = ["T"] },
                    ]
                }, on: "A", at: 0.0),
            World.runOnly("A", at: 0.0),
            World.exportOnly("A", at: 0.0),
            World.sync("B", at: 0.1, exportHolding: bHold),
            editing("K", on: "A", at: 0.2) { document, context in
                document.tags = [try DedupeStoreFixture.tag("T", in: context)]
            },
            World.runOnly("A", at: 0.2),
            World.sync("B", at: 7.1, exportHolding: bHold),
            World.exportOnly("A", at: 7.15),
            World.sync("A", at: 7.2),
        ]
        if bExportsFail {
            steps.insert(World.exportOnly("B", at: -1.0, holding: .everything), at: 1)
            steps.append(World.exportOnly("B", at: 7.5))
        } else {
            steps.insert(World.exportOnly("B", at: -1.0), at: 1)
        }
        for day in 1...14 {
            steps.append(
                Step(Double(day), "B sync") { world, date in
                    try world.receive(on: world.b, at: date)
                    try world.run(world.b, at: date)
                    try world.export(
                        from: world.b, at: date, holding: bExportsFail && day <= 7 ? .everything : .nothing)
                })
            steps.append(
                Step(Double(day), "A sync") { world, date in
                    try world.receive(on: world.a, at: date)
                    try world.run(world.a, at: date)
                    try world.export(from: world.a, at: date, holding: day <= 7 ? .names([world.name("K")]) : .nothing)
                })
        }
        return steps
    }

    /// N18, pinned: three copies m ≺ K ≺ L. Both devices delete correctly on their own views and together lose the edit
    /// and L: B deletes K against m on a view that lacks the edit, A deletes L against K′ on a view that lacks m. It needs
    /// two open causes at once (here B's failing exports, (i), and the edit made after B's sighting, (ii)); both cannot
    /// be (ii). Both end with m only, T on no document; the oracle reports 8 × D4 (for K and for L each: held a tag m
    /// lacks, was the copy shown over m, was the row shown for its instance, its entry is gone); K′ reached the cloud
    /// before B's delete, which then deleted it. *Counter-proof:* a settle of nine days (B restarts at K′'s arrival at
    /// 8.0 before its release: no loss).
    @Test func n18NeedsTwoOpenCausesAndLosesTheEditAndL() async throws {
        let world = try World()
        defer { world.remove() }
        world.checksEveryStep = false
        try await world.play(Self.n18Schedule(bExportsFail: true))
        #expect(world.deleteDays("B") == [world.name("K"): 7.1], "\(world.trace)")
        #expect(world.deleteDays("A") == [world.name("L"): 7.2], "\(world.trace)")
        for device in [world.a, world.b] {
            let rows = try Self.rows(device)
            #expect(Set(rows.keys) == [world.name("m")])
            #expect(rows.values.allSatisfy { $0.tags.isEmpty }, "T is on a document of \(device.label)")
        }
        #expect(world.violationCounts() == ["D4": 8], "\(world.violations())")
        try await world.endCheck(World.Expected(oracleOnFinalRows: false))
    }

    /// N18's control, with one open cause: B's exports work, so m reaches A at its import of 1.0, before A's release, and
    /// A never deletes L (`lossy` against m, the minimal row). B still deletes K at 7.1 and its delete reaches the cloud
    /// then, so A's export of K′ at 7.15 is dropped (race (d): K′ is lost). m and L(T) stay on both; the oracle reports
    /// 4 × D4, all of K's. *Counter-proof:* `DedupePlanner` judges L against every row before it and lets it go if any
    /// keeper passes (A plans `L->K′` from day 1; m's arrival restarts A's settle, so by A's earliest release K′ is gone
    /// and nothing more is lost, which is why the case also pins that A plans nothing).
    @Test func n18WithOneOpenCauseKeepsL() async throws {
        let world = try World()
        defer { world.remove() }
        world.checksEveryStep = false
        try await world.play(Self.n18Schedule(bExportsFail: false))
        #expect(world.deleteDays("A").isEmpty, "\(world.trace)")
        // From m's arrival on, A does not even plan a delete for the group: L and K′ are `lossy` against m.
        let planned = world.runs.filter { $0.device == "A" && world.days($0.at) >= 1.0 }
            .map(\.report.dedupe.counts.settling)
        #expect(!planned.isEmpty && planned.allSatisfy { $0 == 0 }, "A's settling counts from day 1: \(planned)")
        #expect(world.deleteDays("B") == [world.name("K"): 7.1], "\(world.trace)")
        for device in [world.a, world.b] {
            let rows = try Self.rows(device)
            #expect(Set(rows.keys) == [world.name("m"), world.name("L")])
            #expect(rows[world.name("L")]?.tags == [MetadataNames.instanceID("T")])
        }
        #expect(world.violationCounts() == ["D4": 4], "\(world.violations())")
        try await world.endCheck(World.Expected(droppedByDelete: 1, oracleOnFinalRows: false))
    }
}

// MARK: The import gate, not a clock

extension DedupeTwoDeviceTests {
    /// The settle counts from the start of a successful import, not from the clock (second review of pklnx/dokumentum-legacy#407, N1): S2's
    /// rows, A's last import starts at 0.0, then A's imports fail until 9.5 while it runs daily; X reaches the server at
    /// 0.5. No run without a new import releases, and the import of 9.5 brings X, so nothing is deleted.
    /// *Counter-proof:* `DedupeSettle.plan` takes `now` as the import start (A deletes L at day 7).
    @Test func aRunWithoutANewImportReleasesNothing() async throws {
        let world = try World()
        defer { world.remove() }
        var steps: [Step] = [
            Self.making(
                { world in
                    [Self.row("X", instance: 1, token: 2, modified: world.day(-0.5)).with { $0.tags = ["T"] }]
                }, on: "B", at: -0.5),
            Self.making(
                { world in
                    [
                        Self.row("K", instance: 1, token: 1, modified: world.day(-30.0)),
                        Self.row("L", instance: 2, token: 1, modified: world.day(-30.0)),
                    ]
                }, on: "A", at: 0.0),
            World.sync("A", at: 0.0),
            World.exportOnly("B", at: 0.5),
            World.sync("A", at: 9.5),
        ]
        for day in 1...9 { steps.append(World.runOnly("A", at: Double(day))) }
        steps += World.daily("A", 10...20) + World.daily("B", 10...20)
        try await world.play(steps)
        #expect(world.deletes.isEmpty, "\(world.trace)")
        for device in [world.a, world.b] { #expect(try Self.labels(world, on: device) == ["K", "L", "X"]) }
        try await world.endCheck()
    }
}

// MARK: B1, pass 4's wait keeps the kept document's PDF (pklnx/dokumentum-legacy#408)

extension DedupeTwoDeviceTests {
    /// The schedule of the second review of pklnx/dokumentum-legacy#407, B1 (probe P4). B holds two equal copies Y ≺ Z of one `id`, runs at 0.0
    /// (sighting 0.0), exports everything and syncs daily. A is a new device: its first import (6.0) brings Y without its
    /// file and Z's file without Z, pass 4 links Z's file to Y, and A exports Y. A's second import (6.1) brings Y's file
    /// and Z, so A pairs each with its own file again; with `aExportsWait`, A sends that only from its sync of 7.1 on.
    /// B and A then sync daily from 7.0 and 7.1 to 10.
    static func b1Schedule(aExportsWait: Bool) -> [Step] {
        var steps: [Step] = [
            making(
                { world in
                    [
                        row("Y", instance: 1, token: 1, modified: world.day(-1.0)),
                        row("Z", instance: 2, token: 1, modified: world.day(-1.0)),
                    ]
                }, on: "B", at: -1.0),
            World.runOnly("B", at: 0.0),
            World.exportOnly("B", at: 0.0),
            Step(6.0, "A's first import, partial") { world, date in
                let hold = SimulatedHold.names([world.name("Y") + ".file", world.name("Z")])
                try world.receive(on: world.a, at: date, holding: hold)
                try world.run(world.a, at: date)
                try world.export(from: world.a, at: date)
            },
            Step(6.1, "A's second import") { world, date in
                try world.receive(on: world.a, at: date)
                try world.run(world.a, at: date)
                if !aExportsWait { try world.export(from: world.a, at: date) }
            },
        ]
        steps += World.daily("B", 1...5)
        for day in 7...10 {
            steps.append(World.sync("B", at: Double(day)))
            steps.append(World.sync("A", at: Double(day) + 0.1))
        }
        return steps
    }

    /// B1 with pass 4's wait (pklnx/dokumentum-legacy#408): A's first import brings Y without its file and Z's file without Z. Pass 4 could link
    /// Z's file to Y, but on a store that syncs it waits for the settle; A's second import brings Z with its own file
    /// before the wait ends. So nothing is relinked on either device, B deletes Z at 7.0 with Z's own blobs, and Y keeps
    /// its own PDF on both devices, with A's re-pairing sent before B's release (`aExportsWait: false`, the control of
    /// pklnx/dokumentum-legacy#407) or after it (`true`, the schedule that lost the PDF before pklnx/dokumentum-legacy#408). *Counter-proofs:* without the wait
    /// (`RepairRun` passes `nil` as `relinkable`) the `true` schedule loses the PDF on both devices (`file == nil`,
    /// `[0, 1, 1]`, D3 on each device's rows); with fix A alone (the link identities in the fingerprint, no wait) B
    /// deletes nothing by day 10.
    @Test(arguments: [true, false])
    func b1AnEarlyBlobWaitsAndTheKeptPDFStays(aExportsWait: Bool) async throws {
        let world = try World()
        defer { world.remove() }
        world.checksEveryStep = false
        try await world.play(Self.b1Schedule(aExportsWait: aExportsWait))
        #expect(world.deleteDays("B") == [world.name("Z"): 7.0], "\(world.trace)")
        for device in [world.a, world.b] {
            let documents = try ModelContext(device.fixture.container).fetch(FetchDescriptor<Document>())
            #expect(documents.map { device.name(of: $0.persistentModelID) } == [world.name("Y")])
            #expect(
                documents.allSatisfy { $0.file != nil && $0.file?.pdfData?.count == $0.fileSize },
                "\(device.label): the kept document lost its PDF")
            #expect(try device.fixture.blobCounts() == [1, 1, 1], "\(device.label)")
        }
        #expect(world.violations().isEmpty, "\(world.violations())")
        try await world.endCheck()
    }

    // MARK: Seed 144: an early relink that never reaches the other device

    /// Probe P2 of the plan of pklnx/dokumentum-legacy#408 (seed 144 of B1's family), written out. B holds Y ≺ Z, settled since 0.0. A's first
    /// import (6.0) brings Z with its file and Y's file, text and thumbnail, but not Y and not Z's text and thumbnail; A's
    /// exports wait until 8.1. B releases at 7.0 and deletes Z with its own blobs. A receives that delete at 7.4 (Y still
    /// held). Without the wait A's pass 4 linked Y's text and thumbnail to Z at 6.0, A's cascade then took them with Z,
    /// and A sent those deletes at 8.1: Y lost them on both devices. No fingerprint can see it: the relink never reached
    /// B. With the wait A links nothing, and Y keeps every blob on both devices.
    static func b1bSchedule() -> [Step] {
        var steps: [Step] = [
            making(
                { world in
                    [
                        row("Y", instance: 1, token: 1, modified: world.day(-1.0)),
                        row("Z", instance: 2, token: 1, modified: world.day(-1.0)),
                    ]
                }, on: "B", at: -1.0),
            World.runOnly("B", at: 0.0),
            World.exportOnly("B", at: 0.0),
            Step(6.0, "A's first import, without Y and Z's text and thumbnail") { world, date in
                let hold = SimulatedHold.names([
                    world.name("Y"), world.name("Z") + ".text", world.name("Z") + ".thumbnail",
                ])
                try world.receive(on: world.a, at: date, holding: hold)
                try world.run(world.a, at: date)
            },
            World.sync("B", at: 7.0),
            Step(7.4, "A's import of Z's delete, Y still held") { world, date in
                let hold = SimulatedHold.names([world.name("Y"), world.name("Z") + ".thumbnail"])
                try world.receive(on: world.a, at: date, holding: hold)
                try world.run(world.a, at: date)
            },
        ]
        steps += World.daily("B", 1...5)
        for day in 8...12 {
            steps.append(World.sync("B", at: Double(day)))
            steps.append(World.sync("A", at: Double(day) + 0.1))
        }
        return steps
    }

    /// Pinned: Y keeps its file, thumbnail and text on both devices, and pass 4 writes nothing. *Counter-proofs:* without
    /// the wait Y loses its text and thumbnail on both devices; with fix A alone the same loss.
    @Test func b1bAFreshDeviceLinksNothingEarlyAndCascadesNothingOfTheKeeper() async throws {
        let world = try World()
        defer { world.remove() }
        world.checksEveryStep = false
        try await world.play(Self.b1bSchedule())
        #expect(world.deleteDays("B") == [world.name("Z"): 7.0], "\(world.trace)")
        for device in [world.a, world.b] {
            let documents = try ModelContext(device.fixture.container).fetch(FetchDescriptor<Document>())
            #expect(documents.map { device.name(of: $0.persistentModelID) } == [world.name("Y")], "\(world.trace)")
            #expect(
                documents.allSatisfy { $0.file != nil && $0.thumbnail != nil && $0.text != nil },
                "\(device.label): the kept document lost a blob. \(world.trace)")
            #expect(try device.fixture.blobCounts() == [1, 1, 1], "\(device.label)")
        }
        try await world.endCheck()
    }

    // MARK: A stray blob and an arriving copy

    /// Probe P4 of the plan of pklnx/dokumentum-legacy#408 (B1 of its review). B holds Y and H of one `id`; at -0.5 B unlinks H's file and
    /// deletes H, so H's file stays as a stray unlinked file of the `id`, with no free document (Y has its file). Both
    /// devices sync daily. At 10.0 A makes a copy Z of the group and exports it without its file, which A sends only from
    /// 12.0 on; B imports Z at 10.3. Z is free from then on, but its own file is on its way: pass 4 must not take the
    /// stray file for it. `yInstance` 1 keeps Y (Y ≺ Z), 3 keeps Z.
    static func b1cSchedule(yInstance: Int) -> [Step] {
        var steps: [Step] = [
            making(
                { world in
                    [
                        row("Y", instance: yInstance, token: 1, modified: world.day(-1.0)),
                        row("H", instance: 4, token: 4, modified: world.day(-1.0)),
                    ]
                }, on: "B", at: -1.0),
            Step(-0.5, "B unlinks H's file and deletes H") { world, date in
                try world.write(on: world.b, at: date) { context in
                    let h: Document = try world.row(world.name("H"), of: world.b, in: context)
                    h.file = nil
                    context.delete(h)
                }
            },
            World.runOnly("B", at: 0.0),
            World.exportOnly("B", at: 0.0),
            making(
                { world in [row("Z", instance: 2, token: 2, modified: world.day(-1.0))] }, on: "A", at: 10.0),
            Step(10.0, "A runs and exports Z without its file") { world, date in
                try world.run(world.a, at: date)
                try world.export(from: world.a, at: date, holding: .names([world.name("Z") + ".file"]))
            },
            World.sync("B", at: 10.3),
            World.sync("A", at: 10.5, exportHolding: SimulatedHold { $0.hasSuffix(".file") }),
            World.sync("B", at: 11.0),
            World.sync("A", at: 11.1, exportHolding: SimulatedHold { $0.hasSuffix(".file") }),
        ]
        for day in 1...9 {
            steps.append(World.sync("B", at: Double(day)))
            steps.append(World.sync("A", at: Double(day) + 0.1))
        }
        for day in 12...30 {
            steps.append(World.sync("B", at: Double(day)))
            steps.append(World.sync("A", at: Double(day) + 0.1))
        }
        return steps
    }

    /// Pinned: no pass-4 write; the kept row links its own file on both devices, and the stray file stays unlinked
    /// (`[2, 1, 1]`). *Counter-proof:* a sighting from "a present document" (rev 1 of the plan: every unlinked blob whose
    /// `documentID` names a present document, with a constant fingerprint): B links the stray file to Z at 10.3.
    @Test(arguments: [1, 3])
    func b1cAStrayBlobIsNotLinkedToAnArrivingCopy(yInstance: Int) async throws {
        let world = try World(seed: 2)
        defer { world.remove() }
        world.checksEveryStep = false
        try await world.play(Self.b1cSchedule(yInstance: yInstance))
        let kept = yInstance == 1 ? world.name("Y") : world.name("Z")
        #expect(world.deletes.count == 1, "\(world.trace)")
        for device in [world.a, world.b] {
            let documents = try ModelContext(device.fixture.container).fetch(FetchDescriptor<Document>())
            #expect(documents.map { device.name(of: $0.persistentModelID) } == [kept], "\(world.trace)")
            #expect(
                documents.allSatisfy { document in
                    document.file.flatMap { device.name(of: $0.persistentModelID) } == kept + ".file"
                }, "\(device.label): the kept row does not link its own file. \(world.trace)")
            #expect(try device.fixture.blobCounts() == [2, 1, 1], "\(device.label)")
        }
        try await world.endCheck(World.Expected(strayFiles: 1))
    }

    // MARK: A new copy of the same instance

    /// Delta review dB1 of the plan of pklnx/dokumentum-legacy#408 (its probe `pickChange`). B holds Y (instance 1, token 2) without its file for
    /// good, and a stray file of its `id` (H's, H deleted at -0.5): Y is free from B's run at 0.0. At 3.0 A makes W, a
    /// copy of instance 1 with token 1, and exports it without its file, which A sends only from 9.0 on; B imports W at
    /// 3.3, where W becomes the pick of instance 1. The free set still reads `{1}`, but the rows of the `id` changed, so
    /// the wait starts again, and W's own file arrives before it ends.
    static func b1dSchedule() -> [Step] {
        var steps: [Step] = [
            making(
                { world in
                    [
                        row("Y", instance: 1, token: 2, modified: world.day(-1.0)).with { $0.file = false },
                        row("H", instance: 4, token: 4, modified: world.day(-1.0)),
                    ]
                }, on: "B", at: -1.0),
            Step(-0.5, "B unlinks H's file and deletes H") { world, date in
                try world.write(on: world.b, at: date) { context in
                    let h: Document = try world.row(world.name("H"), of: world.b, in: context)
                    h.file = nil
                    context.delete(h)
                }
            },
            World.runOnly("B", at: 0.0),
            World.exportOnly("B", at: 0.0),
            making({ world in [row("W", instance: 1, token: 1, modified: world.day(-1.0))] }, on: "A", at: 3.0),
        ]
        let held = { (world: World) in SimulatedHold { $0 == world.name("W") + ".file" } }
        for day in 1...20 {
            let at = Double(day) + 0.1
            steps.append(World.sync("B", at: Double(day)))
            steps.append(
                Step(at, "A sync") { world, date in
                    try world.receive(on: world.a, at: date)
                    try world.run(world.a, at: date)
                    try world.export(from: world.a, at: date, holding: at < 9.0 ? held(world) : .nothing)
                })
        }
        steps.append(
            Step(3.0, "A exports W without its file") { world, date in
                try world.export(from: world.a, at: date, holding: held(world))
            })
        steps.append(World.sync("B", at: 3.3))
        return steps
    }

    /// Pinned: no pass-4 write; W links its own file on both devices; the stores end equal (Y without a file, the stray
    /// file unlinked: the group is never reduced, as N6 accepts). *Counter-proof:* the relink fingerprint by `instanceID`
    /// only (rev 2 of the plan, no row identities): B links the stray file to W at 7.0.
    @Test func b1dANewCopyOfTheSameInstanceIsNotGuessedAt() async throws {
        let world = try World(seed: 3)
        defer { world.remove() }
        world.checksEveryStep = false
        try await world.play(Self.b1dSchedule())
        #expect(world.deletes.isEmpty, "\(world.trace)")
        for device in [world.a, world.b] {
            let documents = try ModelContext(device.fixture.container).fetch(FetchDescriptor<Document>())
            let files = Dictionary(
                uniqueKeysWithValues: documents.map { document in
                    (
                        device.name(of: document.persistentModelID) ?? "?",
                        document.file.flatMap { device.name(of: $0.persistentModelID) } ?? "-"
                    )
                })
            #expect(files == [world.name("Y"): "-", world.name("W"): world.name("W") + ".file"], "\(device.label)")
            #expect(try device.fixture.blobCounts() == [2, 2, 2], "\(device.label)")
        }
        try await world.endCheck(World.Expected(documentsWithoutFile: 1, strayFiles: 1))
    }

    // MARK: B1's family

    /// Probe P1 of the plan of pklnx/dokumentum-legacy#408, as the probe played it: B holds two equal copies Y ≺ Z, of two `instanceID`s or
    /// (`sameInstance`) of one with two tokens, settled since 0.0. A is new: at 6.0 it imports a seeded subset in a seeded
    /// order, runs and exports a seeded subset; two to six seeded steps until 6.9 (a device exports a seeded subset, or
    /// imports one and runs); B syncs at 7.0; two to six seeded steps until 7.6; then both sync daily to 25. The counts
    /// of the seeded steps are drawn from the world's generator before the schedule plays.
    static func playB1Family(_ world: World, sameInstance: Bool) async throws {
        var steps: [Step] = [
            making(
                { world in
                    [
                        row("Y", instance: 1, token: 1, modified: world.day(-1.0)),
                        row("Z", instance: sameInstance ? 1 : 2, token: 2, modified: world.day(-1.0)),
                    ]
                }, on: "B", at: -1.0),
            World.runOnly("B", at: 0.0),
            World.exportOnly("B", at: 0.0),
        ]
        steps += World.daily("B", 1...5)
        steps.append(
            Step(6.0, "A's first import") { world, date in
                try world.receive(
                    on: world.a, at: date, holding: SimulatedHold { _ in world.randomBool() }, shuffled: true)
                try world.run(world.a, at: date)
                try world.export(from: world.a, at: date, holding: SimulatedHold { _ in world.randomBool() })
            })
        func seeded(_ index: Int, at day: Double) -> Step {
            Step(day, "seeded step \(index)") { world, date in
                let device = world.randomBool() ? world.a : world.b
                if world.randomBool() {
                    try world.export(from: device, at: date, holding: SimulatedHold { _ in world.randomBool() })
                } else {
                    try world.receive(
                        on: device, at: date, holding: SimulatedHold { _ in world.randomBool() }, shuffled: true)
                    try world.run(device, at: date)
                }
            }
        }
        let before = world.randomInt(2...6)
        for index in 1...before { steps.append(seeded(index, at: 6.0 + Double(index) * 0.9 / Double(before + 1))) }
        steps.append(World.sync("B", at: 7.0))
        let after = world.randomInt(2...6)
        for index in 1...after {
            steps.append(seeded(10 + index, at: 7.0 + Double(index) * 0.6 / Double(after + 1)))
        }
        for day in 8...25 {
            steps.append(World.sync("B", at: Double(day)))
            steps.append(World.sync("A", at: Double(day) + 0.1))
        }
        try await world.play(steps)
    }

    /// The seeds: `0..<20`, and those where pass 4 without the wait, or the shorter wait of one import, lost a blob of
    /// the kept document in the planner's 200 runs per shape.
    static let b1FamilySeeds = Array(0..<20) + [28, 39, 52, 112, 129, 140, 144, 149, 182]

    /// Pinned for both copy shapes: the default end check (one file, thumbnail and text per document, no orphan, both
    /// stores equal, the oracle on each device's rows) and no pass-4 write. Pass 4 writes nothing here, so the case does
    /// not depend on pass 4's order. *Counter-proof:* without the wait the case fails (seed 144 loses Y's text and
    /// thumbnail in both shapes; others lose the PDF in the "other" shape). Not seed by seed: without the wait the
    /// outcome of the "same" shape varies between runs (random blob `instanceID`s, the importer's clock).
    @Test(arguments: b1FamilySeeds)
    func b1FamilyKeepsEveryBlob(seed: Int) async throws {
        for sameInstance in [false, true] {
            let world = try World(seed: UInt64(seed))
            defer { world.remove() }
            world.checksEveryStep = false
            try await Self.playB1Family(world, sameInstance: sameInstance)
            for device in [world.a, world.b] {
                let documents = try ModelContext(device.fixture.container).fetch(FetchDescriptor<Document>())
                #expect(documents.count == 1, "seed \(seed), same \(sameInstance): not reduced on \(device.label)")
            }
            try await world.endCheck()
        }
    }
}
