import DokumentumKit
import Foundation
import Testing

/// pklnx/dokumentum-legacy#16, part 1b (plan §1 and Tests, D3): two devices with their own clocks and sightings, one document that syncs,
/// the restore cutoff (`TrashRetention.isExpired`) and the purge's rule (`TrashPurgeRules`, with the import gate).
/// A restore made before expiry and delivered within the 7-day grace minus the clock difference is never lost; a
/// document nobody restores is purged on both; a slow clock on the trashing device never shortens the other's 37
/// days; a restore after expiry is refused; and a skew larger than 7 days loses a late offline restore (the
/// documented residual, N1).
struct TrashTwoDeviceSimulationTests {
    static let hour: TimeInterval = 3_600
    static let day: TimeInterval = 86_400
    /// −48 h to +48 h in 24-hour steps.
    static let skews: [TimeInterval] = [-48, -24, 0, 24, 48].map { $0 * hour }

    /// (a) B restores at the last hour before its own expiry, while offline for `offline` days, and exports when it
    /// comes back online. Whenever that is within 7 days minus the clock difference, A never purges the document,
    /// and it ends restored on both. Counter-proof: no grace (purge at expiry), and these cases lose the restore.
    @Test func aRestoreDeliveredWithinTheGraceIsNeverPurged() {
        var cases = 0
        for skewA in Self.skews {
            for skewB in Self.skews {
                let slack = 7 * Self.day - max(0, skewA - skewB)
                for offline in stride(from: 0, through: 6 * Self.day, by: Self.day) where offline < slack {
                    var simulation = TrashSimulation(skewA: skewA, skewB: skewB)
                    let restoreAt = simulation.lastHourBeforeExpiryOnB()
                    simulation.bOffline = Self.hour..<(restoreAt + offline + Self.hour)
                    simulation.bRestoresAt = restoreAt
                    let outcome = simulation.run(days: 60)
                    let label =
                        "skew A \(skewA / Self.hour) h, B \(skewB / Self.hour) h, offline \(offline / Self.day) d"
                    #expect(outcome.restored, "\(label): \(outcome)")
                    #expect(!outcome.lost, "\(label): \(outcome)")
                    #expect(outcome.purgedAt == [nil, nil], "\(label): \(outcome)")
                    #expect(outcome.final == [.live, .live], "\(label): \(outcome)")
                    cases += 1
                }
            }
        }
        #expect(cases > 100)
    }

    /// (b) Nobody restores, both online: each device purges at the end of the first import that starts at least an
    /// hour after its own purge time, never before 37 days of real time, and the document is gone on both.
    @Test func aDocumentNobodyRestoresIsPurgedOnBoth() throws {
        for skewA in Self.skews {
            for skewB in Self.skews {
                var simulation = TrashSimulation(skewA: skewA, skewB: skewB)
                let outcome = simulation.run(days: 60)
                let label = "skew A \(skewA / Self.hour) h, B \(skewB / Self.hour) h"
                #expect(outcome.final == [.gone, .gone], "\(label): \(outcome)")
                let purgedOnA = try #require(outcome.purgedAt[0], "\(label): A never purged, \(outcome)")
                // A trashed it and saw it at once: purge time 37 days, the gate one hour later, imports hourly.
                #expect(purgedOnA == 37 * Self.day + Self.hour, "\(label): \(outcome)")
                if let purgedOnB = outcome.purgedAt[1] {
                    #expect(purgedOnB >= 37 * Self.day + Self.hour, "\(label): \(outcome)")
                }
                #expect(!outcome.lost)
            }
        }
    }

    /// (c) The trashing device's clock runs a year behind: its `deletedAt` is a year old when B first sees it. B keeps
    /// the document 37 days of its own time from that sighting. Counter-proof: drop the sighting, and B purges at
    /// its first import.
    @Test func aSlowClockOnTheTrashingDeviceDoesNotShortenTheOthersDays() throws {
        var simulation = TrashSimulation(skewA: -365 * Self.day, skewB: 0)
        simulation.aImports = false
        let outcome = simulation.run(days: 60)
        let purgedOnB = try #require(outcome.purgedAt[1], "\(outcome)")
        #expect(purgedOnB == 37 * Self.day + Self.hour, "\(outcome)")
        #expect(outcome.final[1] == .gone)
    }

