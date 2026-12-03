import DokumentumKit
import Foundation
import SwiftData

/// Inspection of the launch's second fallback. Part 1 of pklnx/dokumentum-legacy#54 item 11: insert-only, not wired into the app.
public enum FallbackArchive {
    public enum Inspection: Sendable {
        case none
        case unavailable(reason: String)
        case holds(Holding)

        public var holding: Holding? {
            if case .holds(let holding) = self { holding } else { nil }
        }
    }

    public struct Holding: Sendable {
        public let fallbackURL: URL
        public let container: ModelContainer
        public let record: FallbackTakeoverRecordStore
        public let stores: FallbackTakeoverRecordStore.Stores?
        public let recordStatus: FallbackTakeoverRecord.Status
        public let picks: [FallbackTakeoverPlan.Pick]
        public let states: [UUID: FallbackTakeoverPlan.State]
        public var counts: FallbackTakeoverPlan.Counts {
            .init(picks.compactMap { pick in states[pick.instanceID].map { (pick, $0) } })
        }
    }

    /// The app's model calls this once per session and passes the owner to every operation. The owner's launch is this
    /// process's (`FallbackExportObservations.processLaunch`), so "a later launch" of the release gate is another
    /// process by construction, also if a second owner were ever made (N3 of the second review of pklnx/dokumentum-legacy#438).
    public static func makeRecordStore(fallbackURL: URL) -> FallbackTakeoverRecordStore {
        FallbackTakeoverRecordStore(
            fallbackURL: fallbackURL,
            exports: FallbackExportObservations(launch: FallbackExportObservations.processLaunch))
    }

    @concurrent
    public static func inspect(
        fallbackURL: URL, primary: ModelContainer, record: FallbackTakeoverRecordStore,
        check: @Sendable (URL) throws -> StoreCompatibility.Verdict = { try StoreCompatibility.check(at: $0) },
        opener: @Sendable (ModelConfiguration) throws -> ModelContainer = { try ArchiveStore.open($0) }
    ) async -> Inspection {
        if let configuration = primary.configurations.first, !configuration.isStoredInMemoryOnly,
            sameFile(fallbackURL, configuration.url)
        {
            return .none
        }
        do {
            let verdict = try check(fallbackURL)
            Log.store.notice("Fallback archive check: \(verdict.logText, privacy: .public)")
            switch verdict {
            case .absent: return .none
            case .compatible: break
            case .tooNew, .incompatible, .unreadable: return .unavailable(reason: verdict.logText)
            }
            let container = try opener(ArchiveStore.configuration(for: .local, at: fallbackURL))
            return try await inspectOpened(
                fallbackURL: fallbackURL, container: container, primary: primary, record: record)
        } catch {
            Log.store.error("Fallback archive unavailable: \(Log.code(of: error), privacy: .public)")
            return .unavailable(reason: Log.code(of: error))
        }
    }

