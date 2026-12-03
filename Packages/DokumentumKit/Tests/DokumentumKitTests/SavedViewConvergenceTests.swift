import DokumentumKit
import Foundation
import Testing

/// Saved views on two devices (pklnx/dokumentum-legacy#15, V4): each replica creates, renames, moves and deletes views on its own, as
/// `SavedViewEditor` does (a rename writes `name`, a move `sortOrder` of the views `SavedViewOrder.move` names), and
/// then both exchange their records, merged per field with the last writer winning, as the CloudKit mirroring does. A
/// date that arrives on the other device is cut to the millisecond; a deletion wins over an edit. Seeded, 500 rounds,
/// the same on every run.
struct SavedViewConvergenceTests {
    /// A field with the logical time and replica of its last write.
    struct Stamped<Value: Equatable>: Equatable {
        var value: Value
        var time: Int
        var replica: Int

        /// The later write wins; equal times (never here, the clock is shared) by the replica.
        func merged(with other: Stamped) -> Stamped {
            (time, replica) >= (other.time, other.replica) ? self : other
        }
    }

    struct View: Equatable {
        var createdAt: Date
        var name: Stamped<String>
        var sortOrder: Stamped<Int>
    }

    struct Replica {
        let number: Int
        var views: [UUID: View] = [:]
        var deleted: Set<UUID> = []

        var entries: [SavedViewOrder.Entry] {
            views.map {
                SavedViewOrder.Entry(
                    instanceID: $0.key, sortOrder: $0.value.sortOrder.value, createdAt: $0.value.createdAt)
            }
        }

        var order: [UUID] { SavedViewOrder.sorted(entries).map(\.instanceID) }
    }

    /// How two replicas merge a record both have: per field (the mirroring), or as a whole (the counter-proof's
    /// mutation, `perRecord`).
    static let perRecord = false

    /// `from`'s records into `into`: a new one arrives with its date cut to the millisecond; one both have merges per
    /// field; a deletion on either side removes it on both.
    static func send(_ from: Replica, into: inout Replica) {
        into.deleted.formUnion(from.deleted)
        for (id, view) in from.views where !into.deleted.contains(id) {
            if let mine = into.views[id] {
                if perRecord {
                    let newer = max(view.name.time, view.sortOrder.time) > max(mine.name.time, mine.sortOrder.time)
                    into.views[id] =
                        newer ? View(createdAt: mine.createdAt, name: view.name, sortOrder: view.sortOrder) : mine
                } else {
                    into.views[id] = View(
                        createdAt: mine.createdAt, name: mine.name.merged(with: view.name),
                        sortOrder: mine.sortOrder.merged(with: view.sortOrder))
                }
            } else {
                let cut = (view.createdAt.timeIntervalSince1970 * 1_000).rounded(.down) / 1_000
                into.views[id] = View(
                    createdAt: Date(timeIntervalSince1970: cut), name: view.name, sortOrder: view.sortOrder)
            }
        }
        for id in into.deleted { into.views[id] = nil }
    }

    struct Simulation {
        var generator: SeededGenerator
        var replicas = [Replica(number: 0), Replica(number: 1)]
        var time = 0
        var created: Set<UUID> = []
        var deleted: Set<UUID> = []
        var nextID = 1
        /// Today's millisecond; creations within one round share it, with different sub-millisecond parts.
        var millisecond = 1_794_571_200_000.0

        init(seed: Int) { generator = SeededGenerator(seed: seed) }

        mutating func tick() -> Int {
            time += 1
            return time
        }

        mutating func create(on replica: Int) {
            let id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", nextID))!
            nextID += 1
            let time = tick()
            // Within the round's millisecond, below its last microsecond (`SavedViewOrder.milliseconds`).
            let fraction = Double(Int.random(in: 0..<900, using: &generator)) / 1_000
            let order = SavedViewOrder.appended(after: replicas[replica].entries)
            replicas[replica].views[id] = View(
                createdAt: Date(timeIntervalSince1970: (millisecond + fraction) / 1_000),
                name: Stamped(value: "view \(id.uuidString.suffix(4))", time: time, replica: replica),
                sortOrder: Stamped(value: order, time: time, replica: replica))
            created.insert(id)
        }

        mutating func rename(_ id: UUID, on replica: Int, to name: String) {
            let time = tick()
            replicas[replica].views[id]?.name = Stamped(value: name, time: time, replica: replica)
        }

