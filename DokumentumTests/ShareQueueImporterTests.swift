#if os(iOS)
    import DokumentumCore
    import DokumentumKit
    import DokumentumTestSupport
    import Foundation
    import SwiftData
    import Synchronization
    import Testing

    @testable import Dokumentum

    /// The app's side of the share queue (plan of pklnx/dokumentum-legacy#4, part 4): import, removal only after a save or a duplicate,
    /// attempts and `Failed/`, the crash case, one run at a time, and the guard against the real app group.
    /// In-memory stores and a temporary queue folder per test; nothing touches the app group.
    @MainActor
    struct ShareQueueImporterTests {
        static let date = Date(timeIntervalSinceReferenceDate: 820_000_000)

        /// A queue in a new temporary folder (standing in for the group container), removed after `body`.
        private func withQueue(_ body: (ShareQueue) async throws -> Void) async throws {
            let container = FileManager.default.temporaryDirectory
                .appending(path: "ShareQueueImporterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: container) }
            let queue = try #require(
                ShareQueueImporter.queue(groupContainer: container, isIsolated: true, allowsExternalWork: true))
            try await body(queue)
        }

        private func names(in folder: URL) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        }

        private func documents(in container: ModelContainer) throws -> [Document] {
            try ModelContext(container).fetch(FetchDescriptor<Document>(sortBy: [SortDescriptor(\.createdAt)]))
        }

        /// Runs `importer` once and waits for the run's end.
        @discardableResult
        private func runOnce(_ importer: ShareQueueImporter) async -> ImportReport? {
            let finished = TestSignal()
            let report = Mutex<ImportReport?>(nil)
            importer.didFinishRun = { finishedReport in
                report.withLock { $0 = finishedReport }
                finished.fire()
            }
            importer.requestRun()
            await finished.wait()
            importer.didFinishRun = nil
            return report.withLock { $0 }
        }

        @Test func anItemBecomesAnInboxDocumentAndIsRemoved() async throws {
            try await withQueue { queue in
                let container = try makeInMemoryContainer()
                let pdf = SyntheticPDF.make(pages: [["Stadtwerke"], ["Seite 2"]])
                try queue.add(data: pdf, originalFileName: "Stromrechnung.pdf", typeIdentifier: "com.adobe.pdf")
                let importer = ShareQueueImporter(
                    runner: ShareQueueRunner(
                        queue: queue,
                        importer: DocumentImporter(
                            container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url)))

                let report = try #require(await runOnce(importer))

                let document = try #require(try documents(in: container).first)
                #expect(try documents(in: container).count == 1)
                #expect(document.title == "Stromrechnung")
                #expect(document.originalFileName == "Stromrechnung.pdf")
                #expect(document.source == .file)
                #expect(document.isInbox)
                #expect(document.pageCount == 2)
                #expect(document.contentHash == ContentHash.sha256(pdf))
                #expect(document.file?.pdfData == pdf)
                #expect(report.imported == [document.instanceID])
                #expect(names(in: queue.itemsFolder).isEmpty, "the item is removed after the save")
                #expect(names(in: queue.failedFolder).isEmpty)
                #expect(importer.reports.isEmpty, "a run that imported everything shows no notice (PQ4)")
            }
        }

        @Test func anImageItemBecomesAnImageDocument() async throws {
            try await withQueue { queue in
                let container = try makeInMemoryContainer()
                let jpeg = SyntheticImage.makePortraitPhoto(lines: ["Kassenbon"])
                try queue.add(data: jpeg, originalFileName: "Kassenbon", typeIdentifier: "public.jpeg")
                let importer = ShareQueueImporter(
                    runner: ShareQueueRunner(
                        queue: queue,
                        importer: DocumentImporter(
                            container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url)))

                await runOnce(importer)

                let document = try #require(try documents(in: container).first)
                #expect(document.source == .image, "the item's type decides, not its name")
                #expect(document.title == "Kassenbon")
                #expect(document.contentHash == ContentHash.sha256(jpeg))
                #expect(names(in: queue.itemsFolder).isEmpty)
            }
        }

        /// A PDF that the sending app declared as an image (pklnx/dokumentum-legacy#86): the bytes decide, so it keeps every page and is
        /// stored as it came; the same bytes as a PDF afterwards are a duplicate of it.
        @Test func aPDFItemLabelledAsAnImageKeepsItsPages() async throws {
            try await withQueue { queue in
                let container = try makeInMemoryContainer()
                let documentImporter = DocumentImporter(
                    container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url)
                let pdf = SyntheticPDF.make(pages: [["Vertrag"], ["Seite 2"], ["Seite 3"]])
                try queue.add(data: pdf, originalFileName: "Vertrag.png", typeIdentifier: "public.png")
                let importer = ShareQueueImporter(runner: ShareQueueRunner(queue: queue, importer: documentImporter))

                let report = try #require(await runOnce(importer))

                let document = try #require(try documents(in: container).first)
                #expect(try documents(in: container).count == 1)
                #expect(report.imported == [document.instanceID])
                #expect(document.pageCount == 3, "every page, not the first one rasterized")
                #expect(document.source == .file)
                #expect(document.file?.pdfData == pdf, "stored as it came")
                #expect(document.contentHash == ContentHash.sha256(pdf))
                #expect(names(in: queue.itemsFolder).isEmpty, "the item is removed after the save")
                #expect(names(in: queue.failedFolder).isEmpty)

                let again = await documentImporter.importFile(
                    data: pdf, fileName: "Vertrag.pdf", contentType: .pdf, source: .file)
                #expect(again == .duplicate(of: document.instanceID, title: "Vertrag", isTrashed: false))
            }
        }

        @Test func aDuplicateItemIsRemovedAndNamedInTheNotice() async throws {
            try await withQueue { queue in
                let container = try makeInMemoryContainer()
                let documentImporter = DocumentImporter(
                    container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url)
                let pdf = SyntheticPDF.make(pages: [["Gleich"]])
                let existing = await documentImporter.importFile(
                    data: pdf, fileName: "Stromrechnung.pdf", contentType: .pdf, source: .file)
                try queue.add(data: pdf, originalFileName: "Kopie.pdf", typeIdentifier: "com.adobe.pdf")
                let importer = ShareQueueImporter(runner: ShareQueueRunner(queue: queue, importer: documentImporter))

                let report = try #require(await runOnce(importer))

                #expect(try documents(in: container).count == 1, "no second document")
                guard case .imported(let id) = existing else {
                    Issue.record("the first import failed: \(existing)")
                    return
                }
                #expect(report.duplicates.map { $0.fileName } == ["Kopie.pdf"])
                #expect(report.duplicates.map { $0.existing } == [id])
                #expect(names(in: queue.itemsFolder).isEmpty, "a duplicate's item is removed")
                let notices = importer.takeReports().compactMap { $0.notice(.app) }
                #expect(notices.count == 1)
                #expect(notices.first?.message.contains("Kopie.pdf") == true)
                #expect(notices.first?.message.contains("Stromrechnung") == true)
                #expect(importer.reports.isEmpty, "handed over once")
            }
        }

        @Test func aFailingItemStaysWithOneMoreAttemptAndItsThirdFailureMovesItToFailed() async throws {
            try await withQueue { queue in
                let container = try makeInMemoryContainer()
                let id = try queue.add(
                    data: Data("not a PDF".utf8), originalFileName: "Kaputt.pdf", typeIdentifier: "com.adobe.pdf")
                let importer = ShareQueueImporter(
                    runner: ShareQueueRunner(
                        queue: queue,
                        importer: DocumentImporter(
                            container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url)))

                for attempt in 1..<ShareQueue.maxAttempts {
                    let report = try #require(await runOnce(importer))
                    #expect(report.entries.isEmpty, "a failure that is tried again is not reported yet")
                    let item = try #require(queue.scan().items.first)
                    #expect(item.id == id)
                    #expect(item.info.attempts == attempt, "one more attempt per run")
                    #expect(importer.reports.isEmpty)
                }
                let report = try #require(await runOnce(importer))

                #expect(report.failures.map { $0.fileName } == ["Kaputt.pdf"])
                #expect(report.failures.map { $0.failure } == [.unreadablePDF])
                #expect(names(in: queue.itemsFolder).isEmpty)
                #expect(names(in: queue.failedFolder) == [id.uuidString], "kept in Failed/ (PQ6)")
                #expect(try documents(in: container).isEmpty)
                let notices = importer.takeReports().compactMap { $0.notice(.app) }
                #expect(notices.count == 1 && notices.first?.message.contains("Kaputt.pdf") == true)

                let after = try #require(await runOnce(importer))
                #expect(after.entries.isEmpty, "named once")
                #expect(names(in: queue.failedFolder) == [id.uuidString], "nothing empties Failed/")
            }
        }

        @Test func anItemWithNoAttemptLeftMovesToFailedWithoutAnotherImport() async throws {
            try await withQueue { queue in
                let stub = StubImporter()
                let id = try queue.add(data: Data("x".utf8), originalFileName: "a.pdf", typeIdentifier: "com.adobe.pdf")
                // Three attempts that each ended in a crash: counted, never finished.
                var item = try #require(queue.scan().items.first)
                for _ in 0..<ShareQueue.maxAttempts { item = try queue.recordAttempt(item) }
                let importer = ShareQueueImporter(runner: ShareQueueRunner(queue: queue, importer: stub))

                let report = try #require(await runOnce(importer))

                #expect(stub.fileNames.isEmpty)
                #expect(report.failures.map { $0.fileName } == ["a.pdf"])
                #expect(names(in: queue.failedFolder) == [id.uuidString])
            }
        }

        /// T10 (#61): two items, the first refused for room. It stays with its attempt given back (0), the second is
        /// not tried (the stub saw one call), and the report has one kept entry and no failure: the two counts the run
        /// logs. Three such runs never move it to `Failed/`; the notice is N2 with the title N2t. *Counter-proofs:*
        /// no give-back moves it to `Failed/` on the third run; not stopping the run calls the stub for "b.pdf";
        /// reporting it as a failure entry instead of kept fails `kept` and `failures`.
        @Test func aShareItemWithoutRoomStaysAndStopsTheRun() async throws {
            try await withQueue { queue in
                let stub = StubImporter(["a.pdf": .failed(.noRoom), "b.pdf": .imported(instanceID: UUID())])
                let id = try queue.add(
                    data: Data("a".utf8), originalFileName: "a.pdf", typeIdentifier: "com.adobe.pdf",
                    createdAt: Self.date)
                try queue.add(
                    data: Data("b".utf8), originalFileName: "b.pdf", typeIdentifier: "com.adobe.pdf",
                    createdAt: Self.date.addingTimeInterval(1))
                let importer = ShareQueueImporter(runner: ShareQueueRunner(queue: queue, importer: stub))

                for run in 1...ShareQueue.maxAttempts {
                    let report = try #require(await runOnce(importer))
                    #expect(stub.fileNames == Array(repeating: "a.pdf", count: run), "the run stopped after a.pdf")
                    #expect(report.kept == ["a.pdf"])
                    #expect(report.failures.isEmpty)
                    #expect(report.entries.count == 1)
                    let item = try #require(queue.scan().items.first { $0.id == id })
                    #expect(item.info.attempts == 0, "the attempt was given back")
                    #expect(queue.scan().items.count == 2, "both items stay")
                    #expect(names(in: queue.failedFolder).isEmpty, "run \(run)")
                }
                let notices = importer.takeReports().compactMap { $0.notice(.app) }
                #expect(notices.count == ShareQueue.maxAttempts, "reported at every run that keeps it")
                #expect(notices.first?.title == ImportNoticeStrings.app.notImportedYet())
                #expect(notices.first?.message == ImportNoticeStrings.app.keptLine("a.pdf"))
            }
        }

        struct GiveBackFailed: Error {}

        /// T10g (#61): the runner's `giveBack` throws. On the first and second run the item stays and is a kept
        /// entry; on the third it moves to `Failed/` and its entry is `.failed(.noRoom)`, not kept (line N1).
        /// *Counter-proof:* reporting the moved item as kept fails the third run's lists.
        @Test func aShareItemWhoseGiveBackFailsKeepsTodaysLimit() async throws {
            try await withQueue { queue in
                let stub = StubImporter(["a.pdf": .failed(.noRoom)])
                let id = try queue.add(
                    data: Data("a".utf8), originalFileName: "a.pdf", typeIdentifier: "com.adobe.pdf",
                    createdAt: Self.date)
                let importer = ShareQueueImporter(
                    runner: ShareQueueRunner(queue: queue, importer: stub, giveBack: { _ in throw GiveBackFailed() }))

                for attempt in 1..<ShareQueue.maxAttempts {
                    let report = try #require(await runOnce(importer))
                    #expect(report.kept == ["a.pdf"], "attempt \(attempt)")
                    #expect(report.failures.isEmpty)
                    #expect(queue.scan().items.map(\.info.attempts) == [attempt], "the attempt stays counted")
                }
                let report = try #require(await runOnce(importer))

                #expect(report.kept.isEmpty)
                #expect(report.failures.map(\.fileName) == ["a.pdf"])
                #expect(report.failures.map(\.failure) == [.noRoom])
                #expect(names(in: queue.failedFolder) == [id.uuidString])
                #expect(
                    report.notice(.app)?.message == ImportNoticeStrings.app.failureLine("a.pdf", .noRoom), "line N1")
            }
        }

        /// A crash after the save and before the removal: the next run gives no second document and removes the
        /// item.
        @Test func theCrashCaseGivesNoSecondDocumentAndRemovesTheItem() async throws {
            try await withQueue { queue in
                let container = try makeInMemoryContainer()
                let documentImporter = DocumentImporter(
                    container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url)
                let pdf = SyntheticPDF.make(pages: [["Absturz"]])
                try queue.add(data: pdf, originalFileName: "Vertrag.pdf", typeIdentifier: "com.adobe.pdf")
                let crashing = ShareQueueImporter(
                    runner: ShareQueueRunner(queue: queue, importer: documentImporter, shouldRemove: { _ in false }))

                await runOnce(crashing)

                #expect(try documents(in: container).count == 1, "the save is done")
                #expect(queue.scan().items.map(\.info.attempts) == [1], "the item is still there")

                let next = ShareQueueImporter(runner: ShareQueueRunner(queue: queue, importer: documentImporter))
                let report = try #require(await runOnce(next))

                let documents = try documents(in: container)
                #expect(documents.count == 1, "no second document")
                #expect(report.duplicates.map { $0.existing } == documents.map(\.instanceID))
                #expect(names(in: queue.itemsFolder).isEmpty, "removed as a duplicate")
                #expect(names(in: queue.failedFolder).isEmpty)
            }
        }

        /// Launch and `.active` at once, and another `.active`: one run plus exactly one queued run, one attempt
        /// per item and run, each item imported once.
        @Test func twoTriggersAtOnceGiveOneRunPlusOneQueuedRun() async throws {
            try await withQueue { queue in
                let imported = UUID()
                let stub = StubImporter(["a.pdf": .imported(instanceID: imported)])
                try queue.add(
                    data: Data("a".utf8), originalFileName: "a.pdf", typeIdentifier: "com.adobe.pdf",
                    createdAt: Self.date)
                let failing = try queue.add(
                    data: Data("b".utf8), originalFileName: "b.pdf", typeIdentifier: "com.adobe.pdf",
                    createdAt: Self.date.addingTimeInterval(1))
                let held = Checkpoint()
                defer { held.release() }
                let importer = ShareQueueImporter(
                    runner: ShareQueueRunner(
                        queue: queue, importer: stub,
                        willImport: { item in if item.fileName == "a.pdf" { await held.pass() } }))
                let finished = TestSignal()
                importer.didFinishRun = { _ in finished.fire() }

                importer.requestRun()  // launch
                importer.requestRun()  // .active
                await held.reached()
                importer.requestRun()  // another .active during the run
                #expect(importer.isQueued)
                held.release()
                await finished.wait(for: 2)

                #expect(importer.completedRuns == 2)
                #expect(!importer.isQueued)
                #expect(stub.fileNames == ["a.pdf", "b.pdf", "b.pdf"], "a once; b once per run")
                #expect(names(in: queue.itemsFolder) == [failing.uuidString])
                #expect(queue.scan().items.map(\.info.attempts) == [2], "one attempt per run, never two")
                #expect(names(in: queue.failedFolder).isEmpty)

                // The importer takes requests again afterwards.
                importer.requestRun()
                await finished.wait(for: 3)
                #expect(importer.completedRuns == 3)
            }
        }

        @Test func anItemRemovedMeanwhileIsNoError() async throws {
            try await withQueue { queue in
                let imported = UUID()
                let id = try queue.add(data: Data("a".utf8), originalFileName: "a.pdf", typeIdentifier: "com.adobe.pdf")
                let importer = ShareQueueImporter(
                    runner: ShareQueueRunner(
                        queue: queue, importer: StubImporter(["a.pdf": .imported(instanceID: imported)]),
                        shouldRemove: { item in
                            // Someone else removed it first.
                            (try? queue.remove(item.id)) == true
                        }))

                let report = try #require(await runOnce(importer))

                #expect(report.imported == [imported])
                #expect(names(in: queue.itemsFolder).isEmpty)
                #expect(names(in: queue.failedFolder).isEmpty)
                #expect(!FileManager.default.fileExists(atPath: queue.itemsFolder.appending(path: id.uuidString).path))
            }
        }

        /// Review B, B1: the attempt is on disk before the import starts, so a payload that crashes the importer
        /// uses up its attempts instead of looping at every launch.
        @Test func theAttemptIsWrittenBeforeTheImport() async throws {
            try await withQueue { queue in
                let stub = StubImporter(["a.pdf": .imported(instanceID: UUID())])
                try queue.add(data: Data("a".utf8), originalFileName: "a.pdf", typeIdentifier: "com.adobe.pdf")
                let held = Checkpoint()
                defer { held.release() }
                let importer = ShareQueueImporter(
                    runner: ShareQueueRunner(queue: queue, importer: stub, willImport: { _ in await held.pass() }))
                let finished = TestSignal()
                importer.didFinishRun = { _ in finished.fire() }

                importer.requestRun()
                await held.reached()

                #expect(queue.scan().items.map(\.info.attempts) == [1], "counted on disk before the import")
                #expect(stub.fileNames.isEmpty, "the import has not started")
                held.release()
                await finished.wait()
                #expect(stub.fileNames == ["a.pdf"])
            }
        }

        /// Review A, B1 (`aLinkedPayloadIsReadThroughTheLink`): a payload that is a symbolic link to a PDF outside
        /// the queue is never read; it fails like an unreadable file and ends in `Failed/`.
        @Test func aPayloadThatIsALinkIsNotFollowedOutOfTheQueue() async throws {
            try await withQueue { queue in
                let container = try makeInMemoryContainer()
                let outside = queue.root.deletingLastPathComponent().appending(path: "outside.pdf")
                try SyntheticPDF.make(pages: [["Ausserhalb"]]).write(to: outside)
                let id = try queue.add(
                    data: Data("%PDF".utf8), originalFileName: "lent.pdf", typeIdentifier: "com.adobe.pdf")
                var item = try #require(queue.scan().items.first)
                try FileManager.default.removeItem(at: queue.payloadURL(of: item))
                try FileManager.default.createSymbolicLink(at: queue.payloadURL(of: item), withDestinationURL: outside)
                // Two earlier attempts, so this run is its last.
                for _ in 1..<ShareQueue.maxAttempts { item = try queue.recordAttempt(item) }
                let importer = ShareQueueImporter(
                    runner: ShareQueueRunner(
                        queue: queue,
                        importer: DocumentImporter(
                            container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url)))

                let report = try #require(await runOnce(importer))

                #expect(try documents(in: container).isEmpty, "the file outside the queue is not imported")
                #expect(report.failures.map { $0.failure } == [.couldNotRead])
                #expect(names(in: queue.failedFolder) == [id.uuidString])
                #expect(FileManager.default.fileExists(atPath: outside.path))
            }
        }

        /// Review B, N1: a `-UITestLocalStore` launch leaves the real queue alone too.
        @Test func aUITestLaunchWithALocalStoreIsIsolatedForTheQueue() {
            #expect(ShareQueueImporter.isIsolatedLaunch(isIsolated: false, arguments: ["-UITestLocalStore", "probe"]))
            #expect(ShareQueueImporter.isIsolatedLaunch(isIsolated: true, arguments: []))
            #expect(!ShareQueueImporter.isIsolatedLaunch(isIsolated: false, arguments: ["-AppleLanguages", "(de)"]))
        }

        @Test func withoutAGroupContainerNothingRuns() {
            #expect(ShareQueueImporter.queue(groupContainer: nil, isIsolated: false, allowsExternalWork: true) == nil)
            #expect(ShareQueueImporter.queue(groupContainer: nil, isIsolated: true, allowsExternalWork: true) == nil)
        }

        @Test func anIsolatedRunRefusesTheAppGroup() {
            let group = URL(
                filePath: "/Users/x/Library/Developer/CoreSimulator/Devices/D/data/Containers/Shared/AppGroup/G/",
                directoryHint: .isDirectory)
            #expect(ShareQueueImporter.queue(groupContainer: group, isIsolated: true, allowsExternalWork: true) == nil)
            #expect(
                ShareQueueImporter.queue(groupContainer: group, isIsolated: false, allowsExternalWork: true)?.root.path
                    .hasSuffix(
                        "AppGroup/G/ShareQueue") == true, "the app outside tests uses its group")
            let temporary = FileManager.default.temporaryDirectory
            #expect(
                ShareQueueImporter.queue(groupContainer: temporary, isIsolated: true, allowsExternalWork: true) != nil)
        }

        @Test func thisTestRunHasNoShareQueueImporter() throws {
            let container = try makeInMemoryContainer()
            #expect(TestEnvironment.isIsolated)
            #expect(
                ShareQueueImporter.forApp(
                    importer: DocumentImporter(
                        container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url),
                    launchStore: LaunchStore(choice: .inMemory(seed: false), opened: .inMemory)) == nil,
                "the app host never imports the real queue")
        }

        /// T8 (pklnx/dokumentum-legacy#54, PR B): a refused launch imports no share queue, whatever the folder: the items wait for a launch
        /// that opens the archive. With external work allowed the same folder gives a queue. Counter-proof: ignore
        /// `allowsExternalWork` in `queue` → the refused case is a queue.
        @Test func aRefusedLaunchImportsNoShareQueue() {
            let temporary = FileManager.default.temporaryDirectory
            #expect(
                ShareQueueImporter.queue(groupContainer: temporary, isIsolated: false, allowsExternalWork: false) == nil
            )
            #expect(
                ShareQueueImporter.queue(groupContainer: temporary, isIsolated: false, allowsExternalWork: true) != nil)
        }

        @Test func aShareQueueReportBecomesANoticeWithoutASelection() throws {
            let library = LibraryModel(source: StoreLibrarySource(container: try makeInMemoryContainer()))
            library.selection = .all
            let controller = ImportController(importer: StubImporter(), reader: StubReader(), library: library)
            let existing = UUID()
            var duplicate = ImportReport()
            duplicate.add(fileName: "Kopie.pdf", outcome: .duplicate(of: existing, title: "Rechnung", isTrashed: false))
            var single = ImportReport()
            single.add(fileName: "Neu.pdf", outcome: .imported(instanceID: UUID()))

            controller.showShareQueueReports([single, duplicate])

            #expect(controller.notices.shown?.message.contains("Kopie.pdf") == true)
            #expect(controller.notices.waiting.isEmpty, "a report without a notice adds none")
            #expect(library.selection == .all, "nothing is selected (PQ12)")
            #expect(library.selectedDocumentID == nil)
        }
    }
#endif