    static func sameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.resolvingSymlinksInPath() == rhs.standardizedFileURL.resolvingSymlinksInPath()
    }

    static func inspectOpened(
        fallbackURL: URL, container: ModelContainer, primary: ModelContainer, record: FallbackTakeoverRecordStore
    ) async throws -> Inspection {
        let stores: FallbackTakeoverRecordStore.Stores?
        if let fallback = ArchiveStore.storeIdentifier(of: container),
            let archive = ArchiveStore.storeIdentifier(of: primary),
            UUID(uuidString: fallback) != nil, UUID(uuidString: archive) != nil
        {
            stores = .init(fallback: fallback, archive: archive)
        } else {
            stores = nil
        }
        var snapshot: FallbackTakeoverRecordStore.Snapshot
        if let stores {
            snapshot = await record.read(for: stores)
        } else {
            snapshot = .init(status: .missing, record: nil)
        }
        let picks = try readPicks(container)
        var states = try classify(picks, primary: primary, record: snapshot.record)
        if case .unavailable = snapshot.status {
            // Keep counts for diagnostics, but the unavailable status suppresses the offer and take-over.
        } else if let stores {
            var entries: [String: FallbackTakeoverRecord.Entry] = [:]
            for pick in picks {
                if case .takenOver(false, let kind, let target) = states[pick.instanceID] {
                    entries[pick.instanceID.uuidString] = .init(
                        fingerprint: pick.fingerprint, kind: kind, target: target,
                        targetRows: try rowIdentities(of: target, in: primary))
                }
            }
            do {
                // A missing record with only pending picks stays absent until a run actually writes evidence.
                if snapshot.status == .damaged || snapshot.status == .foreign || !entries.isEmpty {
                    if snapshot.status == .valid {
                        try await record.addEntries(entries, for: stores)
                    } else {
                        try await record.replaceInvalid(with: entries, for: stores)
                    }
                    snapshot = await record.read(for: stores)
                    states = try classify(picks, primary: primary, record: snapshot.record)
                }
            } catch {
                snapshot = .init(status: .unavailable(code: Log.code(of: error)), record: nil)
                states = try classify(picks, primary: primary, record: nil)
            }
        }
        let holding = Holding(
            fallbackURL: fallbackURL, container: container, record: record, stores: stores,
            recordStatus: snapshot.status, picks: picks, states: states)
        let counts = holding.counts
        Log.store.notice(
            """
            Fallback archive: pending \(counts.pending, privacy: .public) (Trash \(counts.inTrash, privacy: .public)), \
            changed \(counts.changed, privacy: .public), taken over \(counts.takenOver, privacy: .public) \
            (recorded \(counts.recorded, privacy: .public)), record \(snapshot.status.logText, privacy: .public)
            """)
        return .holds(holding)
    }

    /// One light fetch of picks, then one fresh context and autorelease pool per PDF.
    static func readPicks(_ container: ModelContainer) throws -> [FallbackTakeoverPlan.Pick] {
        let ids = try autoreleasepool {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            return DocumentCopies.picks(try context.fetch(FetchDescriptor<Document>())).map(\.instanceID)
        }
        return try ids.compactMap { try readPick($0, in: container) }
    }

    static func readPick(_ instanceID: UUID, in container: ModelContainer) throws -> FallbackTakeoverPlan.Pick? {
        try autoreleasepool {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            guard
                let document = DocumentCopies.pick(
                    try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == instanceID })))
            else { return nil }
            return try pick(document, in: context)
        }
    }

    /// The single linked-only fingerprint builder, also used by the export read and the after-save re-check.
    static func pick(_ document: Document, in context: ModelContext) throws -> FallbackTakeoverPlan.Pick {
        let content = try fingerprintContent(document, in: context)
        return .init(
            id: document.id, instanceID: document.instanceID, fingerprint: try FallbackFingerprint.hash(content),
            isInTrash: document.deletedAt != nil)
    }

    static func fingerprintContent(_ document: Document, in context: ModelContext) throws -> FallbackFingerprint.Content
    {
        let record = ArchiveExporter.documentRecord(
            document, file: document.file, text: document.text, pdfData: document.file?.pdfData)
        let metadata = try [MetadataKind.tag, .correspondent, .documentType].flatMap {
            try ArchiveImporter.snapshots($0, in: context).snapshots
        }
        return .init(document: record, metadata: metadata, extractedText: document.text?.extractedText)
    }

    /// Fetch only candidate rows, once by instance, id and fork/record target; load blobs only for row 3.
    static func classify(
        _ picks: [FallbackTakeoverPlan.Pick], primary: ModelContainer, record: FallbackTakeoverRecord?
    ) throws -> [UUID: FallbackTakeoverPlan.State] {
        let instances = picks.map(\.instanceID)
        let ids = picks.map(\.id)
        let targets =
            picks.map { FallbackTakeoverPlan.forkIdentity($0).documentInstanceID }
            + (record?.entries.values.map(\.target) ?? [])
        let rows: [FallbackTakeoverPlan.Pick] = try autoreleasepool {
            let context = ModelContext(primary)
            context.autosaveEnabled = false
            let byInstance = try context.fetch(
                FetchDescriptor<Document>(predicate: #Predicate { instances.contains($0.instanceID) }))
            let byID = try context.fetch(FetchDescriptor<Document>(predicate: #Predicate { ids.contains($0.id) }))
            let byTarget = try context.fetch(
                FetchDescriptor<Document>(predicate: #Predicate { targets.contains($0.instanceID) }))
            var seen: Set<PersistentIdentifier> = []
            return DocumentCopies.picks(
                (byInstance + byID + byTarget).filter { seen.insert($0.persistentModelID).inserted }
            )
            .map { .init(id: $0.id, instanceID: $0.instanceID, fingerprint: "", isInTrash: $0.deletedAt != nil) }
        }
        var fingerprints: [UUID: String] = [:]
        var states: [UUID: FallbackTakeoverPlan.State] = [:]
        for pick in picks {
            let entry = record?.entries[pick.instanceID.uuidString]
            var state = FallbackTakeoverPlan.classify(pick, entry: entry, primary: rows)
            if state == .changed {
                let instances = rows.filter { $0.instanceID == pick.instanceID }
                let matches = instances.isEmpty ? rows.filter { $0.id == pick.id } : instances
                for match in matches where fingerprints[match.instanceID] == nil {
                    fingerprints[match.instanceID] = try readPick(match.instanceID, in: primary)?.fingerprint
                }
                let compared = rows.map { row in
                    var row = row
                    row.fingerprint = fingerprints[row.instanceID] ?? ""
                    return row
                }
                state = FallbackTakeoverPlan.classify(pick, entry: entry, primary: compared)
            }
            states[pick.instanceID] = state
        }
        return states
    }
}
