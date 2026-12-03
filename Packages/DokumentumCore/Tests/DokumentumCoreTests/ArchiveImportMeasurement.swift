import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Not a test: the import's peak memory (pklnx/dokumentum-legacy#268, part 1). Off unless `DOKUMENTUM_MEASURE_ARCHIVE_IMPORT` is set; it
/// prints the figures and asserts nothing about them. Two processes, as `ArchiveExportMeasurement`, so nothing was
/// allocated before the measurement's `before`:
/// 1. `DOKUMENTUM_MEASURE_ARCHIVE_IMPORT=build:<documents>x<bytes>` writes an archive folder with that many
///    documents, each with its own PDF of random gray pixels of about `<bytes>`, into `archive/` in the directory
///    `DOKUMENTUM_MEASURE_ARCHIVE_DIR` names, and ends; `build:<documents>x<bytes>x<group>` gives every `<group>`
///    consecutive documents one `id`, so the import saves them as one group (pklnx/dokumentum-legacy#381);
/// 2. `DOKUMENTUM_MEASURE_ARCHIVE_IMPORT=measure:<documents>x<bytes>`, in a new `swift test --filter
///    ArchiveImportMeasurement` process, checks that folder and imports it into a new store `Import.store` next to it.
///
/// Figure: the process's lifetime maximum `phys_footprint` (`proc_pid_rusage`) minus `phys_footprint` before the store
/// was opened, after the check and after the import (the lifetime maximum only grows, so the second covers both).
struct ArchiveImportMeasurement {
    static let requested = ProcessInfo.processInfo.environment["DOKUMENTUM_MEASURE_ARCHIVE_IMPORT"]
    static let directory = ProcessInfo.processInfo.environment["DOKUMENTUM_MEASURE_ARCHIVE_DIR"]

    @Test(.enabled(if: requested?.contains(":") == true, "a measurement, run on request"))
    func importPeak() async throws {
        let request = try #require(Self.requested).split(separator: ":").map(String.init)
        let shape = request.count == 2 ? request[1].split(separator: "x").compactMap { Int($0) } : []
        guard request.count == 2, ["build", "measure"].contains(request[0]), [2, 3].contains(shape.count) else {
            Issue.record("expected build:<documents>x<bytes>[x<group>] or measure:<documents>x<bytes>")
            return
        }
        let group = max(1, shape.count == 3 ? shape[2] : 1)
        let directory = URL(filePath: try #require(Self.directory, "DOKUMENTUM_MEASURE_ARCHIVE_DIR names no directory"))
        let archive = directory.appending(path: "archive")
        if request[0] == "build" {
            #expect(!FileManager.default.fileExists(atPath: archive.path), "the archive exists already")
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
            SQLLog.enable()  // before any Core Data container (pklnx/dokumentum-legacy#275)
            let source = try ArchiveStore.open(
                ArchiveStore.configuration(for: .local, at: directory.appending(path: "Source.store")))
            var groupID = UUID()
            for index in 0..<shape[0] {
                if index % group == 0 { groupID = UUID() }
                try autoreleasepool {
                    let context = ModelContext(source)
                    let pdf = ArchiveExportFixtures.noisePDF(pages: 1, bytesPerPage: shape[1])
                    let document = Document(
                        title: "Synthetic \(index)",
                        createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)))
                    document.id = groupID
                    document.processingStateRaw = "done"
                    document.file = DocumentFile(documentID: document.id, pdfData: pdf)
                    document.text = DocumentText(documentID: document.id, extractedText: "Synthetic text \(index)")
                    context.insert(document)
                    try context.save()
                }
            }
            let report = try await ArchiveExporter(appVersion: "measurement", appBuild: "0").export(
                from: source, into: archive)
            print("Archive import measurement: archive written, \(report.documents) documents, \(report.folder.path)")
            return
        }
        let name = try #require(
            try FileManager.default.contentsOfDirectory(atPath: archive.path).first { !$0.hasPrefix(".") },
            "build first")
        let url = directory.appending(path: "Import.store")
        #expect(!FileManager.default.fileExists(atPath: url.path), "the store exists already")

        let before = Int64(SearchBenchmark.physFootprint())
        let peakBeforeOpen = NotesRefreshMeasurement.lifetimePeak()
        SQLLog.enable()  // before any Core Data container (pklnx/dokumentum-legacy#275)
        let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
        let importer = ArchiveImporter(container: container, deviceID: "measurement")
        let started = ContinuousClock.now
        let check = try await importer.check(archive.appending(path: name))
        let checked = ContinuousClock.now
        let checkPeak = NotesRefreshMeasurement.lifetimePeak()
        let report = await importer.run(check)
        let finished = ContinuousClock.now
        let after = Int64(SearchBenchmark.physFootprint())
        let peak = NotesRefreshMeasurement.lifetimePeak()
        for line in [
            "Archive import measurement, \(shape[0]) documents of about \(ArchiveExportMeasurement.mb(Int64(shape[1]))):",
            "  check: new \(check.summary.new), damaged \(check.summary.damaged.count), in \(checked - started)",
            "  import: \(report.end), imported \(report.imported), saves \(report.saves), in \(finished - checked)",
            "  phys_footprint before opening the store \(ArchiveExportMeasurement.mb(before)); lifetime peak before opening \(ArchiveExportMeasurement.mb(peakBeforeOpen))",
            "  delta after the import \(ArchiveExportMeasurement.mb(after - before))",
            "  check peak (lifetime max phys_footprint - before) \(ArchiveExportMeasurement.mb(checkPeak - before))",
            "  import peak (lifetime max phys_footprint - before) \(ArchiveExportMeasurement.mb(peak - before))",
        ] {
            print(line)
        }
    }
}
