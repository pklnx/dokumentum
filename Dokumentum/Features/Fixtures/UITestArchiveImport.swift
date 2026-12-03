#if DEBUG
    import DokumentumCore
    import DokumentumKit
    import Foundation
    import SwiftData
    #if os(macOS)
        import AppKit
    #else
        import UIKit
    #endif

    /// `-UITestArchiveImport <mode>` (Debug builds only, pklnx/dokumentum-legacy#268, part 2): File › Import Archive… and the iPhone's "Import
    /// Archive" import an archive folder the app itself wrote into `<tmp>/DokumentumUITestImport`, without the system's
    /// folder picker, so a UI test drives the import without the picker (which shows the device's own files) and no
    /// folder is shared between the test runner and the app. Honoured only with an in-memory store (`-UITestSeed`,
    /// `-UITestEmptyStore`), never with an archive on disk. The folder is emptied at launch and removed when the app
    /// terminates.
    ///
    /// The archive is a real export (`ArchiveExporter`) of a second in-memory store with the samples, written when the
    /// import starts; the check and the import are the real ones unless a mode says otherwise.
    ///
    /// - `plain`: the samples' archive as exported.
    /// - `lists`: the samples and five more documents (`extra`), a saved view with an empty filter, and a
    ///   correspondent, a document type and a tag named as three of the samples' under identities of their own; then
    ///   the folder is changed as no export writes it: one PDF is overwritten (damaged) and one document's folder is
    ///   copied (an identity twice, and one folder more than the manifest counts). The app's store gets a file record
    ///   with the identity of one new document's file (a conflict), and, with the samples, the scanned receipt moves
    ///   to the Trash. So with the samples every list of the result is filled, and the summary warns.
    /// - `unresolved`: `plain`, except that the folder lacks the "Tax" tag record (and the manifest counts one tag
    ///   less), so the samples' documents that carry the tag name a record the folder does not hold: the summary
    ///   shows the line for unresolved references and, as the counts are right, no warning.
    /// - `failed`, `cancelledLists`: `lists`' check and real import, whose report then ends `failed` (code
    ///   `UITest`) or `cancelled`, so the end shows its line above the lists of what the import did until then.
    /// - `blocked`: `plain` on a store that syncs and whose gate is blocked.
    /// - `hold`: `plain`'s real check; the import then shows 2 of 9 until Cancel and ends cancelled with 2 imported.
    /// - `checking`: no check: its progress shows 2 of 9 until Cancel.
    /// - `empty`, `partial`, `newer`, `unreadable`: the real check of a folder it refuses: an empty folder, a folder
    ///   named `….partial`, `plain` with the manifest's version `2.0`, `plain` with a `tags.json` that is no JSON.
    enum UITestArchiveImport {
        static let argument = "-UITestArchiveImport"

        enum Mode: String {
            case plain, lists, unresolved, failed, cancelledLists, blocked, hold, checking, empty, partial, newer,
                unreadable
        }

        static func mode(arguments: [String], launchStore: LaunchStore) -> Mode? {
            guard !launchStore.choice.isOnDisk, let index = arguments.firstIndex(of: argument),
                index + 1 < arguments.count
            else { return nil }
            return Mode(rawValue: arguments[index + 1])
        }

        /// `<tmp>/DokumentumUITestImport`, a fixed name in the app's own temporary directory.
        static var folderURL: URL {
            FileManager.default.temporaryDirectory.appending(
                path: "DokumentumUITestImport", directoryHint: .isDirectory)
        }

        /// The `instanceID`s of what `lists` adds (kind 7, apart from the samples' kinds): the five documents by
        /// number, the file record of the conflict, the saved view.
        static func extraID(_ number: Int) -> UUID { FixtureCatalog.id(kind: 7, number) }
        static let imported = extraID(1)
        static let damaged = extraID(2)
        static let withoutPDF = extraID(3)
        static let conflict = extraID(4)
        static let duplicate = extraID(5)
        static let conflictFile = extraID(40)
        static let emptyView = extraID(50)
        /// The scanned receipt, in the Trash of the importing store.
        static let inTrash = FixtureCatalog.documentID(9)

        /// The app's model for this launch, or `nil` (the live one) without the argument.
        @MainActor
        static func model(
            container: ModelContainer, deviceID: String, launchStore: LaunchStore, background: ArchiveImportBackground?
        ) -> ArchiveImportModel? {
            guard let mode = mode(arguments: ProcessInfo.processInfo.arguments, launchStore: launchStore) else {
                return nil
            }
            let manager = FileManager.default
            do {
                if manager.fileExists(atPath: folderURL.path(percentEncoded: false)) {
                    try manager.removeItem(at: folderURL)
                }
                try manager.createDirectory(at: folderURL, withIntermediateDirectories: true)
            } catch {
                Log.archive.error("UI test import folder not prepared: \(Log.code(of: error), privacy: .public)")
            }
            removeFolderWhenTerminating()
            let live = ArchiveImportModel.liveCheck(container: container, deviceID: deviceID)
            let check: ArchiveImportModel.Check
            switch mode {
            case .plain, .blocked:
                check = { _, progress in try await live(try await export(), progress) }
            case .lists:
                check = { _, progress in
                    let folder = try await export(extra: true)
                    try change(folder)
                    try await prepareStore(container)
                    return try await live(folder, progress)
                }
            case .unresolved:
                check = { _, progress in
                    let folder = try await export()
                    try dropTaxTag(from: folder)
                    return try await live(folder, progress)
                }
            case .failed:
                check = endingAs(.failed(code: "UITest"), container: container, live: live)
            case .cancelledLists:
                check = endingAs(.cancelled, container: container, live: live)
            case .hold:
                check = { _, progress in
                    let checked = try await live(try await export(), progress)
                    return ArchiveImportModel.Checked(summary: checked.summary) { progress in
                        progress(ArchiveImportProgress(done: 2, total: 9))
                        await waitForCancellation()
                        var report = ArchiveImportReport()
                        report.end = .cancelled
                        report.imported = 2
                        return report
                    }
                }
            case .checking:
                check = { _, progress in
                    progress(ArchiveImportProgress(done: 2, total: 9))
                    await waitForCancellation()
                    throw CancellationError()
                }
            case .empty:
                check = { _, progress in try await live(folderURL, progress) }
            case .partial:
                check = { _, progress in
                    let partial = folderURL.appending(
                        path: "Dokumentum Archive 2026-11-17 0900" + ArchiveFormat.partialSuffix,
                        directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
                    return try await live(partial, progress)
                }
            case .newer:
                check = { _, progress in
                    let folder = try await export()
                    let manifest = folder.appending(path: ArchiveFormat.manifestFile)
                    var object =
                        try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any] ?? [:]
                    object["version"] = "2.0"
                    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: manifest)
                    return try await live(folder, progress)
                }
            case .unreadable:
                check = { _, progress in
                    let folder = try await export()
                    try Data("no JSON".utf8).write(to: folder.appending(path: ArchiveFormat.tagsFile))
                    return try await live(folder, progress)
                }
            }
            let model = ArchiveImportModel(
                check: check, gate: { mode == .blocked ? .blocked : .open }, syncs: mode == .blocked,
                background: background)
            model.folderWithoutPicker = folderURL
            return model
        }

        /// `lists`' check, whose real import returns its report with `end` replaced: the lists are the real ones.
        private static func endingAs(
            _ end: ArchiveImportReport.End, container: ModelContainer, live: @escaping ArchiveImportModel.Check
        ) -> ArchiveImportModel.Check {
            { _, progress in
                let folder = try await export(extra: true)
                try change(folder)
                try await prepareStore(container)
                let checked = try await live(folder, progress)
                return ArchiveImportModel.Checked(summary: checked.summary) { progress in
                    var report = await checked.run(progress)
                    report.end = end
                    return report
                }
            }
        }

        /// Removes the "Tax" tag from `tags.json` and lowers the manifest's tag count by one, so the folder is
        /// consistent in itself and only the references to the tag are unresolved.
        private static func dropTaxTag(from folder: URL) throws {
            let tagsFile = folder.appending(path: ArchiveFormat.tagsFile)
            let tags = try JSONSerialization.jsonObject(with: Data(contentsOf: tagsFile)) as? [[String: Any]] ?? []
            let tax = FixtureCatalog.tax.instanceID
            let kept = tags.filter { ($0["instanceID"] as? String).flatMap(UUID.init(uuidString:)) != tax }
            precondition(kept.count == tags.count - 1, "the Tax tag is not in tags.json")
            try JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys]).write(to: tagsFile)
            let manifest = folder.appending(path: ArchiveFormat.manifestFile)
            var object = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any] ?? [:]
            var counts = object["counts"] as? [String: Any] ?? [:]
            counts["tags"] = kept.count
            object["counts"] = counts
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: manifest)
        }

        /// Exports a new in-memory store with the samples (and `extra`) into `folderURL`; returns the archive folder.
        @MainActor
        static func export(extra: Bool = false) async throws -> URL {
            let source = ArchiveStore.makeContainer(
                for: .inMemory(seed: true), seed: { FixtureSeeder.seedForUITests($0) }
            ).requireOpened().container
            if extra { try addExtra(to: source) }
            let exporter = ArchiveExporter(appVersion: "UITest", appBuild: "0")
            return try await exporter.export(from: source, into: folderURL).folder
        }

        /// What `lists` adds to the exporting store.
        @MainActor
        static func addExtra(to source: ModelContainer) throws {
            let context = ModelContext(source)
            let correspondent = Correspondent(name: FixtureCatalog.stadtwerke.name)
            let documentType = DocumentType(name: FixtureCatalog.invoice.name)
            let tag = Tag(name: FixtureCatalog.tax.name)
            (correspondent.instanceID, documentType.instanceID, tag.instanceID) = (
                extraID(20), extraID(21), extraID(22)
            )
            context.insert(correspondent)
            context.insert(documentType)
            context.insert(tag)

            func document(_ instanceID: UUID, _ title: String, second: TimeInterval, pdf: Bool) -> Document {
                let created = Date(timeIntervalSince1970: 1_790_000_000 + second)
                let document = Document(id: instanceID, title: title, createdAt: created)
                document.instanceID = instanceID
                document.processingState = .done
                context.insert(document)
                let file = DocumentFile(
                    documentID: document.id, pdfData: pdf ? SyntheticPDF.make(pages: [[title]]) : nil,
                    createdAt: created)
                context.insert(file)
                document.file = file
                if pdf {
                    let text = DocumentText(documentID: document.id, extractedText: title, createdAt: created)
                    context.insert(text)
                    document.text = text
                }
                return document
            }
            let rental = document(imported, "Mietvertrag", second: 1, pdf: true)
            rental.correspondent = correspondent
            rental.documentType = documentType
            rental.tags = [tag]
            _ = document(damaged, "Kontoauszug", second: 2, pdf: true)
            // A file record whose data has not arrived, no text, not processed: without PDF, and waiting for its text.
            let warranty = document(withoutPDF, "Garantieschein", second: 3, pdf: false)
            warranty.processingState = .pending
            let assessment = document(conflict, "Steuerbescheid", second: 4, pdf: true)
            assessment.file?.instanceID = conflictFile
            _ = document(duplicate, "Zeugnis", second: 5, pdf: true)
            let view = SavedView(
                name: "Alles", filter: "", sortOrder: 9, createdAt: Date(timeIntervalSince1970: 1_790_000_006))
            view.instanceID = emptyView
            context.insert(view)
            try context.save()
        }

        /// Changes the exported folder as no export writes it: the PDF of `damaged` gets other bytes, and the folder
        /// of `duplicate` is copied.
        static func change(_ folder: URL) throws {
            let archive = try ArchiveFolder.read(at: folder)
            if let pdf = archive.documents.first(where: { $0.record.instanceID == damaged })?.pdf {
                try Data("%PDF damaged".utf8).write(to: pdf)
            }
            if let copied = archive.documents.first(where: { $0.record.instanceID == duplicate }) {
                let documents = folder.appending(path: ArchiveFormat.documentsFolder, directoryHint: .isDirectory)
                try FileManager.default.copyItem(
                    at: documents.appending(path: copied.folderName, directoryHint: .isDirectory),
                    to: documents.appending(path: copied.folderName + " 2", directoryHint: .isDirectory))
            }
        }

        /// The importing store before the check: a file record with the identity of `conflict`'s file, and the
        /// scanned receipt (with the samples) in the Trash.
        @MainActor
        static func prepareStore(_ container: ModelContainer) throws {
            let context = ModelContext(container)
            let fileID = conflictFile
            if try context.fetchCount(FetchDescriptor<DocumentFile>(predicate: #Predicate { $0.instanceID == fileID }))
                == 0
            {
                let file = DocumentFile(documentID: extraID(41), pdfData: nil)
                file.instanceID = conflictFile
                context.insert(file)
            }
            let receipt = inTrash
            for document in try context.fetch(
                FetchDescriptor<Document>(predicate: #Predicate { $0.instanceID == receipt }))
            where document.deletedAt == nil {
                document.deletedAt = Date()
            }
            if context.hasChanges { try context.save() }
        }

        /// Returns once the task is cancelled; never sleeps.
        private static func waitForCancellation() async {
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            await withTaskCancellationHandler {
                for await _ in stream {}
            } onCancel: {
                continuation.finish()
            }
        }

        @MainActor
        private static func removeFolderWhenTerminating() {
            #if os(macOS)
                let name = NSApplication.willTerminateNotification
            #else
                let name = UIApplication.willTerminateNotification
            #endif
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                try? FileManager.default.removeItem(at: folderURL)
            }
        }
    }
#endif
