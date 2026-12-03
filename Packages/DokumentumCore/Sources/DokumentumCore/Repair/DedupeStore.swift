import CryptoKit
import DokumentumKit
import Foundation
import SwiftData

/// The key of one document row for the dedupe (#32, part 3b, pklnx/dokumentum-legacy#362; plan rev 4 on #38, 1.2): the row's
/// `persistentModelID`, ordered by its encoded form. Copies share an `instanceID`, so a plan, its re-check and its delete
/// meet a row by this key, never by `instanceID`. **Per device**: it names one keeper among tied keepers and orders the
/// operations; it never decides what is deleted (`DedupePlanner`), and it is not in a group's fingerprint
/// (`DedupeFingerprint`).
public struct DedupeKey: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let id: PersistentIdentifier
    /// The identifier's JSON form (sorted keys), the order's only input.
    let encoded: String

    init(_ id: PersistentIdentifier) {
        self.id = id
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoded = (try? encoder.encode(id)).map { String(decoding: $0, as: UTF8.self) } ?? "\(id)"
    }

    public static func == (lhs: DedupeKey, rhs: DedupeKey) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
    public static func < (lhs: DedupeKey, rhs: DedupeKey) -> Bool {
        lhs.encoded.utf8.lexicographicallyPrecedes(rhs.encoded.utf8)
    }
    public var description: String { encoded }
}

/// One document row as pass 6 read it: the planner's snapshot and the whole row state the G-cas check compares.
struct DedupeRow {
    var snapshot: DedupeSnapshot<DedupeKey>
    var state: RowState

    var key: DedupeKey { snapshot.key }
    var group: UUID { snapshot.id }
}

/// What pass 6 may do on this store in this run (#32, parts 3b and 3c, pklnx/dokumentum-legacy#362, pklnx/dokumentum-legacy#363; plan rev 4 on #38, 1.1 and 1.3).
/// The mode is the one of `TrashPurgeMode.decide`: `.noGate` (a local store) deletes with no settle, `.importGate`
/// needs the settle and a successful import of this store, `.never` deletes nothing. `RepairScheduler` builds one for
/// each run from the launch's `DedupeLaunch` and its `lastImportStart`, **before** the run reads the store, so an import
/// that ends during the read releases nothing in that run (plan rev 4, 1.1).
///
/// **Pass 4 reads `relinkMode` and `relinkImportStart`**, never `mode`, `effectiveMode` or `lastImportStart` (pklnx/dokumentum-legacy#408,
/// pklnx/dokumentum-legacy#416): its wait is the `.importGate` rule on a CloudKit store, and the same rule with no import start on the synced
/// file whenever the dedupe's mode is not `.importGate` (`holdsRelink`).
public struct DedupeGate: Sendable, Equatable {
    /// The settle length (G-settle): seven days, the Trash's length.
    public static let standardSettle: TimeInterval = 7 * 24 * 60 * 60

    /// The CloudKit switch of a Release build (N20): **`false`, a constant**. No Release build deletes on a CloudKit
    /// store (`.importGate`) until part 3e flips this line, which merges only after the maintainer approved the device
    /// check (decision of 2026-11-21). A Debug build sets the switch with `-DedupeOnCloudKit` (the app's
    /// `DedupeArguments`); a Release build has no other way to set it (`DedupeLaunch.release`).
    public static let cloudKitAllowedInRelease = false

    public var mode: TrashPurgeMode
    /// The start of the last successful import of this store (`TrashPurgeScheduler`'s rule); `.importGate` reads it.
    public var lastImportStart: Date?
    public var settle: TimeInterval
    /// Whether `.importGate` may delete at all (N20, the CloudKit switch). `false` unless a caller says otherwise: the
    /// app's Release build passes `cloudKitAllowedInRelease`, a Debug build `-DedupeOnCloudKit`.
    public var cloudKitAllowed: Bool
    /// The synced file is open with a mode other than `.importGate` (pklnx/dokumentum-legacy#416): a CloudKit choice whose store opened
    /// `.local` (the CloudKit open threw, and the same file opened locally), or a `-UITest*` launch that leaves the
    /// CloudKit choice on the synced file (no mode). Pass 4 then links nothing and keeps the sightings the launch keeps
    /// (`relinkMode`); the dedupe does not read it. Only `DedupeLaunch.gate` sets it in the app.
    public var holdsRelink: Bool

