import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Not a test: gate G1 of pklnx/dokumentum-legacy#14's plan (Revision 1, R1.4, with the coordinator's RN1), the cost of `Document.notes` in
/// the three list reads of every save. SwiftData on 27 reads every column of a fetched `Document` (DW4), so every note
/// is loaded with every list. Off unless `DOKUMENTUM_MEASURE_LIST_NOTES` names a case; it prints the figures and
/// asserts nothing about them. Run each case in a process of its own (`swift test --filter
/// ListQueryNotesMeasurement`), so the memory figures do not include an earlier case's store:
/// - `a`: every note empty;
/// - `b`: 5 % of the documents with a 500-character note, the realistic case;
/// - `c`: every note at both caps of `NoteLimits`, 10,000 "ä" (10,000 characters, 20,000 bytes);
/// - `c2000`: every note at the lower caps the gate falls back to, 2,000 four-byte characters (8,000 bytes).
///
/// Case `0`, the same documents in a V3 store, is this file copied unchanged into a worktree at the last V3 commit
/// (`main` after pklnx/dokumentum-legacy#240) and run there with `swift test --filter ListQueryNotesMeasurement -Xswiftc -DG1_V3_BASELINE` and
/// `DOKUMENTUM_MEASURE_LIST_NOTES=0`: the flag compiles out the two uses of `notes`, and `copies()` holds nothing, so
/// case `0` has only the figure without copies. Any other case value fails the run instead of measuring.
///
/// For each case: 5,000 documents in a store on disk; the time of each read (`StoreLibrarySource.read` on the main
/// context, `SearchStoreReader.metadata` and `SpotlightStoreReader.documents` in contexts of their own), their sum per
/// save, each the median of 5 rounds after one cold round; and the `phys_footprint` delta of the cold round, with the
/// three results held. Part 1 maps no note into `LibraryDocument`, so the delta is also given with two retained copies
/// of every note, the shape part 2 gives `LibrarySnapshot` and `SearchIndex.metadataFields`.
struct ListQueryNotesMeasurement {
    static let requested = ProcessInfo.processInfo.environment["DOKUMENTUM_MEASURE_LIST_NOTES"]
    static let count = 5_000
    static let rounds = 5
    /// The cases this build can measure.
    #if G1_V3_BASELINE
        static let cases: Set<String> = ["0"]
    #else
        static let cases: Set<String> = ["a", "b", "c", "c2000"]
    #endif

    /// The note of document `index` in `measuredCase`.
    static func note(_ index: Int, _ measuredCase: String) -> String {
        switch measuredCase {
        case "b":
            guard index % 20 == 0 else { return "" }
            let sentence = "Rechnung \(index) bezahlt am 3. Dezember, Überweisung an die Stadtwerke Musterstadt. "
            return String(String(repeating: sentence, count: 10).prefix(500))
        case "c": return String(repeating: "ä", count: 10_000)
        case "c2000": return String(repeating: "\u{1F600}", count: 2_000)
        default: return ""
        }
    }