        /// The numbers `SavedViewOrder.move` gives, written as `SavedViewEditor.move` writes them.
        mutating func move(_ id: UUID, on replica: Int, to index: Int) {
            let numbers = SavedViewOrder.move(id, to: index, in: replicas[replica].entries)
            let time = tick()
            for (moved, number) in numbers where replicas[replica].views[moved]?.sortOrder.value != number {
                replicas[replica].views[moved]?.sortOrder = Stamped(value: number, time: time, replica: replica)
            }
        }

        mutating func delete(_ id: UUID, on replica: Int) {
            replicas[replica].views[id] = nil
            replicas[replica].deleted.insert(id)
            deleted.insert(id)
        }

        mutating func randomOperation(on replica: Int) {
            let ids = replicas[replica].order
            let choice = ids.isEmpty ? 0 : Int.random(in: 0..<10, using: &generator)
            switch choice {
            case 0...2: create(on: replica)
            case 3...4: rename(ids.randomElement(using: &generator)!, on: replica, to: "renamed \(tick())")
            case 5...8:
                move(
                    ids.randomElement(using: &generator)!, on: replica,
                    to: Int.random(in: -1...ids.count, using: &generator))
            default:
                // Deletions are rarer, so the list grows.
                if Int.random(in: 0..<3, using: &generator) == 0 {
                    delete(ids.randomElement(using: &generator)!, on: replica)
                }
            }
        }

        mutating func sync() {
            var first = replicas[0]
            var second = replicas[1]
            SavedViewConvergenceTests.send(replicas[1], into: &first)
            SavedViewConvergenceTests.send(replicas[0], into: &second)
            replicas = [first, second]
        }
    }

    @Test func bothDevicesConverge() {
        var simulation = Simulation(seed: 15)
        var renameAndMoveRounds = 0
        for round in 1...500 {
            simulation.millisecond += Double(Int.random(in: 0..<3, using: &simulation.generator))
            for replica in [0, 1] {
                for _ in 0..<Int.random(in: 0...3, using: &simulation.generator) {
                    simulation.randomOperation(on: replica)
                }
            }
            // On some rounds both devices create a view from the same highest number in the same millisecond: equal
            // numbers, ordered by the tie-break alone.
            if round % 7 == 0 {
                simulation.create(on: 0)
                simulation.create(on: 1)
            }
            // A rename on one device and a move of the same view on the other.
            var expectation: (id: UUID, name: String, sortOrder: Int)?
            let shared = simulation.replicas[0].order.filter { simulation.replicas[1].views[$0] != nil }
            if round % 3 == 0, shared.count >= 2, let id = shared.randomElement(using: &simulation.generator) {
                let name = "round \(round)"
                simulation.rename(id, on: 0, to: name)
                let order = simulation.replicas[1].order
                let position = order.firstIndex(of: id) ?? 0
                simulation.move(id, on: 1, to: position == 0 ? order.count - 1 : 0)
                // The move wrote the view's number (always, as it changes its place).
                if let moved = simulation.replicas[1].views[id]?.sortOrder, moved.time == simulation.time {
                    expectation = (id, name, moved.value)
                }
            }

            simulation.sync()

            let (first, second) = (simulation.replicas[0], simulation.replicas[1])
            // Both sidebars give the same order.
            #expect(first.order == second.order, "round \(round)")
            // No view is lost that was not deleted, and no deleted one comes back.
            let alive = simulation.created.subtracting(simulation.deleted)
            #expect(Set(first.views.keys) == alive, "round \(round)")
            #expect(Set(second.views.keys) == alive, "round \(round)")
            // Every field is the same on both.
            for (id, view) in first.views {
                #expect(second.views[id]?.name == view.name, "round \(round)")
                #expect(second.views[id]?.sortOrder == view.sortOrder, "round \(round)")
            }
            // A rename and a move of the same view both survive.
            if let expectation {
                renameAndMoveRounds += 1
                for replica in simulation.replicas {
                    #expect(replica.views[expectation.id]?.name.value == expectation.name, "round \(round)")
                    #expect(replica.views[expectation.id]?.sortOrder.value == expectation.sortOrder, "round \(round)")
                }
            }
        }
        // The rounds above did happen.
        #expect(renameAndMoveRounds > 100)
        #expect(simulation.created.count > 300)
    }
}
