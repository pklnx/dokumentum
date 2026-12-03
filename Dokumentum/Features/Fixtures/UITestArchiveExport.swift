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

    /// `-UITestArchiveExport <mode>` (Debug builds only, pklnx/dokumentum-legacy#17, part 2): File › Export Archive… and the iPhone's "Export
    /// Archive" export into `<tmp>/DokumentumUITestExport` of the app, without the system's folder picker, so a UI test
    /// drives the export without the picker (which shows the device's own files) and no folder is shared between the
    /// test runner and the app. Honoured only with an in-memory store (`-UITestSeed`, `-UITestEmptyStore`), never with
    /// an archive on disk. The folder is emptied at launch and removed when the app terminates.
    ///
    /// - `folder`: the real export. With the samples, the medical invoice first loses its text record (as a text that
    ///   has not arrived by sync yet) and the scanned receipt moves to the Trash, so the result lists a document
    ///   without its PDF (the water bill, which has no file) and one without its text, and counts one from the Trash.
    /// - `missing`: the real export into a folder that does not exist, which fails.
    /// - `hold`: no export: the progress shows 2 of 9 until Cancel, for the progress and the cancellation.
    enum UITestArchiveExport {
        static let argument = "-UITestArchiveExport"

        enum Mode: String {
            case folder, missing, hold
        }

        static func mode(arguments: [String], launchStore: LaunchStore) -> Mode? {
            guard !launchStore.choice.isOnDisk, let index = arguments.firstIndex(of: argument),
                index + 1 < arguments.count
            else { return nil }
            return Mode(rawValue: arguments[index + 1])
        }

        /// `<tmp>/DokumentumUITestExport`, a fixed name in the app's own temporary directory.
        static var folderURL: URL {
            FileManager.default.temporaryDirectory.appending(
                path: "DokumentumUITestExport", directoryHint: .isDirectory)
        }

        /// The app's model for this launch, or `nil` (the live one) without the argument.
        @MainActor
        static func model(
            container: ModelContainer, launchStore: LaunchStore, background: ArchiveExportBackground?
        ) -> ArchiveExportModel? {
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
                Log.archive.error("UI test export folder not prepared: \(Log.code(of: error), privacy: .public)")
            }
            removeFolderWhenTerminating()
            let model: ArchiveExportModel
            switch mode {
            case .folder:
                let live = ArchiveExportModel.liveRun(container: container)
                model = ArchiveExportModel(
                    run: { folder, progress in
                        await prepareSamples(in: container)
                        return try await live(folder, progress)
                    }, background: background)
                model.folderWithoutPicker = folderURL
            case .missing:
                model = ArchiveExportModel(
                    run: ArchiveExportModel.liveRun(container: container), background: background)
                model.folderWithoutPicker = folderURL.appending(path: "missing", directoryHint: .isDirectory)
            case .hold:
                model = ArchiveExportModel(
                    run: { _, progress in
                        progress(ArchiveExportProgress(done: 2, total: 9))
                        await waitForCancellation()
                        throw CancellationError()
                    }, background: background)
                model.folderWithoutPicker = folderURL
            }
            return model
        }

        /// The medical invoice without its text record, the scanned receipt in the Trash; nothing without the samples.
        @MainActor
        static func prepareSamples(in container: ModelContainer) {
            let context = ModelContext(container)
            let invoice = FixtureCatalog.documentID(2)
            let receipt = FixtureCatalog.documentID(9)
            do {
                for document in try context.fetch(FetchDescriptor<Document>()) {
                    if document.instanceID == invoice, let text = document.text {
                        document.text = nil
                        context.delete(text)
                    }
                    if document.instanceID == receipt, document.deletedAt == nil {
                        document.deletedAt = Date()
                    }
                }
                if context.hasChanges { try context.save() }
            } catch {
                Log.archive.error("UI test samples not prepared: \(Log.code(of: error), privacy: .public)")
            }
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
