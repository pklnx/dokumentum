import Foundation

/// When a taken-over document of the second fallback may leave it (pklnx/dokumentum-legacy#54 item 11, part 3; plan §2, B4): decided over what
/// this process observed, **in the order it observed it**, never over dates. The observations carry the dates the system
/// reports (an export's start and end, the wall clock of a record write) so that a log reads like the event log, but no
/// decision reads them: a clock set back or forward cannot reorder what was seen.
///
/// - **Local archive** (choice `.local`, opened `.local`): at once once the entry is written.
/// - **Syncing archive:** two successful exports of the archive's own store, observed across two launches:
///   1. in the launch that wrote the entry or a later one, an export whose **start** (its notification with `ended`
///      `nil`) this process observed after the entry was written, and whose end (same `identifier`) succeeded. Then
///      the entry's `firstExportLaunch` becomes this launch (`markFirstExport`);
///   2. in a later launch (`firstExportLaunch` set and not this launch), another such export. Then the entry may go.
///
///   An entry this process did not write was written by an earlier launch, so every export this process observes
///   started after it.
///
///   Both exports must be under one iCloud account (the amendment for N2 of the review of pklnx/dokumentum-legacy#438: the store identifier
///   stays when the account changes). The mark carries the account it was set under (`firstExportAccount`). With no
///   current account known the gate waits; a mark of another account, or a mark without an account (written before
///   the amendment), starts the gate over (`restart`: the marks are cleared and the entry counts as written now). An
///   export whose start was observed before the process last saw the current account change (`accountChanged`) does
///   not count.
/// - **Any other launch** (`allowsRelease == false`: the UI-test fixture's) never releases, and neither does a syncing
///   archive whose store identifier is unknown.
///
/// The gate is one condition of the release, never the only one: the release step also needs the entry's fingerprint
/// to equal the fallback document's current one and the archive's row of the entry's target (`FallbackTakeoverPlan`'s
/// first row), all read again in the step itself.
public enum FallbackReleaseGate {
    /// The archive the documents were taken over into.
    public enum Archive: Sendable, Equatable {
        case local
        /// `storeIdentifier`: the archive's `NSStoreUUID`, as export events name their store.
        case cloudKit(storeIdentifier: String)
    }

    /// One thing the process observed, in the order it observed it.
    public enum Observation: Sendable, Equatable {
        /// This process wrote the record's entry for the fallback `instance`; `at` is the wall clock and never read.
        case entryWritten(instance: UUID, at: Date)
        /// A notification of an export event: its start (`ended == nil`) or its end. The dates are never read.
        case export(identifier: UUID, storeIdentifier: String, started: Date, ended: Date?, succeeded: Bool)
        /// The process saw another iCloud account than before: no export observed earlier counts.
        case accountChanged
    }

    public enum Verdict: Sendable, Equatable {
        /// Every observation the gate needs is there: the document may leave the fallback.
        case release
        /// The first qualifying export was observed in this launch: mark `firstExportLaunch` with this launch.
        case markFirstExport
        /// No qualifying export observed in this launch yet.
        case waitForExport
        /// The current iCloud account is not known (none yet, or not available).
        case waitForAccount
        /// The mark belongs to another account, or to none: clear it and start the gate over.
        case restart
        /// The first export was observed in this launch; the second must come in a later one.
        case waitForLaterLaunch
        /// Never on this launch.
        case never
    }

    /// The gate's verdict for the entry of the fallback `instance` in this launch.
    public static func decide(
        _ instance: UUID, entry: FallbackTakeoverRecord.Entry, archive: Archive, launch: UUID, allowsRelease: Bool,
        account: String?, observations: [Observation]
    ) -> Verdict {
        guard allowsRelease else { return .never }
        switch archive {
        case .local:
            return .release
        case .cloudKit(let store):
            guard !store.isEmpty else { return .never }
            guard let account, !account.isEmpty else { return .waitForAccount }
            if entry.firstExportLaunch != nil, entry.firstExportAccount != account { return .restart }
            if entry.firstExportLaunch == launch { return .waitForLaterLaunch }
            guard exportObserved(after: instance, store: store, in: observations) else { return .waitForExport }
            return entry.firstExportLaunch == nil ? .markFirstExport : .release
        }
    }

    /// Whether `observations` hold an export of `store` whose start was observed after this process last wrote the
    /// entry of `instance` and after it last saw the account change (from the first observation when neither
    /// happened), and whose end, observed after that start, succeeded.
    static func exportObserved(after instance: UUID, store: String, in observations: [Observation]) -> Bool {
        let written = observations.lastIndex {
            switch $0 {
            case .entryWritten(instance, _), .accountChanged: true
            default: false
            }
        }
        var started: Set<UUID> = []
        for observation in observations[(written.map { $0 + 1 } ?? 0)...] {
            guard case .export(let identifier, let eventStore, _, let ended, let succeeded) = observation,
                eventStore == store
            else { continue }
            if ended == nil {
                started.insert(identifier)
            } else if started.remove(identifier) != nil, succeeded {
                // Any end closes its start: a later successful end of the same identifier counts for nothing (N2 of
                // the second review of pklnx/dokumentum-legacy#438).
                return true
            }
        }
        return false
    }
}
