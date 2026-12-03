import DokumentumKit
import Foundation
import Testing

/// R1 (pklnx/dokumentum-legacy#54 item 11, part 3; plan §2, B4): the release gate over observation sequences, by the order of observation only.
struct FallbackReleaseGateTests {
    typealias Gate = FallbackReleaseGate
    typealias O = FallbackReleaseGate.Observation

    static let store = "ARCHIVE-STORE"
    static let instance = uuid(1)
    static let launch = uuid(50)
    static let earlier = uuid(51)
    static let base = Date(timeIntervalSince1970: 1_790_000_000)

    static let account = "ACCOUNT-A"

    /// The entry; a mark is set under `markedBy` (the current account unless a test says otherwise).
    static func entry(firstExport: UUID? = nil, markedBy: String? = account) -> FallbackTakeoverRecord.Entry {
        .init(
            fingerprint: String(repeating: "a", count: 64), kind: .inserted, target: instance,
            firstExportLaunch: firstExport, firstExportAccount: firstExport == nil ? nil : markedBy)
    }

    static func written(_ seconds: Double, instance: UUID = instance) -> O {
        .entryWritten(instance: instance, at: base.addingTimeInterval(seconds))
    }

    static func start(_ id: Int, _ seconds: Double, store: String = store) -> O {
        .export(
            identifier: uuid(100 + id), storeIdentifier: store, started: base.addingTimeInterval(seconds), ended: nil,
            succeeded: false)
    }

    static func end(_ id: Int, _ seconds: Double, ok: Bool = true, store: String = store) -> O {
        .export(
            identifier: uuid(100 + id), storeIdentifier: store, started: base.addingTimeInterval(seconds - 1),
            ended: base.addingTimeInterval(seconds), succeeded: ok)
    }

    static func decide(
        _ observations: [O], firstExport: UUID? = nil, markedBy: String? = account,
        archive: Gate.Archive = .cloudKit(storeIdentifier: store), allowsRelease: Bool = true,
        current: String? = account
    ) -> Gate.Verdict {
        Gate.decide(
            instance, entry: entry(firstExport: firstExport, markedBy: markedBy), archive: archive, launch: launch,
            allowsRelease: allowsRelease, account: current, observations: observations)
    }

