import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Not a test: the export's peak memory (pklnx/dokumentum-legacy#17, part 1, N1). Off unless `DOKUMENTUM_MEASURE_ARCHIVE_EXPORT` is set; it
/// prints the figures and asserts nothing about them. Two processes, as `NotesRefreshMeasurement`, so nothing was
/// allocated before the measurement's `before`:
/// 1. `DOKUMENTUM_MEASURE_ARCHIVE_EXPORT=build:<documents>x<bytes>` writes that many documents, each with its own PDF of
///    random gray pixels of about `<bytes>` (external storage), into `Export.store` in the directory
///    `DOKUMENTUM_MEASURE_ARCHIVE_DIR` names, and ends;
/// 2. `DOKUMENTUM_MEASURE_ARCHIVE_EXPORT=measure:<documents>x<bytes>`, in a new `swift test --filter
///    ArchiveExportMeasurement` process, opens that store and exports it into `export/` next to it.
///
/// Figure: the process's lifetime maximum `phys_footprint` (`proc_pid_rusage`) minus `phys_footprint` before the store
/// was opened (the export's peak), and the delta after the export.
struct ArchiveExportMeasurement {
    static let requested = ProcessInfo.processInfo.environment["DOKUMENTUM_MEASURE_ARCHIVE_EXPORT"]
    static let directory = ProcessInfo.processInfo.environment["DOKUMENTUM_MEASURE_ARCHIVE_DIR"]

    /// `DOKUMENTUM_MEASURE_ARCHIVE_EXPORT=sample` exports a few synthetic documents into the directory, for a look at
    /// the folder in the Finder.
    @Test(.enabled(if: requested == "sample", "a sample folder, written on request"))
    func sampleFolder() async throws {
        let directory = URL(filePath: try #require(Self.directory, "DOKUMENTUM_MEASURE_ARCHIVE_DIR names no directory"))
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        let household = DokumentumCore.Tag(name: "Haushalt")
        let energy = DokumentumCore.Tag(name: "Strom")
        energy.parent = household
        let utility = Correspondent(name: "Stadtwerke Musterstadt")
        let landlord = Correspondent(name: "Hausverwaltung Beispiel GmbH")
        let invoice = DocumentType(name: "Rechnung")
        let contract = DocumentType(name: "Vertrag")
        for model in [household, energy, utility, landlord, invoice, contract] as [any PersistentModel] {
            context.insert(model)
        }
        context.insert(SavedView(name: "Strom", filter: #"{"text":"strom","tokens":[],"v":1}"#, sortOrder: 1_024))
        let samples: [(String, Double, Correspondent?, DocumentType?, [DokumentumCore.Tag], Bool)] = [
            ("Stromrechnung 10/2026", 1_792_000_000, utility, invoice, [energy], false),
            ("Mietvertrag Musterstraße 1", 1_760_000_000, landlord, contract, [household], false),
            ("Nebenkostenabrechnung 2025", 1_790_000_000, landlord, invoice, [household], false),
            ("", 1_793_000_000, nil, nil, [], false),
            ("Alte Quittung", 1_700_000_000, nil, nil, [], true),
        ]
        for (index, sample) in samples.enumerated() {
            let date = Date(timeIntervalSince1970: sample.1)
            let document = Document(title: sample.0, createdAt: date)
            document.originalFileName = "Scan \(index + 1).pdf"
            (document.correspondent, document.documentType, document.tags) = (sample.2, sample.3, sample.4)
            let pages = ["\(sample.0.isEmpty ? "Scan" : sample.0), Seite 1", "Seite 2"]
            let pdf = TestPDF.make(pages: pages)
            (document.pageCount, document.fileSize, document.processingStateRaw) = (2, pdf.count, "done")
            document.file = DocumentFile(documentID: document.id, pdfData: pdf, createdAt: date)
            document.text = DocumentText(
                documentID: document.id, extractedText: pages.joined(separator: "\u{0C}"), createdAt: date)
            if sample.5 { document.deletedAt = Date().addingTimeInterval(-86_400) }
            context.insert(document)
        }
        try context.save()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let report = try await ArchiveExporter(appVersion: "sample", appBuild: "0").export(
            from: container, into: directory)
        print("Archive export sample: \(report.folder.path)")
    }

    @Test(.enabled(if: requested?.contains(":") == true, "a measurement, run on request"))
    func exportPeak() async throws {
        let request = try #require(Self.requested).split(separator: ":").map(String.init)
        let shape = request.count == 2 ? request[1].split(separator: "x").compactMap { Int($0) } : []
        guard request.count == 2, ["build", "measure"].contains(request[0]), shape.count == 2 else {
            Issue.record("expected build:<documents>x<bytes> or measure:<documents>x<bytes>")
            return
        }
        let directory = URL(filePath: try #require(Self.directory, "DOKUMENTUM_MEASURE_ARCHIVE_DIR names no directory"))
        let url = directory.appending(path: "Export.store")
        if request[0] == "build" {
            #expect(!FileManager.default.fileExists(atPath: url.path), "the store exists already")
            SQLLog.enable()  // before any Core Data container (pklnx/dokumentum-legacy#275)
            let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
            var bytes = 0
            for index in 0..<shape[0] {
                try autoreleasepool {
                    let context = ModelContext(container)
                    let pdf = ArchiveExportFixtures.noisePDF(pages: 1, bytesPerPage: shape[1])
                    bytes += pdf.count
                    let document = Document(
                        title: "Synthetic \(index)",
                        createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)))
                    document.file = DocumentFile(documentID: document.id, pdfData: pdf)
                    document.text = DocumentText(documentID: document.id, extractedText: "Synthetic text \(index)")
                    context.insert(document)
                    try context.save()
                }
            }
            print("Archive export measurement: store written, \(shape[0]) documents, PDFs \(Self.mb(Int64(bytes)))")
            return
        }
        try #require(FileManager.default.fileExists(atPath: url.path), "build first")
        let target = directory.appending(path: "export")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let before = Int64(SearchBenchmark.physFootprint())
        let peakBeforeOpen = NotesRefreshMeasurement.lifetimePeak()
        SQLLog.enable()  // before any Core Data container (pklnx/dokumentum-legacy#275)
        let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
        let started = ContinuousClock.now
        let report = try await ArchiveExporter(appVersion: "measurement", appBuild: "0").export(
            from: container, into: target)
        let duration = ContinuousClock.now - started
        let after = Int64(SearchBenchmark.physFootprint())
        let peak = NotesRefreshMeasurement.lifetimePeak()
        var written: Int64 = 0
        let enumerator = FileManager.default.enumerator(at: report.folder, includingPropertiesForKeys: [.fileSizeKey])
        while let file = enumerator?.nextObject() as? URL {
            written += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        for line in [
            "Archive export measurement, \(shape[0]) documents of about \(Self.mb(Int64(shape[1]))):",
            "  written: documents \(report.documents), without PDF \(report.withoutPDF.count), \(Self.mb(written)) in \(duration)",
            "  phys_footprint before opening the store \(Self.mb(before)); lifetime peak before opening \(Self.mb(peakBeforeOpen))",
            "  delta after the export \(Self.mb(after - before))",
            "  export peak (lifetime max phys_footprint - before) \(Self.mb(peak - before))",
        ] {
            print(line)
        }
    }

    static func mb(_ bytes: Int64) -> String { String(format: "%.1f MB", Double(bytes) / 1_048_576) }
}
