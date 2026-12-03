import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

#if os(macOS)
    import Darwin
#endif

/// Not a test: the re-measure of gate G1 (c) with part 2's real code (pklnx/dokumentum-legacy#14; the coordinator's G1 decision after PR
/// pklnx/dokumentum-legacy#249's review A, and review B's N3). The 250 MB limit applies to the **refresh peak**: on a save the library builds
/// its new snapshot while the old one and the search index's metadata are still held. Off unless
/// `DOKUMENTUM_MEASURE_NOTES_REFRESH` is set; it prints the figures and asserts nothing about them. Two processes, so
/// nothing was allocated before the measurement's `before` (review B, N3):
/// 1. `DOKUMENTUM_MEASURE_NOTES_REFRESH=build:<case>` writes the case's 5,000 documents
///    (`ListQueryNotesMeasurement.makeStore`, cases `a`, `b`, `c`, `c2000`) into `Notes.store` in the directory
///    `DOKUMENTUM_MEASURE_NOTES_STORE` names, and ends;
/// 2. `DOKUMENTUM_MEASURE_NOTES_REFRESH=measure:<case>`, in a new `swift test --filter NotesRefreshMeasurement`
///    process, opens that store and measures.
///
/// The measurement, with the app's own types and nothing modelled:
/// - **launch:** `StoreLibrarySource.snapshot()` (what `LibraryModel` holds), a `SearchIndexer` built to `.ready`
///   (its `SearchIndex.metadataFields`), and the Spotlight pass's read (`SpotlightStoreReader.documents`), dropped;
/// - **one save:** a note edit through `DocumentEditor` on the main context. Then the library's reload (a new snapshot
///   while the old one is still held) and the Spotlight pass's read, both held until the indexer has applied its own
///   update (its metadata read while the index holds the old metadata), then the old snapshot is dropped.
///
/// Figures: the `phys_footprint` delta after the launch and after the save, and the **refresh peak**: the process's
/// lifetime maximum `phys_footprint` (`proc_pid_rusage`, `ri_lifetime_max_phys_footprint`) minus `phys_footprint`
/// before the store was opened. The lifetime maximum before the store was opened is printed too, so a peak from the
/// test runner's own start shows.
struct NotesRefreshMeasurement {
    static let requested = ProcessInfo.processInfo.environment["DOKUMENTUM_MEASURE_NOTES_REFRESH"]
    static let directory = ProcessInfo.processInfo.environment["DOKUMENTUM_MEASURE_NOTES_STORE"]
    static let cases: Set<String> = ["a", "b", "c", "c2000"]

    @Test(.enabled(if: requested != nil, "a measurement, run on request"))
    @MainActor
    func refreshPeakAt5000Documents() async throws {
        let request = try #require(Self.requested).split(separator: ":").map(String.init)
        guard request.count == 2, ["build", "measure"].contains(request[0]), Self.cases.contains(request[1]) else {
            Issue.record("expected build:<case> or measure:<case> with a case of \(Self.cases.sorted())")
            return
        }
        let directory = try #require(Self.directory, "DOKUMENTUM_MEASURE_NOTES_STORE names no directory")
        let url = URL(filePath: directory).appending(path: "Notes.store")
        let measuredCase = request[1]
        if request[0] == "build" {
            #expect(!FileManager.default.fileExists(atPath: url.path), "the store exists already")
            let bytes = try ListQueryNotesMeasurement.makeStore(at: url, case: measuredCase)
            print("G1 refresh, case \(measuredCase): store written, notes \(Self.mb(Int64(bytes))) UTF-8")
            return
        }
        try #require(FileManager.default.fileExists(atPath: url.path), "build:\(measuredCase) first")

        let before = Int64(SearchBenchmark.physFootprint())
        let peakBeforeOpen = Self.lifetimePeak()
        SQLLog.enable()  // before any Core Data container (pklnx/dokumentum-legacy#275)
        let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))

        // The launch.
        let source = StoreLibrarySource(container: container)
        var held = source.snapshot()
        let indexer = SearchIndexer(container: container)
        let recorder = StateRecorder(indexer.updates())
        defer {
            recorder.cancel()
            indexer.stop()
        }
        indexer.start()
        await recorder.ready.wait()
        // The Spotlight pass's read, dropped at the end of its pass.
        let spotlightCount = try SpotlightStoreReader.documents(in: ModelContext(container)).count
        let afterLaunch = Int64(SearchBenchmark.physFootprint())

        // One save: a note edit, then what the save sets off.
        let target = try #require(held.documents.first { !$0.isTrashed }).instanceID
        // New in every run: a run before this one edited the same document.
        let edited = String(repeating: "ü", count: 10) + " geändert " + UUID().uuidString
        #expect(try DocumentEditor(context: container.mainContext).apply(.notes(edited), to: target) == .saved)
        do {
            let fresh = source.snapshot()
            let spotlight = try SpotlightStoreReader.documents(in: ModelContext(container))
            await recorder.ready.wait(for: 2)
            withExtendedLifetime((held, fresh, spotlight)) {}
            held = fresh
        }
        let afterSave = Int64(SearchBenchmark.physFootprint())
        let peak = Self.lifetimePeak()

        #expect(held.documents.first { $0.instanceID == target }?.notes == edited)
        #expect(await indexer.search("geändert").matches == [target])
        let lines = [
            "G1 refresh, case \(measuredCase): \(held.documents.count) documents, \(spotlightCount) live, fresh process",
            "  phys_footprint before opening the store \(Self.mb(before)); lifetime peak before opening "
                + "\(Self.mb(peakBeforeOpen))",
            "  delta after the launch (snapshot + index held) \(Self.mb(afterLaunch - before)); after one save "
                + "\(Self.mb(afterSave - before))",
            "  refresh peak (lifetime max phys_footprint - before) \(Self.mb(peak - before))",
        ]
        withExtendedLifetime(held) {
            for line in lines { print(line) }
        }
    }

    static func mb(_ bytes: Int64) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }

    /// The process's lifetime maximum `phys_footprint` in bytes; 0 if it cannot be read (and on iOS, where
    /// `proc_pid_rusage` is not available: the measurement runs on the Mac).
    static func lifetimePeak() -> Int64 {
        #if os(macOS)
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
                }
            }
            return result == 0 ? Int64(usage.ri_lifetime_max_phys_footprint) : 0
        #else
            return 0
        #endif
    }
}