    /// A local archive releases at once, whatever was observed; a launch that may not release never does, and neither
    /// does a syncing archive whose store is unknown.
    @Test func aLocalArchiveReleasesAtOnceAndTheFixtureNever() {
        #expect(Self.decide([], archive: .local) == .release)
        #expect(Self.decide([Self.written(1)], archive: .local) == .release)
        #expect(Self.decide([], archive: .local, allowsRelease: false) == .never)
        #expect(
            Self.decide([Self.start(1, 2), Self.end(1, 3)], firstExport: Self.earlier, allowsRelease: false) == .never)
        #expect(Self.decide([Self.start(1, 2), Self.end(1, 3)], archive: .cloudKit(storeIdentifier: "")) == .never)
    }

    /// The two observed exports across two launches: the first after the entry marks the launch, a second in the same
    /// launch waits, one in a later launch releases. Counter-proof: accept the second export in the same launch.
    @Test func aSyncingArchiveNeedsTwoObservedExportsInTwoLaunches() {
        let first: [O] = [Self.written(1), Self.start(1, 2), Self.end(1, 3)]
        #expect(Self.decide(first) == .markFirstExport)
        // Marked with this launch: a second export in the same launch does not count.
        #expect(
            Self.decide(first + [Self.start(2, 4), Self.end(2, 5)], firstExport: Self.launch) == .waitForLaterLaunch)
        #expect(Self.decide(first, firstExport: Self.launch) == .waitForLaterLaunch)
        // A later launch: an entry this process did not write, marked by an earlier launch.
        #expect(Self.decide([], firstExport: Self.earlier) == .waitForExport)
        #expect(Self.decide([Self.start(3, 2)], firstExport: Self.earlier) == .waitForExport, "a running export")
        #expect(Self.decide([Self.start(3, 2), Self.end(3, 3)], firstExport: Self.earlier) == .release)
        // An entry an earlier launch wrote and no export marked yet: this launch's first export marks it.
        #expect(Self.decide([Self.start(3, 2), Self.end(3, 3)]) == .markFirstExport)
        // Another document's entry written meanwhile changes nothing for this one.
        #expect(
            Self.decide(
                [Self.start(3, 2), Self.written(3, instance: uuid(2)), Self.end(3, 4)], firstExport: Self.earlier)
                == .release)
    }

    /// The rows that must not release (or mark): a start observed before the entry, also with a later `startDate`; an
    /// end without an observed start; a failed export; another store's export; only one export. Counter-proofs: compare
    /// the export's `startDate` with the write's time (the first row marks); drop the store filter (the other store's
    /// row marks).
    @Test func exportsThatDoNotCount() {
        // Observed to start before the entry was written, although its startDate is later than the write's clock.
        #expect(Self.decide([Self.start(1, 10), Self.written(5), Self.end(1, 11)]) == .waitForExport)
        #expect(
            Self.decide([Self.start(1, 10), Self.written(5), Self.end(1, 11)], firstExport: Self.earlier)
                == .waitForExport)
        // Observed after the write although the clock was set back: it counts (order, not dates).
        #expect(Self.decide([Self.written(50), Self.start(1, 10), Self.end(1, 11)]) == .markFirstExport)
        // An end whose start was not observed.
        #expect(Self.decide([Self.written(1), Self.end(1, 3)]) == .waitForExport)
        #expect(Self.decide([Self.end(1, 3)], firstExport: Self.earlier) == .waitForExport)
        // A failed export.
        #expect(Self.decide([Self.written(1), Self.start(1, 2), Self.end(1, 3, ok: false)]) == .waitForExport)
        #expect(
            Self.decide([Self.start(1, 2), Self.end(1, 3, ok: false)], firstExport: Self.earlier) == .waitForExport)
        // Another store's export (another container of the process).
        #expect(
            Self.decide([Self.written(1), Self.start(1, 2, store: "OTHER"), Self.end(1, 3, store: "OTHER")])
                == .waitForExport)
        #expect(
            Self.decide(
                [Self.start(1, 2, store: "OTHER"), Self.end(1, 3, store: "OTHER")], firstExport: Self.earlier)
                == .waitForExport)
        // A failed end closes its start: a later successful end of the same identifier counts for nothing (N2 of the
        // second review of pklnx/dokumentum-legacy#438).
        #expect(
            Self.decide([Self.written(1), Self.start(1, 2), Self.end(1, 3, ok: false), Self.end(1, 4)])
                == .waitForExport)
        // An end of another identifier than the observed start.
        #expect(Self.decide([Self.written(1), Self.start(1, 2), Self.end(2, 3)]) == .waitForExport)
        // Only one export: it marks, it never releases.
        #expect(Self.decide([Self.written(1), Self.start(1, 2), Self.end(1, 3)]) != .release)
        // The entry written again after the export started (new content): that export no longer counts.
        #expect(
            Self.decide(
                [Self.written(1), Self.start(1, 2), Self.written(3), Self.end(1, 4)], firstExport: Self.earlier)
                == .waitForExport)
    }

    /// The amendment for N2 of the review of pklnx/dokumentum-legacy#438: both exports under one iCloud account. No current account (none yet,
    /// or not available): wait. A mark of another account, or one without an account (written before the amendment):
    /// start over. An export observed before the process saw the account change does not count. A local archive needs
    /// no account. Counter-proofs: ignore the mark's account; treat an unknown account as any; ignore `accountChanged`.
    @Test func bothExportsAreUnderOneAccount() {
        let exported: [O] = [Self.start(1, 2), Self.end(1, 3)]
        #expect(Self.decide(exported, firstExport: Self.earlier) == .release)
        #expect(Self.decide(exported, firstExport: Self.earlier, current: nil) == .waitForAccount)
        #expect(Self.decide(exported, firstExport: Self.earlier, current: "") == .waitForAccount)
        #expect(Self.decide(exported, current: nil) == .waitForAccount, "no mark without an account")
        #expect(Self.decide(exported, firstExport: Self.earlier, current: "ACCOUNT-B") == .restart)
        #expect(Self.decide(exported, firstExport: Self.launch, current: "ACCOUNT-B") == .restart)
        #expect(Self.decide(exported, firstExport: Self.earlier, markedBy: nil) == .restart, "a legacy mark")
        #expect(Self.decide(exported, current: "ACCOUNT-B") == .markFirstExport, "no mark yet: any account")
        #expect(Self.decide([], archive: .local, current: nil) == .release)
        // The account changed after the export started: it counts for nothing, a later one does.
        #expect(
            Self.decide([Self.start(1, 2), .accountChanged, Self.end(1, 3)], firstExport: Self.earlier)
                == .waitForExport)
        #expect(
            Self.decide(
                [Self.start(1, 2), .accountChanged, Self.end(1, 3), Self.start(2, 4), Self.end(2, 5)],
                firstExport: Self.earlier) == .release)
    }
}