    @Test(.enabled(if: requested != nil, "a measurement, run on request"))
    @MainActor
    func listReadsAt5000Documents() throws {
        let measuredCase = try #require(Self.requested)
        guard Self.cases.contains(measuredCase) else {
            Issue.record("unknown case \(measuredCase); this build measures \(Self.cases.sorted())")
            return
        }
        let url = try TestSupport.makeTemporaryDirectory().appending(path: "Notes-\(measuredCase).store")
        let noteBytes = try Self.makeStore(at: url, case: measuredCase)

        SQLLog.enable()  // before any Core Data container (pklnx/dokumentum-legacy#275)
        let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
        let clock = ContinuousClock()
        func time<T>(_ read: () throws -> T) rethrows -> (T, Double) {
            let start = clock.now
            let value = try read()
            let elapsed = clock.now - start
            return (value, Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15)
        }

        // The cold round, with its memory.
        let before = SearchBenchmark.physFootprint()
        let (snapshot, _) = try time { try StoreLibrarySource.read(in: container.mainContext) }
        let (metadata, _) = try time { try SearchStoreReader.metadata(in: ModelContext(container)) }
        let (spotlight, _) = try time { try SpotlightStoreReader.documents(in: ModelContext(container)) }
        let afterReads = SearchBenchmark.physFootprint()
        // Two retained copies of every note, as part 2's snapshot and index metadata will hold them.
        func copies() throws -> [String] {
            #if G1_V3_BASELINE
                return []
            #else
                return try ModelContext(container).fetch(FetchDescriptor<Document>()).map {
                    String(decoding: Array($0.notes.utf8), as: UTF8.self)
                }
            #endif
        }
        let retained = [try copies(), try copies()]
        let afterCopies = SearchBenchmark.physFootprint()

        // The timed rounds.
        var main: [Double] = []
        var search: [Double] = []
        var spot: [Double] = []
        var sums: [Double] = []
        for _ in 0..<Self.rounds {
            let (_, a) = try time { try StoreLibrarySource.read(in: container.mainContext) }
            let (_, b) = try time { try SearchStoreReader.metadata(in: ModelContext(container)) }
            let (_, c) = try time { try SpotlightStoreReader.documents(in: ModelContext(container)) }
            main.append(a)
            search.append(b)
            spot.append(c)
            sums.append(a + b + c)
        }
        func median(_ values: [Double]) -> String { String(format: "%.1f ms", values.sorted()[values.count / 2]) }
        func mb(_ bytes: Int64) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        let lines = [
            "G1 case \(measuredCase): \(Self.count) documents, notes \(mb(Int64(noteBytes))) UTF-8",
            "  per save (median of \(Self.rounds)): \(median(sums)); snapshot \(median(main)), search metadata "
                + "\(median(search)), Spotlight \(median(spot))",
            "  phys_footprint delta, cold round: three reads held \(mb(Int64(afterReads) - Int64(before))); "
                + "plus two retained copies of the notes \(mb(Int64(afterCopies) - Int64(before)))",
        ]
        withExtendedLifetime((snapshot, metadata, spotlight, retained)) {
            for line in lines { print(line) }
        }
        #expect(snapshot.documents.count == Self.count)
    }

    /// Writes the case's 5,000 documents into a new store at `url` and returns the notes' UTF-8 bytes. Also the store of
    /// `NotesRefreshMeasurement` (pklnx/dokumentum-legacy#14, part 2), which a later process opens.
    static func makeStore(at url: URL, case measuredCase: String) throws -> Int {
        var noteBytes = 0
        do {
            SQLLog.enable()  // before any Core Data container (pklnx/dokumentum-legacy#275)
            let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
            let context = ModelContext(container)
            let correspondents = (0..<20).map { Correspondent(name: "Korrespondent \($0)") }
            let types = (0..<5).map { DocumentType(name: "Typ \($0)") }
            let tags = (0..<30).map { DokumentumCore.Tag(name: "Tag \($0)") }
            for record in correspondents as [any PersistentModel] + types + tags { context.insert(record) }
            let start = Date(timeIntervalSinceReferenceDate: 700_000_000)
            for index in 0..<Self.count {
                let document = Document(
                    title: "Dokument \(index) Stromrechnung", createdAt: start.addingTimeInterval(Double(index) * 600))
                let note = Self.note(index, measuredCase)
                noteBytes += note.utf8.count
                #if !G1_V3_BASELINE
                    document.notes = note
                #endif
                document.originalFileName = "scan-\(index).pdf"
                document.contentHash = String(repeating: String(format: "%02x", index % 256), count: 32)
                document.pageCount = 1 + index % 4
                document.isInbox = index % 7 == 0
                if index % 50 == 0 { document.deletedAt = start.addingTimeInterval(Double(index)) }
                context.insert(document)
                document.correspondent = correspondents[index % correspondents.count]
                document.documentType = types[index % types.count]
                document.tags = [tags[index % tags.count], tags[(index * 7 + 3) % tags.count]]
                if index % 500 == 499 { try context.save() }
            }
            try context.save()
        }
        return noteBytes
    }
}
