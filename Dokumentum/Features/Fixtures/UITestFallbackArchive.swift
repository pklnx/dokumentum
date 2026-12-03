#if DEBUG
    import DokumentumCore
    import DokumentumKit
    import Foundation
    import Synchronization
    import SwiftData

    /// `-UITestFallbackArchive <mode>` (Debug builds only; pklnx/dokumentum-legacy#54 item 11, part 2), together with `-UITestLocalStore
    /// <name>`: the launch's temporary folder gets a second fallback, `Dokumentum-local.store`, with three documents
    /// (one in the Trash) that the empty main archive does not hold, so the take-over bar shows through the real
    /// inspection and the real take-over. Written by `DokumentumApp.openStore` inside its `-UITestLocalStore` block,
    /// after the folder was emptied and before the store opens, next to `UITestRefusedStore.write`; never anywhere else
    /// (plan delta N7). Without `-UITestLocalStore` the argument does nothing, and no launch with it releases anything
    /// (`FallbackTakeoverLaunch.Kind.uiTestFixture`).
    ///
    /// - `pending`: the real take-over.
    /// - `hold`: the real take-over, held before its third document ("Taking over 2 of 3") until Cancel; it ends
    ///   cancelled with 2 taken over.
    /// - `failed`: the real take-over, failing after its first document: 1 taken over, the rest stays.
    /// - `nothing`: the real take-over, with every PDF read as other bytes, so every document is damaged and nothing is
    ///   taken over.
    /// - `busy`: the take-over excluded as if a backup import or export were busy (`excluded(arguments:)`).
    /// - `blocked`, `noAccount`, `unavailable`: the availability inputs of a syncing archive (plan A9) whose import gate is
    ///   blocked, which has no iCloud account, or whose iCloud is temporarily unavailable. The store, the real gate and
    ///   the release are not changed.
    enum UITestFallbackArchive {
        static let argument = "-UITestFallbackArchive"
        /// `-UITestFallbackMainSamples YES`, with the fixture: the main archive starts with the sample documents instead
        /// of empty, so lists such as Deadlines have rows (and their notices show) next to the take-over bar (pklnx/dokumentum-legacy#437).
        static let mainSamplesArgument = "-UITestFallbackMainSamples"

        enum Mode: String, CaseIterable {
            case pending, hold, failed, nothing, blocked, noAccount, unavailable, busy
        }

        /// The fixture's documents: title and whether it is in the Trash.
        static let documents: [(title: String, inTrash: Bool)] = [
            ("Separate letter", false), ("Separate invoice", false), ("Separate receipt", true),
        ]

        /// The mode of the argument; `nil` without it, with a value that is no mode, or without `-UITestLocalStore`.
        static func mode(arguments: [String]) -> Mode? {
            guard UITestLocalStore.folder(arguments: arguments) != nil, let index = arguments.firstIndex(of: argument),
                arguments.indices.contains(index + 1)
            else { return nil }
            return Mode(rawValue: arguments[index + 1])
        }

        /// The fallback file the fixture writes into `folder`: the one `openStore` names for that folder.
        static func storeURL(in folder: URL) -> URL {
            folder.appending(path: "Dokumentum-local.store")
        }

        /// Writes the fallback into `folder` for the argument; does nothing without it.
        static func write(arguments: [String], in folder: URL) {
            guard mode(arguments: arguments) != nil else { return }
            do {
                try write(in: folder)
                if let index = arguments.firstIndex(of: mainSamplesArgument), arguments.indices.contains(index + 1),
                    arguments[index + 1] == "YES"
                {
                    try writeMainSamples(in: folder)
                }
            } catch {
                Log.store.error("Fallback archive fixture not written: \(Log.code(of: error), privacy: .public)")
            }
        }

        /// Writes `Dokumentum-local.store` with the fixture's documents into `folder`. A live path is refused first, in
        /// every run, as `UITestRefusedStore` does.
        static func write(in folder: URL) throws {
            let url = storeURL(in: folder)
            try ArchiveStore.refuseLiveStorePath(url, isRunningTests: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try autoreleasepool {
                let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
                let context = ModelContext(container)
                context.autosaveEnabled = false
                for (index, entry) in documents.enumerated() {
                    let number = index + 1
                    let created = Date(timeIntervalSince1970: 1_790_100_000 + TimeInterval(number) * 60)
                    let document = Document(
                        id: FixtureCatalog.id(kind: 8, number), title: entry.title, createdAt: created)
                    document.instanceID = FixtureCatalog.id(kind: 8, 100 + number)
                    document.processingState = .done
                    if entry.inTrash { document.deletedAt = created.addingTimeInterval(3_600) }
                    context.insert(document)
                    let file = DocumentFile(
                        documentID: document.id, pdfData: SyntheticPDF.make(pages: [[entry.title]]), createdAt: created)
                    context.insert(file)
                    document.file = file
                    let text = DocumentText(documentID: document.id, extractedText: entry.title, createdAt: created)
                    context.insert(text)
                    document.text = text
                }
                try context.save()
            }
        }

        /// Writes the sample documents into the main archive's file in `folder`, `Dokumentum.store`, which the launch
        /// then opens. Their ids are not the fallback's, so the fallback's three documents stay on offer.
        static func writeMainSamples(in folder: URL) throws {
            let url = folder.appending(path: "Dokumentum.store")
            try ArchiveStore.refuseLiveStorePath(url, isRunningTests: true)
            try autoreleasepool {
                let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
                let context = ModelContext(container)
                context.autosaveEnabled = false
                try FixtureSeeder.write(into: context, instanceIDs: .fixed)
                try context.save()
            }
        }

        /// The availability inputs of `blocked`, `noAccount` and `unavailable` (plan A9): the launch's archive is local,
        /// whose "Take Over" is always on, so these modes stand in for a syncing archive. `nil` for every other mode and
        /// without the fixture.
        static func inputs(arguments: [String]) -> FallbackTakeoverModel.Inputs? {
            switch mode(arguments: arguments) {
            case .blocked: FallbackTakeoverModel.Inputs(syncs: true, syncOff: { nil }, gate: { .blocked })
            case .noAccount: FallbackTakeoverModel.Inputs(syncs: true, syncOff: { .noAccount }, gate: { .open })
            case .unavailable:
                FallbackTakeoverModel.Inputs(syncs: true, syncOff: { .temporarilyUnavailable }, gate: { .open })
            case .pending, .hold, .failed, .nothing, .busy, nil: nil
            }
        }

        /// `busy`: the take-over is excluded as if a backup import or export were busy, so the bar shows that reason
        /// (maintainer decision of 2026-11-24 on pklnx/dokumentum-legacy#433). `nil` for every other mode and without the fixture: the app's
        /// own exclusion stays.
        static func excluded(arguments: [String]) -> (@MainActor () -> Bool)? {
            guard mode(arguments: arguments) == .busy else { return nil }
            return { true }
        }

        /// The take-over's seams for the mode: none for most modes.
        static func hooks(arguments: [String]) -> FallbackArchive.Hooks {
            var hooks = FallbackArchive.Hooks()
            let saves = SaveCounter()
            switch mode(arguments: arguments) {
            case .hold:
                // Before the third document, after the importer reported 2 of 3 (it reports a document once its save
                // and the record's entry are done), so the progress line and the list agree: "Taking over 2 of 3" with
                // two documents in the list (review N3 of pklnx/dokumentum-legacy#433). The importer's hook is synchronous, so it waits on its
                // own thread of the pool for the Cancel, looking every 50 ms, for at most `holdLimit`: a test that
                // forgets to cancel then sees the run fail instead of a held thread (review A, delta N1). A Debug UI-test
                // fixture only.
                hooks.importer.beforeDocument = { _ in
                    guard saves.next() == 3 else { return }
                    let deadline = Date.now.addingTimeInterval(holdLimit)
                    while !Task.isCancelled {
                        guard Date.now < deadline else { throw FixtureFailure() }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    throw CancellationError()
                }
            case .failed:
                hooks.importer.afterSave = { _, inserted in
                    guard !inserted.isEmpty, saves.next() == 1 else { return }
                    throw FixtureFailure()
                }
            case .nothing:
                hooks.importer.read = { _ in Data("%PDF other bytes".utf8) }
            case .pending, .blocked, .noAccount, .unavailable, .busy, nil:
                break
            }
            return hooks
        }

        struct FixtureFailure: Error {}

        /// How long `hold` waits for the Cancel before its run fails.
        static let holdLimit: TimeInterval = 120

        /// Counts the documents (saves or members) of one take-over run.
        final class SaveCounter: Sendable {
            private let count = Mutex(0)

            func next() -> Int {
                count.withLock {
                    $0 += 1
                    return $0
                }
            }
        }
    }
#endif
