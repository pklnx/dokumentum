import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

/// How the export writes its folder (pklnx/dokumentum-legacy#17, part 1; plan §2, N11): `….partial` first, `manifest.json` last, a rename that
/// never replaces, and on a cancellation or an error only the folder it created removed. Cancellation comes from the
/// progress callback (a signal, no delay) and errors through the writer seam.
struct ArchiveExporterWritingTests {
    typealias F = ArchiveExportFixtures

    /// Three documents, so an export has a "between documents".
    static func container(documents: Int = 3) throws -> ModelContainer {
        let container = try TestSupport.makeContainer()
        let context = ModelContext(container)
        for index in 0..<documents {
            let document = Document(title: "Brief \(index)", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
            document.file = DocumentFile(documentID: document.id, pdfData: TestPDF.make(pages: ["Brief \(index)"]))
            context.insert(document)
        }
        try context.save()
        return container
    }

    /// A folder the user already has next to where the export goes, with a file in it.
    static func sibling(in parent: URL) throws -> URL {
        let sibling = parent.appending(path: "Steuer 2025", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)
        try Data("mine".utf8).write(to: sibling.appending(path: "notiz.txt"))
        return sibling
    }

    static func contents(_ folder: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// Cancelled from the progress callback after the first document: the export throws `CancellationError` and
    /// leaves nothing of its own; the user's folder next to it stays as it was.
    @Test func aCancellationLeavesNoFolder() async throws {
        let container = try Self.container()
        let parent = try TestSupport.makeTemporaryDirectory()
        let sibling = try Self.sibling(in: parent)
        let sawPartial = Mutex(false)
        let exporter = F.exporter()
        // Its own task, so the cancellation the callback signals reaches the export and not the test.
        let export = Task {
            try await exporter.export(from: container, into: parent) { progress in
                guard progress.done == 1 else { return }
                let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
                sawPartial.withLock { $0 = names.contains(F.folderName + ".partial") }
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        // The export awaits nothing that could hold it: it ends, by the cancellation or by an error.
        await #expect(throws: CancellationError.self) { _ = try await export.value }
        #expect(sawPartial.withLock { $0 }, "the partial folder existed while the export ran")
        #expect(try Self.contents(parent) == ["Steuer 2025"])
        #expect(try Self.contents(sibling) == ["notiz.txt"])
        #expect(try Data(contentsOf: sibling.appending(path: "notiz.txt")) == Data("mine".utf8))
    }

    /// A write that fails, among the documents, in the metadata or at the manifest: the error comes out, the folder
    /// the export created is gone, and nothing else in the user's folder changed.
    @Test(arguments: ["document.pdf", "tags.json", "manifest.json"])
    func anErrorLeavesNoFolderAndNothingElseTouched(failingFile: String) async throws {
        struct Injected: Error {}
        let container = try Self.container()
        let parent = try TestSupport.makeTemporaryDirectory()
        let sibling = try Self.sibling(in: parent)
        let writes = Mutex(0)
        let hooks = ArchiveExporter.Hooks(write: { data, url in
            if url.lastPathComponent == failingFile,
                writes.withLock({ count in
                    count += 1
                    return count == 2 || failingFile != "document.pdf"
                })
            {
                throw Injected()
            }
            try data.write(to: url, options: .withoutOverwriting)
        })
        await #expect(throws: Injected.self) { _ = try await F.export(container, hooks: hooks, into: parent) }
        #expect(try Self.contents(parent) == ["Steuer 2025"])
        #expect(try Self.contents(sibling) == ["notiz.txt"])
    }

    /// A folder of the final name exists: the export ends in `<name> 2`, and the existing one is untouched.
    @Test func anExistingFinalNameGetsTwo() async throws {
        let container = try Self.container()
        let parent = try TestSupport.makeTemporaryDirectory()
        let existing = parent.appending(path: F.folderName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
        try Data("old".utf8).write(to: existing.appending(path: "manifest.json"))
        let (report, _) = try await F.export(container, into: parent)
        #expect(report.folder.lastPathComponent == F.folderName + " 2")
        #expect(try Self.contents(existing) == ["manifest.json"])
        #expect(try Data(contentsOf: existing.appending(path: "manifest.json")) == Data("old".utf8))
        #expect(try Self.contents(parent) == [F.folderName, F.folderName + " 2"])
    }

    /// An existing **empty** folder of the final name, which a plain `rename` would replace silently, stays.
    @Test func anExistingEmptyFolderIsNotReplaced() async throws {
        let container = try Self.container()
        let parent = try TestSupport.makeTemporaryDirectory()
        let existing = parent.appending(path: F.folderName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
        let (report, _) = try await F.export(container, into: parent)
        #expect(report.folder.lastPathComponent == F.folderName + " 2")
        #expect(try Self.contents(existing).isEmpty)
        #expect(try Self.contents(report.folder).contains("manifest.json"))
    }

    /// The same on a volume without `RENAME_EXCL` (SMB, exFAT): a check of the name, then a move that never replaces.
    @Test func withoutAnExclusiveRenameAnExistingFolderIsNotReplacedEither() async throws {
        let container = try Self.container()
        let parent = try TestSupport.makeTemporaryDirectory()
        let existing = parent.appending(path: F.folderName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
        let (report, _) = try await F.export(
            container, hooks: ArchiveExporter.Hooks(exclusiveRenameUnsupported: true), into: parent)
        #expect(report.folder.lastPathComponent == F.folderName + " 2")
        #expect(try Self.contents(existing).isEmpty)
        let (second, _) = try await F.export(
            container, hooks: ArchiveExporter.Hooks(exclusiveRenameUnsupported: true), into: parent)
        #expect(second.folder.lastPathComponent == F.folderName + " 3")
    }

    /// A `….partial` folder of an earlier export that was killed is never reused or touched.
    @Test func anExistingPartialFolderIsNotReused() async throws {
        let container = try Self.container()
        let parent = try TestSupport.makeTemporaryDirectory()
        let stale = parent.appending(path: F.folderName + ".partial", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: false)
        try Data("half".utf8).write(to: stale.appending(path: "tags.json"))
        let (report, _) = try await F.export(container, into: parent)
        #expect(report.folder.lastPathComponent == F.folderName)
        #expect(try Self.contents(stale) == ["tags.json"])
        #expect(try Self.contents(parent) == [F.folderName, F.folderName + ".partial"])
    }

    /// A document deleted while the export runs, before its turn, is skipped and counted; the others are written.
    @Test func aDocumentDeletedDuringTheExportIsSkipped() async throws {
        let container = try Self.container()
        let ids = try ModelContext(container).fetch(FetchDescriptor<Document>()).map(\.instanceID)
        let victim = try #require(ids.last)
        let hooks = ArchiveExporter.Hooks(beforeDocument: { instanceID in
            guard instanceID == victim else { return }
            let context = ModelContext(container)
            let target = instanceID
            for document
                in (try? context.fetch(FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == target })))
                ?? []
            {
                context.delete(document)
            }
            try? context.save()
        })
        let (report, _) = try await F.export(container, hooks: hooks)
        #expect(report.gone == 1)
        #expect(report.documents == 2)
        #expect(!(try F.documents(in: report.folder).keys.contains(victim.uuidString)))
        let manifest = try F.object(at: report.folder.appending(path: "manifest.json"))
        #expect((manifest["counts"] as? [String: Int])?["documents"] == 2)
    }

    /// Progress counts every document, from 0 to the total.
    @Test func progressCountsTheDocuments() async throws {
        let container = try Self.container()
        let seen = Mutex<[ArchiveExportProgress]>([])
        _ = try await F.exporter().export(from: container, into: TestSupport.makeTemporaryDirectory()) { progress in
            seen.withLock { $0.append(progress) }
        }
        #expect(seen.withLock { $0 }.map(\.done) == [0, 1, 2, 3])
        #expect(Set(seen.withLock { $0 }.map(\.total)) == [3])
    }
}