    public init(
        mode: TrashPurgeMode, lastImportStart: Date? = nil, settle: TimeInterval = DedupeGate.standardSettle,
        cloudKitAllowed: Bool = false, holdsRelink: Bool = false
    ) {
        self.mode = mode
        self.lastImportStart = lastImportStart
        self.settle = settle
        self.cloudKitAllowed = cloudKitAllowed
        self.holdsRelink = holdsRelink
    }

    /// Deletes nothing: the gate of a launch `TrashPurgeMode.decide` gives no mode (tests, in-memory stores, `-UITest*`).
    public static let never = DedupeGate(mode: .never)

    /// The mode the settle decides with: `.importGate` without `cloudKitAllowed` is `.never`.
    public var effectiveMode: TrashPurgeMode {
        mode == .importGate && !cloudKitAllowed ? .never : mode
    }

    /// The mode pass 4's wait decides with (pklnx/dokumentum-legacy#408, pklnx/dokumentum-legacy#416): `mode`, except on the hold (`holdsRelink` on `.never`), where it
    /// is `.importGate`, so the synced file links nothing and keeps and refreshes its sightings. The `.never` conjunct
    /// is not reached in the app (`DedupeLaunch` sets the hold only where the mode is `.never`) but keeps a hand-built
    /// `.noGate` gate with the field set at `.noGate` (pinned in `DedupeLaunchTests`). Not `effectiveMode`: the
    /// CloudKit switch is about deletes.
    public var relinkMode: TrashPurgeMode { mode == .never && holdsRelink ? .importGate : mode }

    /// The import start pass 4's wait reads: `lastImportStart` on `.importGate`, and `nil` on the hold, where no import
    /// of this store can happen (no mirroring runs for it), so nothing is released there. Ignoring the gate's start on the
    /// hold is not only for tests: an import event carrying this store's identifier, from the mirroring of the CloudKit
    /// open that threw and was torn down, would otherwise count. That is reasoning, not observed.
    public var relinkImportStart: Date? { mode == .importGate ? lastImportStart : nil }
}

/// The dedupe's settings of one launch (#32, part 3c, pklnx/dokumentum-legacy#363; plan rev 4 on #38, 1.3): the mode, the settle length and
/// the CloudKit switch. `RepairScheduler` turns it into a `DedupeGate` for each run.
///
/// **The mode comes from `TrashPurgeMode.decide`**, never from "the store is on disk": the repair also runs on the
/// `-UITestLocalStore` store on disk and in test runs, where `decide` returns `nil`, and that is `.never` here. Such a
/// launch keeps no sightings either (`keepsSightings`), so it writes nothing to this device's defaults.
///
/// **The hold** (`holdsRelink`, pklnx/dokumentum-legacy#416) follows the file, not `decide`: a CloudKit choice on the synced file (opened
/// `.local` or `CloudKit`) whose mode is not `.importGate` is `.never` for the dedupe, but pass 4 links nothing there,
/// since a link written there reaches CloudKit (at once with the mirroring running, or later). That is a CloudKit open
/// that threw, and a `-UITest*` launch that leaves the store alone (every such argument in Release; in Debug all but
/// `-UITestSeed`, `-UITestEmptyStore` and `-UITestLocalStore`, which give a store of their own).
public struct DedupeLaunch: Sendable, Equatable {
    /// `TrashPurgeMode.decide` of the launch; `nil` (no purge) is `.never` for the dedupe.
    public var decided: TrashPurgeMode?
    public var settle: TimeInterval
    public var cloudKitAllowed: Bool
    /// Pass 4 links nothing on this launch (pklnx/dokumentum-legacy#416): set only for a CloudKit choice on the synced file (opened `.local` or
    /// `CloudKit`) whose mode is not `.importGate`; never for the local fallback's own file (`.localFallback`, never
    /// mirrored), a local choice, or an in-memory store (test runs, `-UITestSeed`, `-UITestEmptyStore`).
    public var holdsRelink: Bool

