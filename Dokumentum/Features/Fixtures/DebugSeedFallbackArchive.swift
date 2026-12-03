#if DEBUG
    import DokumentumCore
    import DokumentumKit
    import Foundation
    import SwiftData

    /// `-DebugSeedFallbackArchive <n>` and `-DebugSeedFallbackPDFMegabytes <m>` (Debug builds only; pklnx/dokumentum-legacy#54 item 11, part
    /// 3): the aid of the take-over's device checks 1–3 (#41). Before the store opens, `DokumentumApp.openStore` writes
    /// `n` synthetic documents into the launch's second fallback, `Dokumentum-local.store`, **only when that file is
    /// absent or holds no document**; then the archive opens as usual, so the take-over bar offers them. Each PDF is
    /// small, or about `m` MB of noise that does not compress (device check 3: 30 documents of 4 MB).
    ///
    /// Never in a test run, never on a launch with a `-UITest*` argument, never for an in-memory store, and never when
    /// the fallback is the store's own file. A fallback the guard does not call absent or compatible is left alone. It
    /// writes the real fallback file of a test device on purpose; nothing else does.
    enum DebugSeedFallbackArchive {
        static let argument = "-DebugSeedFallbackArchive"
        static let megabytesArgument = "-DebugSeedFallbackPDFMegabytes"
        /// The most documents and megabytes one launch writes.
        static let countLimit = 200
        static let megabytesLimit = 20

        struct Request: Equatable {
            var count: Int
            /// `nil`: a small one-page PDF.
            var megabytes: Int?
        }

        /// The request of the arguments; `nil` without `-DebugSeedFallbackArchive`, with a count that is not between 1
        /// and `countLimit`, and on every launch with a `-UITest*` argument.
        static func request(arguments: [String]) -> Request? {
            guard !arguments.contains(where: { $0.hasPrefix(TrashPurgeMode.uiTestArgumentPrefix) }),
                let count = value(of: argument, in: arguments), (1...countLimit).contains(count)
            else { return nil }
            let megabytes = value(of: megabytesArgument, in: arguments).map { min(max($0, 1), megabytesLimit) }
            return Request(count: count, megabytes: megabytes)
        }

        private static func value(of name: String, in arguments: [String]) -> Int? {
            guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
            return Int(arguments[index + 1])
        }

        /// Seeds the launch's fallback for `arguments`; does nothing without the request, in a test run, for a store
        /// in memory, or when the fallback is the store's file.
        static func seed(
            arguments: [String], choice: StoreChoice, storeURL: URL, fallbackURL: URL, isRunningTests: Bool
        ) {
            guard !isRunningTests, choice.isOnDisk, let request = request(arguments: arguments),
                !FallbackTakeoverLaunch.sameFile(storeURL, fallbackURL)
            else { return }
            do {
                let written = try write(request, at: fallbackURL)
                Log.store.notice("Debug seed of the fallback archive: \(written, privacy: .public) documents")
            } catch {
                Log.store.error("Debug seed of the fallback archive failed: \(Log.code(of: error), privacy: .public)")
            }
        }

        /// Writes the request's documents into the fallback at `url` and returns how many; `0` when the file holds a
        /// document already or the guard does not call it absent or compatible. A live path is refused first in a test
        /// run (`ArchiveStore.refuseLiveStorePath`).
        @discardableResult
        static func write(_ request: Request, at url: URL) throws -> Int {
            try ArchiveStore.refuseLiveStorePath(url, isRunningTests: TestEnvironment.isRunningTests)
            switch try StoreCompatibility.check(at: url) {
            case .absent, .compatible: break
            case .tooNew, .incompatible, .unreadable: return 0
            }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let container = try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
            let holds = try autoreleasepool {
                let context = ModelContext(container)
                context.autosaveEnabled = false
                return try context.fetchCount(FetchDescriptor<Document>())
            }
            guard holds == 0 else { return 0 }
            let run = String(UUID().uuidString.prefix(6))
            for number in 1...request.count {
                // One document per save and one PDF in memory at a time: 30 × 4 MB stay small.
                try autoreleasepool {
                    let context = ModelContext(container)
                    context.autosaveEnabled = false
                    let title = "Seeded separate document \(number) (\(run))"
                    let created = Date.now
                    let document = Document(title: title, createdAt: created)
                    document.processingState = .done
                    context.insert(document)
                    let pdf =
                        request.megabytes.map { SyncLabGenerator.largePDF(bytes: $0 * 1_000_000) }
                        ?? SyntheticPDF.make(pages: [[title]])
                    let file = DocumentFile(documentID: document.id, pdfData: pdf, createdAt: created)
                    context.insert(file)
                    document.file = file
                    document.fileSize = pdf.count
                    let text = DocumentText(documentID: document.id, extractedText: title, createdAt: created)
                    context.insert(text)
                    document.text = text
                    try context.save()
                }
            }
            return request.count
        }
    }
#endif
