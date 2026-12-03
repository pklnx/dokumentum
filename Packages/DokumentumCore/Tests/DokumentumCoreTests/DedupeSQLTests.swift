import DokumentumCoreTestSupport
import DokumentumKit
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Pass 6's plan reads no blob (#32, part 3b, pklnx/dokumentum-legacy#362; plan rev 4 on #38, 1.2): it plans on the repair's planning read,
/// whose SQL is unchanged (`RepairSQLTests`), so no statement before the applier's first read of a group selects from
/// `ZDOCUMENTFILE`, `ZDOCUMENTTHUMBNAIL` or `ZDOCUMENTTEXT` other than the rows without a document (`ZDOCUMENT IS NULL`).
/// The applier's own statements (the re-check by `ZID`, the blob rows it loads, the delete and its cascade) are written
/// to the file `DOKUMENTUM_DEDUPE_SQL` names, for the PR body.
///
/// Synchronous on purpose: `SQLLog` records the statements of one thread. Runs under `swift test` on macOS only
/// (`SQLLog.isReadable`).
struct DedupeSQLTests {
    /// Five groups of two importer copies, each row with a 200 KB file, a thumbnail and a text.
    private func seed(_ store: DedupeStoreFixture) throws {
        for _ in 0..<5 {
            try store.insert([
                DedupeSpec("K", token: 1).with { $0.pdf = Data(count: 200_000) },
                DedupeSpec("L", token: 2).with { $0.pdf = Data(count: 200_000) },
            ])
        }
    }

    private static func blobSelects(_ statements: [String]) -> [String] {
        statements.filter { statement in
            statement.hasPrefix("SELECT")
                && RepairSQLTests.blobTables.contains { SQLLog.statement(statement, names: $0) }
                && !statement.contains("t0.ZDOCUMENT IS NULL")
        }
    }

    /// With `.never` the pass plans and gates and reads nothing more. *Counter-proof:* prefetching `file` in the
    /// planning read selects from `ZDOCUMENTFILE`.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func thePlanReadsNoBlobTable() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try seed(store)

        let recording = try SQLLog.Recording()
        let report = try store.run(.never)
        let statements = try await recording.statements()

        #expect(report.dedupe.ran)
        #expect(report.dedupe.counts.settling == 5)
        #expect(statements.contains { $0.contains("FROM ZDOCUMENT t0") }, "no SELECT on ZDOCUMENT: \(statements)")
        #expect(Self.blobSelects(statements).isEmpty, "\(Self.blobSelects(statements))")
        #expect(!statements.contains { $0.contains("t0.ZID =") }, "no group is read again")
    }

    /// With `.noGate` the applier deletes the five losers in one save; nothing before its first re-check of a group
    /// reads a blob, and the delete reaches the document rows.
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ))
    func theApplierStatementsAreRecorded() async throws {
        let store = try DedupeStoreFixture()
        defer { store.remove() }
        try seed(store)

        let recording = try SQLLog.Recording()
        let report = try store.run()
        let statements = try await recording.statements()

        #expect(report.dedupe.applied.count == 5)
        #expect(report.dedupe.saves == 1)
        let firstRecheck = try #require(statements.firstIndex { $0.contains("t0.ZID =") }, "\(statements)")
        let planning = Array(statements[..<firstRecheck])
        #expect(Self.blobSelects(planning).isEmpty, "\(Self.blobSelects(planning))")
        #expect(statements.contains { $0.hasPrefix("DELETE FROM ZDOCUMENT ") }, "\(statements)")
        if let path = ProcessInfo.processInfo.environment["DOKUMENTUM_DEDUPE_SQL"] {
            try statements.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