    /// No default for `holdsRelink` (as pklnx/dokumentum-legacy#380 and N1 of pklnx/dokumentum-legacy#384 ask of the app's paths): every caller says whether the
    /// launch holds.
    public init(decided: TrashPurgeMode?, settle: TimeInterval, cloudKitAllowed: Bool, holdsRelink: Bool) {
        self.decided = decided
        self.settle = settle
        self.cloudKitAllowed = cloudKitAllowed
        self.holdsRelink = holdsRelink
    }

    /// The launch's settings: the mode of `TrashPurgeMode.decide` for the choice and the store that opened together,
    /// the arguments and whether this is a test run; `settle` and `cloudKitAllowed` as the build gives them.
    public init(
        choice: StoreChoice, opened: ArchiveStore.OpenedStore, arguments: [String], isRunningTests: Bool,
        settle: TimeInterval, cloudKitAllowed: Bool
    ) {
        let decided = TrashPurgeMode.decide(
            choice: choice, opened: opened, arguments: arguments, isRunningTests: isRunningTests)
        self.init(
            decided: decided, settle: settle, cloudKitAllowed: cloudKitAllowed,
            holdsRelink: decided != .importGate && choice == .cloudKit && (opened == .local || opened == .cloudKit))
    }

    /// The launch of a Release build: seven days, and the CloudKit switch off (`DedupeGate.cloudKitAllowedInRelease`).
    /// No argument a Release launch is given changes either.
    public static func release(
        choice: StoreChoice, opened: ArchiveStore.OpenedStore, arguments: [String], isRunningTests: Bool
    ) -> DedupeLaunch {
        DedupeLaunch(
            choice: choice, opened: opened, arguments: arguments, isRunningTests: isRunningTests,
            settle: DedupeGate.standardSettle, cloudKitAllowed: DedupeGate.cloudKitAllowedInRelease)
    }

    /// Deletes nothing and keeps no sightings: a launch with no mode.
    public static let none = DedupeLaunch(
        decided: nil, settle: DedupeGate.standardSettle, cloudKitAllowed: DedupeGate.cloudKitAllowedInRelease,
        holdsRelink: false)

    /// The mode of the gate.
    public var mode: TrashPurgeMode { decided ?? .never }

    /// Whether the launch keeps sightings: only one that `TrashPurgeMode.decide` gave a mode (`.never` of a CloudKit
    /// choice whose store opened locally included, as the purge keeps its sightings there; pass 4 keeps and refreshes
    /// its relink sightings on that launch too, pklnx/dokumentum-legacy#416).
    public var keepsSightings: Bool { decided != nil }

    /// The gate of one run.
    public func gate(lastImportStart: Date?) -> DedupeGate {
        DedupeGate(
            mode: mode, lastImportStart: lastImportStart, settle: settle, cloudKitAllowed: cloudKitAllowed,
            holdsRelink: holdsRelink)
    }
}

