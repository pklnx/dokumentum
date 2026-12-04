import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

// Part 2 of #44: the import hands its file to processing (`ProcessingHandOff`), and processing maps it instead of
// reading the store. Every test runs on a store on disk (`ProcessingStore`), whose hand-off folder is
// `<its temporary folder>/ProcessingSource/Repair.store/`; the importer and the queue derive it from the container.

/// A stage that records the bytes it was handed (and whether they are file-backed) before `inner` processes them.
final class RecordingStage: ProcessingStage {
    struct Received: Sendable {
        let data: Data
        let isFileBacked: Bool
    }

    private let received = Mutex<[Received]>([])
    private let inner: any ProcessingStage

    init(_ inner: any ProcessingStage = DocumentStage(recognizer: StubRecognizer(), workRoot: testWorkRoot)) {
        self.inner = inner
    }

    var all: [Received] { received.withLock { $0 } }

    func process(pdfData: Data, progress: @escaping ProcessingProgress) async throws -> ProcessingResult {
        received.withLock { $0.append(Received(data: pdfData, isFileBacked: TestSupport.isFileBacked(pdfData))) }
        return try await inner.process(pdfData: pdfData, progress: progress)
    }
}

struct ProcessingHandOffTests {
    /// A PDF with text on both pages (no recognition, no layer).
    static let textPDF = TestPDF.make(pages: ["Stadtwerke Musterstadt Rechnung", "Seite zwei der Rechnung"])

    /// How the document was imported.
    enum Kind: String, CaseIterable, CustomTestStringConvertible {
        case image, pdf
        var testDescription: String { rawValue }

        func run(_ importer: DocumentImporter, pdf: Data = ProcessingHandOffTests.textPDF) async -> ImportOutcome {
            switch self {
            case .image:
                let photos = [
                    TestImage.make(width: 640, height: 480, shade: 251), TestImage.make(width: 480, height: 640),
                ]
                return await importer.importImages(photos, fileName: "", title: "Foto", source: .image).outcome
            case .pdf:
                return await importer.importFile(data: pdf, fileName: "Rechnung.pdf", contentType: nil, source: .file)
            }
        }
    }

    static func importer(
        _ store: ProcessingStore, clock: TestClock, seams: DocumentImporter.Seams = .init()
    ) throws -> DocumentImporter {
        DocumentImporter(
            container: store.container, deviceID: deviceA, now: clock.function,
            buildRoot: try TestSupport.makeBuildRoot(),
            seams: seams)
    }

    static func handOff(_ store: ProcessingStore) throws -> ProcessingHandOff {
        try #require(ProcessingHandOff(container: store.container))
    }

    static func imported(_ outcome: ImportOutcome, sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
        guard case .imported(let id) = outcome else {
            Issue.record("not imported: \(outcome)", sourceLocation: sourceLocation)
            throw Unexpected()
        }
        return id
    }

    struct Unexpected: Error {}

    /// The hand-off's URL of a stored document.
    static func handOffURL(_ store: ProcessingStore, _ id: UUID) throws -> URL {
        let file = try #require(try store.row(id).fileInstanceID)
        return try handOff(store).url(document: id, file: file)
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// The names of `handOff`'s folder that an import still holds.
    static func registered(_ handOff: ProcessingHandOff) -> Set<String> {
        ProcessingHandOff.inFlight.names(in: handOff.folder)
    }

    // MARK: - Test 1

    /// Plan test 1, the test of the Done-when item "a test fails when processing holds the whole PDF again": an image
    /// import and a PDF import on a store on disk, then a queue run. The `Data` the stage receives is file-backed and
    /// byte-equal to the stored `pdfData`, the document is processed, and the hand-off is gone after the result write.
    /// *Counter-proof:* the load reading `file.pdfData` (the load before #44, part 2) fails `isFileBacked`.
    @Test(arguments: Kind.allCases)
    func theStageReadsTheImportsFileNotTheStore(_ kind: Kind) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let id = try Self.imported(await kind.run(try Self.importer(store, clock: clock)))
        let stored = try #require(try store.pdfData(of: id))
        let url = try Self.handOffURL(store, id)
        #expect(Self.exists(url), "the import left its hand-off")
        let stage = RecordingStage(
            DocumentStage(recognizer: StubRecognizer.boxed(["Rechnung Nummer 4711"]), workRoot: testWorkRoot))

        let report = await store.queue(deviceA, stage: stage, clock: clock).run()

        let received = try #require(stage.all.count == 1 ? stage.all.first : nil, "the stage ran once")
        #expect(received.isFileBacked, "the stage got the import's file, mapped")
        #expect(received.data == stored, "the bytes the import stored")
        #expect(report.done == 1)
        #expect(report.layered == (kind == .image ? 1 : 0))
        #expect(try store.row(id).stateRaw == "done")
        #expect(!Self.exists(url), "the hand-off went after the result write")
    }