    /// (d) B cannot restore once its own expiry has passed: the restore is refused and the document is purged.
    /// Counter-proof: let the restore ignore expiry.
    @Test func noRestoreAfterExpiry() {
        for skewB in Self.skews {
            var simulation = TrashSimulation(skewA: 0, skewB: skewB)
            simulation.bRestoresAt = simulation.lastHourBeforeExpiryOnB() + Self.hour
            let outcome = simulation.run(days: 60)
            #expect(outcome.refused, "skew B \(skewB / Self.hour) h: \(outcome)")
            #expect(!outcome.restored, "skew B \(skewB / Self.hour) h: \(outcome)")
            #expect(outcome.final == [.gone, .gone], "skew B \(skewB / Self.hour) h: \(outcome)")
        }
    }

    /// (e) The residual: with B's clock more than 7 days behind A's (A 8 days ahead, or B 8 days behind), B's cutoff
    /// lies after A's purge time. A restore B makes offline just before its cutoff and delivers a day later is lost:
    /// the document is purged on A and the purge reaches B. With the skew the other way, the same restore is safe.
    @Test func aSkewLargerThanTheGraceLosesALateOfflineRestore() {
        for (skewA, skewB, lost) in [(8 * Self.day, 0, true), (0, -8 * Self.day, true), (-8 * Self.day, 0, false)] {
            var simulation = TrashSimulation(skewA: skewA, skewB: skewB)
            let restoreAt = simulation.lastHourBeforeExpiryOnB()
            simulation.bOffline = Self.hour..<(restoreAt + Self.day)
            simulation.bRestoresAt = restoreAt
            let outcome = simulation.run(days: 60)
            let label = "skew A \(skewA / Self.day) d, B \(skewB / Self.day) d"
            #expect(outcome.restored, "\(label): \(outcome)")
            #expect(outcome.lost == lost, "\(label): \(outcome)")
            #expect(outcome.final == (lost ? [.gone, .gone] : [.live, .live]), "\(label): \(outcome)")
        }
    }
}

/// Two devices, A (index 0) and B (index 1), one document that A trashes at real time 0. Real time advances in steps
/// of one hour; device `i`'s clock is `start + t + skew[i]`. Every hour each online device imports: it applies what
/// the other device exported before then, in order, then runs the purge with the import gate (`.importGate`), its
/// own sightings and that import's start. A change is exported when it is made, or, made offline, when the device
/// comes online. A purge is a record deletion: a restore that meets it (in either order) is lost, as CloudKit's
/// delete-against-modify outcome (pklnx/dokumentum-legacy#155's C4, T-C) is not assumed to save it.
struct TrashSimulation {
    enum State: Equatable, CustomStringConvertible {
        case live
        case trashed(Date)
        case gone

        var description: String {
            switch self {
            case .live: "live"
            case .trashed: "trashed"
            case .gone: "gone"
            }
        }
    }

    struct Outcome: CustomStringConvertible {
        var restored = false
        var refused = false
        var lost = false
        /// The real time each device purged, if it did.
        var purgedAt: [TimeInterval?] = [nil, nil]
        var final: [State] = []

        var description: String {
            "restored \(restored), refused \(refused), lost \(lost), purged at "
                + "\(purgedAt.map { $0.map { "\($0 / 3_600) h" } ?? "-" }), final \(final)"
        }
    }

    enum Change {
        case deletedAt(Date?)
        case purged
    }

    static let start = Date(timeIntervalSinceReferenceDate: 830_000_000)
    static let utc = TimeZone(identifier: "UTC")!
    let retention = TrashRetention.standard
    let skew: [TimeInterval]
    /// The real-time range in which B is offline: it neither imports nor exports.
    var bOffline: Range<TimeInterval> = 0..<0
    /// When B restores the document, if it does.
    var bRestoresAt: TimeInterval?
    /// Whether A imports (and purges) at all.
    var aImports = true