/// Reads the dedupe's rows from documents the repair's planning read fetched (`RepairStore.read`): **every** row, not
/// only the first of an `instanceID`, with its snapshot and its row state. The SQL is the repair's (`DedupeSQLTests`):
/// links are read from the document row (`!= nil`, which loads no blob), references through the prefetched metadata.
enum DedupeStore {
    /// The snapshot of one row. Every field is filled from the row as stored; `tags`, `correspondent` and
    /// `documentType` hold `instanceID`s. `originalFileName` and `sourceRaw` are the stored strings, never mapped
    /// through an enum: a constant would let pairs from different imports be deleted (pklnx/dokumentum-legacy#362).
    static func snapshot(of document: Document) -> DedupeSnapshot<DedupeKey> {
        var linked: Set<BlobKind> = []
        // `!= nil` reads the link from the document row; it does not fire the blob's fault.
        if document.file != nil { linked.insert(.file) }
        if document.thumbnail != nil { linked.insert(.thumbnail) }
        if document.text != nil { linked.insert(.text) }
        let tags = document.tags ?? []
        // A reference to a tombstone. A missing target cannot be seen: a reference to an absent record reads `nil`
        // (N2); the settle covers that case.
        let dangling =
            document.correspondent?.mergedIntoID != nil || document.documentType?.mergedIntoID != nil
            || tags.contains { $0.mergedIntoID != nil }
        return DedupeSnapshot(
            key: DedupeKey(document.persistentModelID), id: document.id, instanceID: document.instanceID,
            tiebreaker: document.tiebreaker, contentHash: document.contentHash,
            originalFileName: document.originalFileName, sourceRaw: document.sourceRaw,
            createdAt: document.createdAt, modifiedAt: document.modifiedAt, deletedAt: document.deletedAt,
            processingStateRaw: document.processingStateRaw, title: document.title,
            documentDate: document.documentDate, isInbox: document.isInbox,
            correspondent: document.correspondent?.instanceID, documentType: document.documentType?.instanceID,
            notes: document.notes, isFavorite: document.isFavorite, deadlineDay: document.deadlineDay,
            deadlineLabel: document.deadlineLabel, deadlineSetAt: document.deadlineSetAt,
            deadlineDoneAt: document.deadlineDoneAt, deadlineDismissedDay: document.deadlineDismissedDay,
            archiveSerialNumber: document.archiveSerialNumber, textSourceRaw: document.textSourceRaw,
            pageCount: document.pageCount, fileSize: document.fileSize, linkedBlobs: linked,
            tags: Set(tags.map(\.instanceID)), hasDanglingReference: dangling)
    }

    static func row(of document: Document) -> DedupeRow {
        DedupeRow(snapshot: snapshot(of: document), state: RowState.capture(document))
    }

    /// Every row of the store, read in a fresh context with the repair's planning fetch (for tests and tools; pass 6
    /// takes its rows from the run's own planning read).
    static func rows(in container: ModelContainer) throws -> [DedupeRow] {
        try RepairStore.read(in: ModelContext(container)).dedupe
    }

    /// The SHA-256 of a group's canonical text (`DedupeFingerprint`), as 64 lowercase hex characters. `links` are the
    /// identities of the blobs each row links (`links(of:)`, pklnx/dokumentum-legacy#408): a link that moves restarts the settle.
    static func fingerprint(
        rows: [DedupeSnapshot<DedupeKey>], operations: [DedupeOperation<DedupeKey>],
        links: [DedupeKey: [BlobKind: String]]
    ) -> String {
        sha256(DedupeFingerprint.canonicalText(rows: rows, operations: operations, links: links))
    }

    /// The blobs each row links, by the encoded `PersistentIdentifier` of the blob (as `DedupeKey` encodes one), from the
    /// row state the planning read captured (`RowState.DocumentRow`): no blob is loaded, no SQL is added.
    static func links(of rows: [DedupeRow]) -> [DedupeKey: [BlobKind: String]] {
        var links: [DedupeKey: [BlobKind: String]] = [:]
        for row in rows {
            guard case .document(let document) = row.state else { continue }
            var linked: [BlobKind: String] = [:]
            linked[.file] = document.file.map { DedupeKey($0).encoded }
            linked[.thumbnail] = document.thumbnail.map { DedupeKey($0).encoded }
            linked[.text] = document.text.map { DedupeKey($0).encoded }
            links[row.key] = linked
        }
        return links
    }

    /// The SHA-256 of `text`, as 64 lowercase hex characters: the form of every stored fingerprint (the dedupe's, and
    /// pass 4's wait, `RelinkSettle`).
    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