    // MARK: - Test 2

    /// Plan test 2: through the importer's `save` seam, when the save is called, the hand-off
    /// `<document>.<file>.pdf` of the rows being inserted exists, its name is registered, and it holds the bytes handed
    /// to the store (the build file for images, the imported bytes for a PDF). After the import the name is no longer
    /// registered. *Counter-proof:* the hand-off made after the save.
    @Test(arguments: Kind.allCases)
    func aHandOffExistsBeforeTheImportSaves(_ kind: Kind) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let handOff = try Self.handOff(store)
        let handed = Mutex<Data?>(nil)
        let seen = Mutex<(exists: Bool, registered: Bool, equal: Bool)?>(nil)
        var seams = DocumentImporter.Seams()
        seams.commitWillStore = { data in handed.withLock { $0 = data } }
        seams.save = { context in
            let document = context.insertedModelsArray.compactMap { $0 as? Document }.first
            let file = context.insertedModelsArray.compactMap { $0 as? DocumentFile }.first
            if let document, let file {
                let url = handOff.url(document: document.instanceID, file: file.instanceID)
                let bytes = try? Data(contentsOf: url)
                seen.withLock {
                    $0 = (
                        Self.exists(url), ProcessingHandOff.inFlight.contains(url),
                        bytes != nil && bytes == handed.withLock { $0 }
                    )
                }
            }
            try context.save()
        }

        let id = try Self.imported(await kind.run(try Self.importer(store, clock: TestClock(), seams: seams)))