    private var states: [State] = [.live, .live]
    private var sightings: [[TrashSighting.Key: Date]] = [[:], [:]]
    private var outboxes: [[(exportAt: TimeInterval, change: Change)]] = [[], []]
    private var delivered = [0, 0]
    private var outcome = Outcome()

    init(skewA: TimeInterval, skewB: TimeInterval) {
        skew = [skewA, skewB]
    }

    func clock(_ device: Int, at time: TimeInterval) -> Date {
        Self.start.addingTimeInterval(time + skew[device])
    }

    func isOffline(_ device: Int, at time: TimeInterval) -> Bool {
        device == 1 && bOffline.contains(time)
    }

    /// The last whole hour at which B, by its clock, still sees A's `deletedAt` as not expired.
    /// Bounded at 60 days: a rule that never expires records an issue instead of looping.
    func lastHourBeforeExpiryOnB() -> TimeInterval {
        let deletedAt = clock(0, at: 0)
        var time: TimeInterval = 0
        while !retention.isExpired(
            deletedAt: deletedAt, at: .system(now: clock(1, at: time + 3_600), timeZone: Self.utc))
        {
            time += 3_600
            if time > 60 * 86_400 {
                Issue.record("B's expiry never came within 60 days")
                return time
            }
        }
        return time
    }

    mutating func run(days: Int) -> Outcome {
        let steps = days * 24
        for step in 0...steps {
            let time = TimeInterval(step) * 3_600
            if step == 0 { write(0, .deletedAt(clock(0, at: 0)), at: time) }
            if let restoreAt = bRestoresAt, restoreAt == time { restoreOnB(at: time) }
            for device in 0..<2 where !isOffline(device, at: time) && (device == 1 || aImports) {
                importAndPurge(device, at: time)
            }
        }
        outcome.final = states
        return outcome
    }

    private mutating func write(_ device: Int, _ change: Change, at time: TimeInterval) {
        apply(change, to: device)
        let exportAt = isOffline(device, at: time) && device == 1 ? bOffline.upperBound : time
        outboxes[device].append((exportAt, change))
    }

    private mutating func restoreOnB(at time: TimeInterval) {
        guard case .trashed(let deletedAt) = states[1] else { return }
        let moment = TrashRetention.Moment.system(now: clock(1, at: time), timeZone: Self.utc)
        guard !retention.isExpired(deletedAt: deletedAt, at: moment) else {
            outcome.refused = true
            return
        }
        outcome.restored = true
        write(1, .deletedAt(nil), at: time)
    }

    private mutating func importAndPurge(_ device: Int, at time: TimeInterval) {
        let start = clock(device, at: time)
        let other = 1 - device
        while delivered[device] < outboxes[other].count, outboxes[other][delivered[device]].exportAt <= time {
            apply(outboxes[other][delivered[device]].change, to: device)
            delivered[device] += 1
        }
        guard case .trashed(let deletedAt) = states[device] else { return }
        let row = TrashPurgeRow(
            key: 0, instanceID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            deletedAt: deletedAt)
        let plan = TrashPurgeRules.plan(
            rows: [row], sightings: sightings[device], now: start, mode: .importGate, lastImportStart: start,
            retention: retention)
        sightings[device] = plan.sightings
        if plan.due == [0] {
            outcome.purgedAt[device] = time
            write(device, .purged, at: time)
        }
    }

    private mutating func apply(_ change: Change, to device: Int) {
        switch (change, states[device]) {
        case (.deletedAt(nil), .gone):
            // A restore that reaches a purged document.
            outcome.lost = true
        case (.deletedAt(let date), .live), (.deletedAt(let date), .trashed):
            states[device] = date.map { .trashed($0) } ?? .live
        case (.deletedAt, .gone):
            break
        case (.purged, .live):
            // A purge that reaches a restored document.
            outcome.lost = true
            states[device] = .gone
        case (.purged, _):
            states[device] = .gone
        }
    }
}