        let atSave = try #require(seen.withLock { $0 }, "the save saw the inserted rows")
        #expect(atSave.exists, "the hand-off exists when the save is called")
        #expect(atSave.registered, "and its name is registered")
        #expect(atSave.equal, "with the bytes handed to the store")
        #expect(Self.exists(try Self.handOffURL(store, id)))
        #expect(Self.registered(handOff).isEmpty, "unregistered after the save returned")
        #expect(
            TestSupport.entries(in: handOff.folder).count == 1,
            "no other file: \(TestSupport.entries(in: handOff.folder))")
    }

    // MARK: - Test 3

    /// How a hand-off does not match in test 3.
    enum Mismatch: String, CaseIterable, CustomTestStringConvertible {
        /// Another PDF of the document's page count and another size under the document's name.
        case size
        /// A PDF with another page count whose size is the document's `fileSize` (the row's `fileSize` set to it).
        case pageCount
        /// The right bytes under the name of another file record.
        case otherFile
        var testDescription: String { rawValue }
    }

    /// Plan test 3 (revision 2): a hand-off whose size differs from `fileSize`, one of the same size whose PDFKit page
    /// count differs, and one named for another file record. The stage gets the store's bytes (not file-backed), the
    /// result is right, and the first two are removed by the load. *Counter-proofs:* without the size check the first
    /// case maps the wrong file (no store read); without the page-count check the second does.
    @Test(arguments: Mismatch.allCases)
    func aHandOffThatDoesNotMatchIsNotUsed(_ mismatch: Mismatch) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let handOff = try Self.handOff(store)
        let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
        let url = try Self.handOffURL(store, id)
        try FileManager.default.removeItem(at: url)
        let other = TestPDF.make(pages: ["Eine ganz andere Seite mit Text"])
        var planted = url
        switch mismatch {
        case .size:
            // The document's page count, so only the size tells it apart.
            let samePages = TestPDF.make(pages: ["Eine ganz andere Seite mit Text", "Und noch eine zweite Seite"])
            try #require(samePages.count != Self.textPDF.count)
            try samePages.write(to: url)
        case .pageCount:
            try other.write(to: url)
            try store.edit(id) { document, _ in document.fileSize = other.count }
        case .otherFile:
            planted = handOff.url(document: id, file: UUID())
            try Self.textPDF.write(to: planted)
        }
        let stage = RecordingStage()

        let report = await store.queue(deviceA, stage: stage, clock: clock).run()

        let received = try #require(stage.all.first)
        #expect(!received.isFileBacked, "the store's bytes")
        #expect(received.data == Self.textPDF)
        #expect(report.done == 1)
        #expect(try store.text(of: id).text?.contains("Stadtwerke Musterstadt Rechnung") == true)
        if mismatch != .otherFile { #expect(!Self.exists(planted), "the load removed it") }
    }

    // MARK: - Test 4

    /// How a hand-off's work ends in test 4.
    enum End: String, CaseIterable, CustomTestStringConvertible {
        case done, classify, failed, trashedWhilePending, purged, noDocument, incomingLeftover, otherStore, deferred
        /// The row turned `done` without this device's result write (another device's, or a removal lost in a crash
        /// after the save).
        case doneElsewhere
        /// This device wrote `failed` and gave the document up, and the removal after that write was lost (a crash).
        case failedGivenUp
        /// Another device marked the document `failed`: this device retries it and maps its hand-off.
        case failedElsewhere
        /// The result write met another save and did not save: the hand-off stays for the next attempt.
        case resultNotSaved
        var testDescription: String { rawValue }
    }

    /// Plan test 4 (revisions 1 and 2, option B addendum): the result write or the cleanup pass removes the hand-off
    /// when its work ends:
    /// - text written, `done`; text written, `classify` (gone before the classifier is asked);
    /// - `failed` after the third attempt (there until then);
    /// - the document trashed while pending (and after a restore processing reads the store); trashed and purged;
    /// - a name that is no document; a leftover `incoming-` file that is not registered;
    /// - the row turned `done` without this device's result write (first review of #60, B2), and a `failed` document
    ///   this device gave up whose removal was lost (N3): the next run's cleanup pass removes it;
    /// - **kept:** a hand-off in another store file's folder (N14) survives this store's cleanup; a deferred document
    ///   keeps its hand-off through the deferral and a cleanup pass, and its next attempt maps it; a result write that
    ///   met another save and did not save keeps it, and the next attempt maps it (first review of #60, N1); a
    ///   document another device marked `failed` keeps it, and this device's retry maps it.
    ///
    /// *Counter-proofs:* no removal after the result write fails `done` and `classify`; no removal after the `failed`
    /// write fails `failed`; a cleanup that keeps trashed documents fails `trashedWhilePending`; no cleanup pass fails
    /// `purged`, `noDocument` and `incomingLeftover`; one folder shared by both stores fails `otherStore`; removing the
    /// hand-off on every stage end fails `deferred`; a cleanup that keeps `done` documents fails `doneElsewhere`; one
    /// that keeps every `failed` document fails `failedGivenUp`; one that removes every `failed` document's fails
    /// `failedElsewhere`; removing the hand-off after a result write that did not save fails `resultNotSaved`.
    @Test(arguments: End.allCases)
    func aHandOffGoesWhenItsWorkEnds(_ end: End) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let handOff = try Self.handOff(store)
        switch end {
        case .done:
            let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
            let url = try Self.handOffURL(store, id)
            #expect(await store.queue(deviceA, clock: clock).run().done == 1)
            #expect(!Self.exists(url))
        case .classify:
            let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
            let url = try Self.handOffURL(store, id)
            let existedWhenAsked = Mutex<Bool?>(nil)
            let classifier = StubClassifier { _ in
                existedWhenAsked.withLock { $0 = Self.exists(url) }
                return billSuggestion
            }
            let report = await store.classifyingQueue(classifier: classifier, clock: clock).run()
            #expect(report.toClassify == 1)
            #expect(existedWhenAsked.withLock { $0 } == false, "gone after the text write, before the classifier")
            #expect(!Self.exists(url))
        case .failed:
            let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
            let url = try Self.handOffURL(store, id)
            let queue = store.queue(deviceA, stage: TestStage(failing: 3), clock: clock)
            #expect(await queue.run().failures == 1)
            #expect(Self.exists(url), "kept after the first failed attempt")
            clock.advance(by: 61)
            #expect(await queue.run().failures == 1)
            #expect(Self.exists(url), "kept after the second")
            clock.advance(by: 601)
            #expect(await queue.run().failed == 1)
            #expect(try store.row(id).stateRaw == "failed")
            #expect(!Self.exists(url), "gone after the failed write")
        case .trashedWhilePending:
            let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
            let url = try Self.handOffURL(store, id)
            try store.edit(id) { document, _ in document.deletedAt = clock.now }
            #expect(await store.queue(deviceA, clock: clock).run().skipped == 1)
            #expect(!Self.exists(url), "the cleanup pass removed the trashed document's hand-off")
            try store.edit(id) { document, _ in document.deletedAt = nil }
            let stage = RecordingStage()
            #expect(await store.queue(deviceA, stage: stage, clock: clock).run().done == 1)
            #expect(stage.all.map { $0.isFileBacked } == [false], "after the restore, the store is read")
        case .purged:
            let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
            let url = try Self.handOffURL(store, id)
            try store.edit(id) { document, context in
                if let file = document.file { context.delete(file) }
                if let text = document.text { context.delete(text) }
                context.delete(document)
            }
            await store.queue(deviceA, clock: clock).run()
            #expect(!Self.exists(url))
        case .noDocument, .incomingLeftover:
            try handOff.makeFolder()
            let name =
                end == .noDocument
                ? ProcessingHandOff.name(document: UUID(), file: UUID()) : "incoming-\(UUID().uuidString).pdf"
            let url = handOff.folder.appending(path: name)
            try Self.textPDF.write(to: url)
            await store.queue(deviceA, clock: clock).run()
            #expect(!Self.exists(url))
        case .otherStore:
            let other = try TestSupport.makeContainerOnDisk(at: store.store.folder.appending(path: "Other.store"))
            let otherHandOff = try #require(ProcessingHandOff(container: other))
            #expect(otherHandOff.root == handOff.root, "both store files share the store folder")
            #expect(otherHandOff.folder != handOff.folder, "each has its own hand-off folder")
            let importer = DocumentImporter(
                container: other, deviceID: deviceA, now: clock.function, buildRoot: try TestSupport.makeBuildRoot())
            let outcome = await Kind.pdf.run(importer)
            let id = try Self.imported(outcome)
            let file = try #require(
                try ModelContext(other).fetch(FetchDescriptor<Document>()).first { $0.instanceID == id }?.file?
                    .instanceID)
            let url = otherHandOff.url(document: id, file: file)
            #expect(Self.exists(url))
            await store.queue(deviceA, clock: clock).run()
            #expect(Self.exists(url), "this store's cleanup leaves the other store's hand-off")
        case .deferred:
            let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
            let url = try Self.handOffURL(store, id)
            let calls = Mutex(0)
            let stage = RecordingStage(
                ClosureStage { _, progress in
                    let call = calls.withLock {
                        $0 += 1
                        return $0
                    }
                    if call == 1 { throw ProcessingDeferral.noRoom(need: 1) }
                    progress(2, 2)
                    return ProcessingResult(
                        pageCount: 2, text: ExtractedText(pages: ["Eins", "Zwei"], source: .pdfText))
                })
            let queue = store.queue(deviceA, stage: stage, clock: clock)
            #expect(await queue.run().deferred == 1)
            #expect(try store.row(id).stateRaw == "pending")
            #expect(Self.exists(url), "kept through the deferral")
            #expect(await queue.run().waiting == 1, "waits for room; the cleanup pass ran")
            #expect(Self.exists(url), "kept through a cleanup pass")
            clock.advance(by: ProcessingQueue.roomRetry)
            #expect(await queue.run().done == 1)
            #expect(stage.all.map { $0.isFileBacked } == [true, true], "the next attempt mapped it again")
            #expect(!Self.exists(url))
        case .doneElsewhere, .failedGivenUp:
            let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
            let url = try Self.handOffURL(store, id)
            let failures = store.failures(deviceA)
            try store.edit(id) { document, _ in
                document.processingState = end == .doneElsewhere ? .done : .failed
                document.processingDeviceID = end == .doneElsewhere ? deviceB : deviceA
                document.processingClaimedAt = clock.now
            }
            if end == .failedGivenUp {
                for _ in 0..<ProcessingClaimRules.failureLimit { failures.increment(for: id) }
            }
            let stage = RecordingStage()
            await store.queue(deviceA, failures: failures, stage: stage, clock: clock).run()
            #expect(stage.all.isEmpty, "this device did not process it")
            #expect(try store.row(id).stateRaw == (end == .doneElsewhere ? "done" : "failed"))
            #expect(!Self.exists(url), "the cleanup pass removed it")
        case .failedElsewhere:
            let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
            let url = try Self.handOffURL(store, id)
            try store.edit(id) { document, _ in
                document.processingState = .failed
                document.processingDeviceID = deviceB
                document.processingClaimedAt = clock.now
            }
            let stage = RecordingStage()
            #expect(await store.queue(deviceA, stage: stage, clock: clock).run().done == 1, "this device retried it")
            #expect(stage.all.map { $0.isFileBacked } == [true], "the retry mapped the hand-off")
            #expect(!Self.exists(url))
        case .resultNotSaved:
            let id = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: clock)))
            let url = try Self.handOffURL(store, id)
            let hooks = ProcessingQueue.Hooks(
                beforeCheck: once({ $0 == ProcessingQueue.Write.result }) {
                    try store.edit(id) { document, _ in
                        document.title = "User title"
                        document.touch(processingStart)
                    }
                })
            let stage = RecordingStage()
            let queue = store.queue(deviceA, stage: stage, clock: clock, hooks: hooks)
            let first = await queue.run()
            #expect(first.backedOff == 1, "the result write met another save")
            #expect(first.done == 0)
            #expect(Self.exists(url), "kept after a result write that did not save")
            #expect(await queue.run().done == 1)
            #expect(stage.all.map { $0.isFileBacked } == [true, true], "the next attempt mapped it again")
            #expect(!Self.exists(url))
        }
    }

    // MARK: - Test 5

    /// How an import ends without a saved document in test 5.
    enum NotSaved: String, CaseIterable, CustomTestStringConvertible {
        case duplicateInCommit, saveRefused, duplicateInFirstCheck, unreadable, cancelledInHook, failureInHook
        case writeFails, imageDuplicateInCommit, imageSaveRefused
        var testDescription: String { rawValue }
    }

    struct SaveRefused: Error {}
    struct HookFailed: Error {}

    /// Plan test 5 (D2, the option B addendum): after each PDF import that does not save, the hand-off folder is
    /// empty and the registry holds no name of it: a duplicate in `commit`'s check, a refused save, a duplicate found
    /// by the first check, bytes PDFKit does not open, an import cancelled in the `importWillCommit` hook, a failure in
    /// that hook, a write that fails (the import itself goes on and saves, without a hand-off); and for an image import
    /// the duplicate in `commit` and the refused save. The first-check duplicate and the unreadable bytes write
    /// nothing (the write seam counts zero). *Counter-proofs:* the write before the first duplicate check counts one
    /// write for `duplicateInFirstCheck`; the write before `validate` counts one for `unreadable`; removal only on
    /// `commit`'s paths leaves the file and its name after `cancelledInHook` and `failureInHook`.
    @Test(arguments: NotSaved.allCases)
    func anImportThatDoesNotSaveLeavesNoHandOff(_ notSaved: NotSaved) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let handOff = try Self.handOff(store)
        let writes = Mutex(0)
        var seams = DocumentImporter.Seams()
        seams.writeHandOff = { data, url in
            writes.withLock { $0 += 1 }
            try ProcessingHandOff.newFileWriter(data, url)
        }
        if [.saveRefused, .imageSaveRefused].contains(notSaved) { seams.save = { _ in throw SaveRefused() } }
        let kind: Kind = [.imageDuplicateInCommit, .imageSaveRefused].contains(notSaved) ? .image : .pdf
        let photosHash = ContentHash.sha256(concatenating: [
            TestImage.make(width: 640, height: 480, shade: 251), TestImage.make(width: 480, height: 640),
        ])
        let hash = kind == .image ? photosHash : ContentHash.sha256(Self.textPDF)
        let insertDuplicate: @Sendable () -> Void = {
            let context = ModelContext(store.container)
            let other = Document(title: "Zuerst", createdAt: processingStart)
            other.contentHash = hash
            other.processingStateRaw = "done"
            context.insert(other)
            try? context.save()
        }
        switch notSaved {
        case .duplicateInFirstCheck: insertDuplicate()
        case .writeFails: try Data("a file".utf8).write(to: handOff.root)
        default: break
        }
        let environment = ProcessingEnvironment(
            defaultsSuite: nil,
            importWillCommit: {
                switch notSaved {
                case .duplicateInCommit, .imageDuplicateInCommit: insertDuplicate()
                case .cancelledInHook: throw CancellationError()
                case .failureInHook: throw HookFailed()
                default: break
                }
            })
        let importer = try Self.importer(store, clock: TestClock(), seams: seams)
        let pdf = notSaved == .unreadable ? Data("%PDF-1.4 not really a PDF".utf8) : Self.textPDF

        let outcome = await ProcessingEnvironment.$current.withValue(environment) { await kind.run(importer, pdf: pdf) }

        switch notSaved {
        case .duplicateInCommit, .duplicateInFirstCheck, .imageDuplicateInCommit:
            guard case .duplicate = outcome else { throw Unexpected() }
        case .saveRefused, .imageSaveRefused, .cancelledInHook, .failureInHook:
            #expect(outcome == .failed(.storeFailed))
        case .unreadable:
            #expect(outcome == .failed(.unreadablePDF))
        case .writeFails:
            _ = try Self.imported(outcome)
        }
        #expect(TestSupport.entries(in: handOff.folder) == [], "no hand-off is left")
        #expect(Self.registered(handOff).isEmpty, "no name stays registered")
        switch notSaved {
        case .duplicateInFirstCheck, .unreadable, .writeFails, .imageDuplicateInCommit, .imageSaveRefused:
            #expect(writes.withLock { $0 } == 0, "nothing was written")
        default:
            #expect(writes.withLock { $0 } == 1)
        }
    }

    // MARK: - Test 6

    /// Plan test 6: the hand-off root is a file, so no hand-off can be made. The import is `.imported`, processing
    /// reads the store, and the result is right. *Counter-proof:* treating the failed hand-off as `.storeFailed`.
    @Test(arguments: Kind.allCases)
    func anImportWhoseHandOffCannotBeMadeStillImports(_ kind: Kind) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let handOff = try Self.handOff(store)
        try Data("a file".utf8).write(to: handOff.root)

        let id = try Self.imported(await kind.run(try Self.importer(store, clock: clock)))

        #expect(Self.registered(handOff).isEmpty)
        let stage = RecordingStage(
            DocumentStage(recognizer: StubRecognizer.boxed(["Rechnung Nummer 4711"]), workRoot: testWorkRoot))
        let report = await store.queue(deviceA, stage: stage, clock: clock).run()
        #expect(stage.all.map { $0.isFileBacked } == [false], "the store's bytes")
        #expect(report.done == 1)
        #expect(report.layered == (kind == .image ? 1 : 0))
        #expect(try store.text(of: id).source == (kind == .image ? .vision : .pdfText))
    }

    // MARK: - Test 7

    /// Plan test 7: `ProcessingSource/` is excluded from backups once an import made a hand-off. *Counter-proof:* not
    /// setting `isExcludedFromBackup`.
    @Test func theHandOffFolderIsNotBackedUp() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let handOff = try Self.handOff(store)

        _ = try Self.imported(await Kind.pdf.run(try Self.importer(store, clock: TestClock())))

        let root = URL(filePath: handOff.root.path(percentEncoded: false), directoryHint: .isDirectory)
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(TestSupport.entries(in: handOff.folder).count == 1)
    }

    // MARK: - Test 9

    /// Plan test 9 (N4, revision 2): the queue's cleanup pass runs while an import has not saved (inside its `save`
    /// seam, and for a PDF import also in the `importWillCommit` hook, when the hand-off still has its `incoming-`
    /// name). The hand-off survives both, and the next queue run maps it. *Counter-proof:* a cleanup that ignores
    /// `inFlight` removes it.
    @Test(arguments: Kind.allCases)
    func theCleanupKeepsAHandOffWhoseImportHasNotSaved(_ kind: Kind) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let handOff = try Self.handOff(store)
        let container = store.container
        let atHook = Mutex<[String]?>(nil)
        let atSave = Mutex<[String]?>(nil)
        var seams = DocumentImporter.Seams()
        seams.save = { context in
            try ProcessingQueue.cleanUpHandOffs(handOff, in: container)
            atSave.withLock { $0 = TestSupport.entries(in: handOff.folder) }
            try context.save()
        }
        let environment = ProcessingEnvironment(
            defaultsSuite: nil,
            importWillCommit: {
                try ProcessingQueue.cleanUpHandOffs(handOff, in: container)
                atHook.withLock { $0 = TestSupport.entries(in: handOff.folder) }
            })
        let importer = try Self.importer(store, clock: clock, seams: seams)

        let id = try Self.imported(
            await ProcessingEnvironment.$current.withValue(environment) { await kind.run(importer) })

        let final = try Self.handOffURL(store, id).lastPathComponent
        if kind == .pdf {
            let names = try #require(atHook.withLock { $0 })
            #expect(names.count == 1 && names.allSatisfy { $0.hasPrefix("incoming-") }, "\(names)")
        }
        #expect(atSave.withLock { $0 } == [final], "the hand-off survived the cleanup before the save")
        let stage = RecordingStage()
        #expect(await store.queue(deviceA, stage: stage, clock: clock).run().done == 1)
        #expect(stage.all.map { $0.isFileBacked } == [true], "the next run mapped it")
    }

    // MARK: - Test 10

    /// Plan test 10 (N11): between the cleanup's listing and its read of the registry, an import registers a name and
    /// links its hand-off, and does not save. The hand-off survives the pass, because it was not listed. *Counter-proof:*
    /// reading the registry before listing (revision 1's order) removes it.
    @Test func theCleanupListsBeforeItReadsTheRegistry() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let handOff = try Self.handOff(store)
        try handOff.makeFolder()
        let source = try TestSupport.makeTemporaryDirectory().appending(path: "document.pdf")
        try Self.textPDF.write(to: source)
        let linked = Mutex<ProcessingHandOff.File?>(nil)
        let document = UUID()
        let hooks = ProcessingQueue.Hooks(handOffsListed: {
            linked.withLock {
                $0 = handOff.link(source, size: Self.textPDF.count, document: document, file: UUID())
            }
        })

        await store.queue(deviceA, clock: TestClock(), hooks: hooks).run()

        let file = try #require(linked.withLock { $0 }, "linked between the two reads")
        #expect(Self.exists(file.url), "the pass left the hand-off of the import that has not saved")
        file.end()
        #expect(!Self.exists(file.url))
        #expect(Self.registered(handOff).isEmpty)
    }

    // MARK: - Test 11

    /// How the room for a hand-off is in test 11 (first review of #60, B1; #61, N1).
    enum Room: String, CaseIterable, CustomTestStringConvertible {
        /// A PDF import, the free space one byte below 2 × the PDF + the thumbnail + the margin.
        case pdfBelowTheLine
        /// A PDF import, the free space exactly 2 × the PDF + the thumbnail + the margin.
        case pdfAtTheLine
        /// An image import whose link fails, room for the commit only (the PDF + the thumbnail + the margin).
        case imageCopyWithoutRoom
        /// An image import whose link fails, room for a copy.
        case imageCopyWithRoom
        /// An image import whose link holds, room for the commit only: a link takes none.
        case imageLinkWithoutRoom
        var testDescription: String { rawValue }

        var kind: StoreRoomFixtures.Kind {
            switch self {
            case .pdfBelowTheLine, .pdfAtTheLine: .pdf
            default: .images
            }
        }
    }

    struct LinkFailed: Error {}

    /// Test 11 (first review of #60, B1; the lines of #61, N1): a PDF import writes its `incoming-` file, and an image
    /// import copies its build file when the link fails, only when that leaves the commit's save its room (2 × the
    /// PDF's size + the thumbnail + `TextLayer.roomMargin`, read with the importer's free-space seam on the hand-off
    /// folder; the commit reads the store file's folder). Without room the import is `.imported` without a hand-off,
    /// nothing is written or left registered, and processing reads the store; with room (the line itself included) the
    /// hand-off is made and mapped. A link takes no room and is made whatever the free space. *Counter-proofs:* without
    /// the check in `writeIncoming`, `pdfBelowTheLine` counts one write; with `<=` for `<` in the rule, `pdfAtTheLine`
    /// counts none; without the check before the copy, `imageCopyWithoutRoom` leaves a copy; checking room before the
    /// link fails `imageLinkWithoutRoom`. T13 (`StoreRoomTests`) adds the plain figure and the reservations.
    @Test(arguments: Room.allCases)
    func aHandOffThatTakesRoomIsMadeOnlyWithRoom(_ room: Room) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let clock = TestClock()
        let handOff = try Self.handOff(store)
        let storeFolder = StoreRoom.folder(of: try #require(StoreRoom.storeURL(of: store.container)))
        let buildRoot = try TestSupport.makeBuildRoot()
        let thumbnail = Int64(StoreRoomFixtures.thumbnail.count)
        let margin = TextLayer.roomMargin
        let script = RoomScript(buildRoot: buildRoot, pdfSize: room.kind.pdfSize) { size in
            let free: Int64
            switch room {
            case .pdfBelowTheLine: free = 2 * size + thumbnail + margin - 1
            case .pdfAtTheLine: free = 2 * size + thumbnail + margin
            case .imageCopyWithoutRoom, .imageLinkWithoutRoom: free = size + thumbnail + margin
            case .imageCopyWithRoom: free = 1 << 40
            }
            return StoreRoomFixtures.free(free)
        }
        let writes = Mutex(0)
        var seams = DocumentImporter.Seams()
        seams.writeHandOff = { data, url in
            writes.withLock { $0 += 1 }
            try ProcessingHandOff.newFileWriter(data, url)
        }
        if [.imageCopyWithoutRoom, .imageCopyWithRoom].contains(room) {
            seams.linkHandOff = { _, _ in throw LinkFailed() }
        }
        seams.free = script.reader

        let id = try Self.imported(
            await room.kind.run(StoreRoomFixtures.importer(store, buildRoot: buildRoot, seams: seams)))

        let url = try Self.handOffURL(store, id)
        let made = ![.pdfBelowTheLine, .imageCopyWithoutRoom].contains(room)
        #expect(Self.exists(url) == made)
        #expect(TestSupport.entries(in: handOff.folder).count == (made ? 1 : 0))
        #expect(Self.registered(handOff).isEmpty, "no name stays registered")
        if room.kind == .pdf { #expect(writes.withLock { $0 } == (made ? 1 : 0)) }
        switch room {
        case .imageLinkWithoutRoom:
            #expect(script.asked == [storeFolder], "a link does not ask for room; the commit does")
        case .pdfBelowTheLine, .pdfAtTheLine:
            #expect(script.asked == [handOff.folder, storeFolder], "the hand-off, then the commit")
        case .imageCopyWithoutRoom, .imageCopyWithRoom:
            #expect(script.asked == [storeFolder, handOff.folder], "the commit, then the copy inside it")
        }
        let stored = try #require(try store.pdfData(of: id))
        let stage = RecordingStage()
        #expect(await store.queue(deviceA, stage: stage, clock: clock).run().done == 1)
        #expect(stage.all.map { $0.isFileBacked } == [made], made ? "the hand-off, mapped" : "the store's bytes")
        #expect(stage.all.first?.data == stored, "the bytes the import stored")
    }
}
