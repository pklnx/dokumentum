import DokumentumCore
import DokumentumKit
import DokumentumTestSupport
import Foundation
import PDFKit
import SwiftData
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import Dokumentum

/// An importer that answers from a script by file name and records the names it was given, in order.
final class StubImporter: DocumentImporting {
    let outcomes: [String: ImportOutcome]
    /// The answer to `importImages`.
    let imagesResult: ImageImportResult
    private let calls = Mutex<[String]>([])
    private let imageCalls = Mutex<[(items: [Data], title: String?, source: DocumentSource)]>([])
    private let editedCalls = Mutex<[(items: [EditedImage], title: String, source: DocumentSource)]>([])
    private let editedBytes = Mutex<[[Data?]]>([])
    /// Called at the start of each `importImages`, before it answers (a test reads the controller's state there).
    let onImportImages: (@Sendable () async -> Void)?
    /// Called in each `importEditedImages`, after it read the items' bytes and before it answers (a test holds the
    /// import there).
    let onImportEditedImages: (@Sendable () async -> Void)?

    init(
        _ outcomes: [String: ImportOutcome] = [:],
        images: ImageImportResult = ImageImportResult(outcome: .failed(.storeFailed)),
        onImportImages: (@Sendable () async -> Void)? = nil,
        onImportEditedImages: (@Sendable () async -> Void)? = nil
    ) {
        self.outcomes = outcomes
        self.imagesResult = images
        self.onImportImages = onImportImages
        self.onImportEditedImages = onImportEditedImages
    }

    var fileNames: [String] { calls.withLock { $0 } }
    /// The items, titles and sources `importImages` was given, per call.
    var imageImports: [(items: [Data], title: String?, source: DocumentSource)] { imageCalls.withLock { $0 } }
    /// The edited images, titles and sources `importEditedImages` was given, per call (pklnx/dokumentum-legacy#5, part 3).
    var editedImports: [(items: [EditedImage], title: String, source: DocumentSource)] {
        editedCalls.withLock { $0 }
    }
    /// The bytes of each `importEditedImages` call's items, read during the call (a staged pick's files are removed
    /// after its import), `nil` for an item that could not be read.
    var editedData: [[Data?]] { editedBytes.withLock { $0 } }

    func importImages(_ items: [Data], fileName: String, title: String?, source: DocumentSource) async
        -> ImageImportResult
    {
        imageCalls.withLock { $0.append((items, title, source)) }
        await onImportImages?()
        return imagesResult
    }

    /// The cleanup's edited import (pklnx/dokumentum-legacy#5, part 3) answers like `importImages`.
    func importEditedImages(_ items: [EditedImage], title: String, source: DocumentSource) async
        -> ImageImportResult
    {
        editedCalls.withLock { $0.append((items, title, source)) }
        let bytes = items.map { try? $0.bytes.read() }
        editedBytes.withLock { $0.append(bytes) }
        await onImportEditedImages?()
        return imagesResult
    }

    func importFile(data: Data, fileName: String, contentType: UTType?, source: DocumentSource) async
        -> ImportOutcome
    {
        calls.withLock { $0.append(fileName) }
        return outcomes[fileName] ?? .failed(.storeFailed)
    }
}

/// A reader that returns fixed bytes, or fails for the URLs in `failing` (a file that cannot be downloaded).
struct StubReader: ImportFileReading {
    var data = Data("%PDF".utf8)
    var failing: Set<URL> = []

    func read(_ url: URL) async throws -> Data {
        if failing.contains(url) { throw CocoaError(.fileReadNoPermission) }
        return data
    }
}

/// A photo from the picker: its bytes, nothing (not handed over), or an error.
struct StubPhoto: ImportPhotoItem {
    var data: Data?
    var fails = false

    func loadData() async throws -> Data? {
        if fails { throw CocoaError(.fileReadUnknown) }
        return data
    }
}

/// A library whose snapshot the test sets.
@MainActor
final class SnapshotSource: LibrarySource {
    var current: LibrarySnapshot
    let changes = AsyncStream<Void> { _ in }

    init(_ documents: [LibraryDocument]) {
        current = LibrarySnapshot(documents: documents)
    }

    func snapshot() -> LibrarySnapshot { current }

    nonisolated func loadPDF(instanceID: UUID) async -> PDFLoadState { .noDocument }
}

/// The window's imports (plan of pklnx/dokumentum-legacy#4, part 2): batch order, reader errors, the selection afterwards (PQ1), the
/// notice queue (PQ4), two windows on one importer, and the dropped files' copies.
@MainActor
struct ImportControllerTests {
    static let date = Date(timeIntervalSinceReferenceDate: 820_000_000)
    /// The library's fixed day and zone where a row is trashed at `date` (pklnx/dokumentum-legacy#16, part 1a): 10 days later, in UTC, so the
    /// row is in the Trash whatever day the test runs (review A, B1).
    static let utc = TimeZone(identifier: "UTC")!
    static let today = DeadlineDay.today(in: utc, now: date)!.adding(days: 10)!

    static func url(_ name: String) -> URL { URL(filePath: "/nonexistent/\(name)") }

    static func row(_ id: UUID, inbox: Bool = true, trashed: Bool = false) -> LibraryDocument {
        LibraryDocument(
            instanceID: id, title: "", documentDate: date, createdAt: date, isInbox: inbox,
            deletedAt: trashed ? date : nil)
    }

    @Test func aBatchKeepsItsOrderAndGoesOnAfterAFileThatCannotBeRead() async {
        let (a, c) = (UUID(), UUID())
        let importer = StubImporter(["a.pdf": .imported(instanceID: a), "c.pdf": .imported(instanceID: c)])
        let library = LibraryModel(source: SnapshotSource([Self.row(a), Self.row(c)]))
        let controller = ImportController(
            importer: importer, reader: StubReader(failing: [Self.url("b.pdf")]), library: library)

        let report = await controller.importFiles(["a.pdf", "b.pdf", "c.pdf"].map(Self.url))

        #expect(report.entries.map(\.fileName) == ["a.pdf", "b.pdf", "c.pdf"])
        #expect(
            report.entries.map(\.outcome) == [
                .imported(instanceID: a), .failed(.couldNotRead), .imported(instanceID: c),
            ])
        #expect(importer.fileNames == ["a.pdf", "c.pdf"], "the unread file never reaches the importer")
        #expect(controller.notices.shown != nil, "a failure is reported")
    }

    @Test func oneImportSelectsAndOpensItInTheInbox() async {
        let id = UUID()
        let source = SnapshotSource([])
        let library = LibraryModel(source: source)
        library.selection = .all
        // The importer's save is in the store before the controller reads it again.
        source.current = LibrarySnapshot(documents: [Self.row(id)])
        let controller = ImportController(
            importer: StubImporter(["a.pdf": .imported(instanceID: id)]), reader: StubReader(), library: library)

        await controller.importFiles([Self.url("a.pdf")])

        #expect(library.selection == .inbox)
        #expect(library.documents.map(\.instanceID) == [id], "the list shows the new document")
        #expect(library.selectedDocumentID == id)
        #expect(controller.notices.shown == nil, "nothing to report (PQ4)")
    }

    @Test func severalImportsShowTheInboxWithoutASelection() async {
        let (a, b) = (UUID(), UUID())
        let library = LibraryModel(source: SnapshotSource([Self.row(a), Self.row(b)]))
        library.selection = .all
        let controller = ImportController(
            importer: StubImporter(["a.pdf": .imported(instanceID: a), "b.pdf": .imported(instanceID: b)]),
            reader: StubReader(), library: library)

        await controller.importFiles([Self.url("a.pdf"), Self.url("b.pdf")])

        #expect(library.selection == .inbox)
        #expect(library.selectedDocumentID == nil)
    }

    @Test(arguments: [(true, false, LibrarySelection.inbox), (false, false, .all), (true, true, .trash)])
    func aSingleDuplicateSelectsTheExistingDocumentWhereItIs(inbox: Bool, trashed: Bool, list: LibrarySelection)
        async
    {
        let existing = UUID()
        let library = LibraryModel(
            source: SnapshotSource([Self.row(existing, inbox: inbox, trashed: trashed)]), today: { Self.today },
            timeZone: { Self.utc })
        library.selection = .documentType(UUID())
        let controller = ImportController(
            importer: StubImporter(["a.pdf": .duplicate(of: existing, title: "Alt", isTrashed: trashed)]),
            reader: StubReader(), library: library)

        await controller.importFiles([Self.url("a.pdf")])

        #expect(library.selection == list)
        #expect(library.selectedDocumentID == existing)
        #expect(controller.notices.shown != nil)
    }

    @Test func aNoticeWaitsWhileAnotherIsShown() async throws {
        let library = LibraryModel(source: SnapshotSource([]))
        let controller = ImportController(
            importer: StubImporter(["x.txt": .failed(.unsupportedType), "y.pdf": .failed(.passwordProtected)]),
            reader: StubReader(), library: library)

        await controller.importFiles([Self.url("x.txt")])
        let first = try #require(controller.notices.shown)
        await controller.importFiles([Self.url("y.pdf")])
        #expect(controller.notices.shown == first)
        #expect(controller.notices.waiting.count == 1)
        let second = try #require(controller.notices.waiting.first)
        #expect(first.message.contains("x.txt") && second.message.contains("y.pdf"))

        let next = controller.dismissNotice()
        #expect(controller.notices.shown == nil, "not in the same update as the dismissal")
        await next.value
        #expect(controller.notices.shown == second)
        #expect(controller.notices.waiting.isEmpty)
    }

    /// Two windows: two controllers on the app's one importer. The first import is held after its first
    /// duplicate check while the second window imports the same bytes; one document, one duplicate.
    @Test func twoWindowsOnOneImporterGiveOneDocumentAndOneDuplicate() async throws {
        let container = try makeInMemoryContainer()
        let importer = DocumentImporter(
            container: container, deviceID: "DEVICE-A", buildRoot: TestStagingRoot.build.url)
        let reader = StubReader(data: SyntheticPDF.make(pages: [["Gleich"]]))
        let first = ImportController(
            importer: importer, reader: reader,
            library: LibraryModel(source: StoreLibrarySource(container: container)))
        let second = ImportController(
            importer: importer, reader: reader,
            library: LibraryModel(source: StoreLibrarySource(container: container)))
        let held = Checkpoint()
        defer { held.release() }
        let environment = ProcessingEnvironment(defaultsSuite: nil, importWillCommit: { await held.pass() })

        let firstRun = Task {
            await ProcessingEnvironment.$current.withValue(environment) {
                await first.importFiles([Self.url("Eins.pdf")])
            }
        }
        await held.reached()
        let secondReport = await second.importFiles([Self.url("Zwei.pdf")])
        held.release()
        let firstReport = await firstRun.value

        let documents = try container.mainContext.fetch(FetchDescriptor<Document>())
        #expect(documents.count == 1)
        let id = try #require(documents.first?.instanceID)
        #expect(secondReport.entries.map(\.outcome) == [.imported(instanceID: id)])
        #expect(firstReport.entries.map(\.outcome) == [.duplicate(of: id, title: "Zwei", isTrashed: false)])
    }

    @Test func aDroppedFileIsCopiedUnderItsNameAndTheCopyIsRemovedAfterTheImport() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DokumentumTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appending(path: "Rechnung März.pdf")
        let data = SyntheticPDF.make(pages: [["Rechnung"]])
        try data.write(to: original)

        let dropped = try ImportedFile(copying: original, into: folder.appending(path: "Dropped"))
        #expect(dropped.url.lastPathComponent == "Rechnung März.pdf")
        #expect(dropped.url != original)
        #expect(try Data(contentsOf: dropped.url) == data)

        let id = UUID()
        let importer = StubImporter(["Rechnung März.pdf": .imported(instanceID: id)])
        let controller = ImportController(
            importer: importer, reader: CoordinatedFileReader(), library: LibraryModel(source: SnapshotSource([])))
        let report = await controller.importDropped([dropped])

        #expect(report.entries.map(\.outcome) == [.imported(instanceID: id)])
        #expect(
            !FileManager.default.fileExists(atPath: dropped.url.deletingLastPathComponent().path(percentEncoded: false))
        )
        #expect(FileManager.default.fileExists(atPath: original.path(percentEncoded: false)), "the original stays")
    }

    @Test func theCoordinatedReaderReadsAFileAndFailsForAMissingOne() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DokumentumTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "a.pdf")
        try Data("bytes".utf8).write(to: file)

        #expect(try await CoordinatedFileReader().read(file) == Data("bytes".utf8))
        await #expect(throws: (any Error).self) {
            try await CoordinatedFileReader().read(folder.appending(path: "missing.pdf"))
        }
    }

    /// Photos picked together (pklnx/dokumentum-legacy#5, part 3, plan test 17): they open the cleanup, a page per photo in selection
    /// order, and nothing is imported until Save; Save imports the kept pages as one edited import, titled with the
    /// time, which opens (PQ1).
    @Test func photosOpenTheCleanupAndSaveImportsThemTogetherWithAPhotoTitle() async throws {
        let id = UUID()
        let importer = StubImporter(images: ImageImportResult(outcome: .imported(instanceID: id)))
        let library = LibraryModel(source: SnapshotSource([Self.row(id)]))
        let root = TestStagingRoot()
        defer { root.remove() }
        let controller = ImportController(
            importer: importer, reader: StubReader(), library: library, detector: StubPageDetector(),
            now: { Self.date }, makeStaging: root.factory())
        let bytes = ["eins", "zwei", "drei"].map(CleanupPhotos.photo)

        let picked = await controller.importPhotos(bytes.map { StubPhoto(data: $0) })

        #expect(picked.entries.isEmpty, "nothing imported before Save")
        #expect(importer.imageImports.isEmpty && importer.editedImports.isEmpty)
        let cleanup = try #require(controller.cleanup)
        #expect(cleanup.pages.map(\.image) == [0, 1, 2])
        #expect(try cleanup.photos.map { try $0.read() } == bytes)

        // Save closes the sheet first and imports once it is gone (the sheet's onDismiss).
        controller.closeCleanupForSave()
        #expect(controller.cleanup == nil)
        #expect(controller.isSavingPhotos, "“Saving photos…” while the import runs")
        #expect(importer.editedImports.isEmpty, "nothing imported while the sheet closes")
        let report = await controller.importSavedCleanup()
        #expect(!controller.isSavingPhotos)
        #expect(await controller.importSavedCleanup().entries.isEmpty, "imported once")

        let call = try #require(importer.editedImports.first)
        #expect(importer.editedImports.count == 1)
        #expect(importer.imageImports.isEmpty, "not the unedited import")
        #expect(importer.editedData == [bytes])
        #expect(call.title == ImportController.photoTitle(at: Self.date))
        #expect(call.source == .image)
        #expect(report.entries.map(\.outcome) == [.imported(instanceID: id)])
        #expect(controller.cleanup == nil)
        #expect(library.selection == .inbox)
        #expect(library.selectedDocumentID == id, "one new document opens (PQ1)")
        #expect(controller.notices.shown == nil, "nothing to report (PQ4)")
    }

    /// A photo Photos cannot hand over, or one that is no image, is not in the cleanup and is counted, after
    /// Save, with the ones the importer could not decode.
    @Test func aPhotoThatIsNotHandedOverOrNotAnImageIsLeftOutAndCounted() async throws {
        let id = UUID()
        let importer = StubImporter(images: ImageImportResult(outcome: .imported(instanceID: id), leftOut: 1))
        let root = TestStagingRoot()
        defer { root.remove() }
        let controller = ImportController(
            importer: importer, reader: StubReader(), library: LibraryModel(source: SnapshotSource([Self.row(id)])),
            detector: StubPageDetector(), makeStaging: root.factory())
        let (first, last) = (CleanupPhotos.photo("eins"), CleanupPhotos.photo("vier"))

        await controller.importPhotos([
            StubPhoto(data: first), StubPhoto(data: nil), StubPhoto(fails: true),
            StubPhoto(data: Data("kein Bild".utf8)), StubPhoto(data: last),
        ])
        #expect(controller.cleanup?.photos.count == 2, "the readable photos handed over")
        #expect(controller.cleanup?.pages.map(\.image) == [0, 1], "a page for each image")
        #expect(controller.cleanup?.leftOut == 3)
        let report = await controller.saveCleanup()

        #expect(importer.editedData == [[first, last]])
        #expect(report.entries.map(\.leftOut) == [4])
        let notice = try #require(controller.notices.shown)
        #expect(notice.message == String(localized: "\(4) photos could not be read and were left out."))
    }

    /// A review of pklnx/dokumentum-legacy#133, finding 3: a Save whose sheet never reported its dismissal is imported when the next pick
    /// opens, before that pick's cleanup, and never by the next sheet's dismissal (here after its Cancel).
    @Test func aSaveWhoseSheetDidNotReportItsDismissalIsImportedBeforeTheNextPick() async throws {
        let id = UUID()
        let importer = StubImporter(images: ImageImportResult(outcome: .imported(instanceID: id)))
        let root = TestStagingRoot()
        defer { root.remove() }
        let controller = ImportController(
            importer: importer, reader: StubReader(), library: LibraryModel(source: SnapshotSource([Self.row(id)])),
            detector: StubPageDetector(), makeStaging: root.factory())
        let (first, second) = (CleanupPhotos.photo("eins"), CleanupPhotos.photo("zwei"))

        await controller.importPhotos([StubPhoto(data: first)])
        controller.closeCleanupForSave()
        #expect(importer.editedImports.isEmpty, "no dismissal reported yet")

        await controller.importPhotos([StubPhoto(data: second)])
        #expect(importer.editedData == [[first]], "the first Save, before the new pick")
        #expect(try controller.cleanup?.photos.map { try $0.read() } == [second])

        controller.cancelCleanup()
        await controller.importSavedCleanup()
        #expect(importer.editedImports.count == 1, "the second sheet's Cancel imports nothing")
    }

    @Test func noPhotoHandedOverIsOneFailureAndOpensNoCleanup() async throws {
        let importer = StubImporter()
        let root = TestStagingRoot()
        defer { root.remove() }
        let controller = ImportController(
            importer: importer, reader: StubReader(), library: LibraryModel(source: SnapshotSource([])),
            detector: StubPageDetector(), now: { Self.date }, makeStaging: root.factory())

        let report = await controller.importPhotos([StubPhoto(data: nil), StubPhoto(fails: true)])

        #expect(controller.cleanup == nil)
        #expect(importer.imageImports.isEmpty && importer.editedImports.isEmpty)
        #expect(report.entries.map(\.outcome) == [.failed(.couldNotRead)])
        #expect(report.entries.map(\.fileName) == [ImportController.photoTitle(at: Self.date)])
        #expect(controller.notices.shown != nil)
        #expect(await controller.importPhotos([]).entries.isEmpty, "an empty pick is no batch")
    }

    /// Photos handed over that are no images: one failure, no cleanup.
    @Test func noReadablePhotoIsOneFailureAndOpensNoCleanup() async throws {
        let root = TestStagingRoot()
        defer { root.remove() }
        let controller = ImportController(
            importer: StubImporter(), reader: StubReader(), library: LibraryModel(source: SnapshotSource([])),
            detector: StubPageDetector(), now: { Self.date }, makeStaging: root.factory())

        let report = await controller.importPhotos([StubPhoto(data: Data("kein Bild".utf8))])

        #expect(controller.cleanup == nil)
        #expect(report.entries.map(\.outcome) == [.failed(.unreadableImage)])
        #expect(controller.notices.shown != nil)
    }

    // MARK: Picked photos wait on disk, one at a time (pklnx/dokumentum-legacy#73, item 2)

    /// A controller for the staging tests, with its stub importer, on a temporary staging root.
    static func stagingController(
        _ root: TestStagingRoot, importer: StubImporter = StubImporter(),
        detector: StubPageDetector = StubPageDetector(),
        write: @escaping StagingFolder.Writer = StagingFolder.atomicWriter
    ) -> ImportController {
        ImportController(
            importer: importer, reader: StubReader(), library: LibraryModel(source: SnapshotSource([])),
            detector: detector, now: { Self.date }, makeStaging: root.factory(write: write))
    }

    /// Plan test 2: the picked photos are loaded and staged one after another. At most one photo's bytes are alive,
    /// and photo i's bytes are released before photo i + 1 is loaded; each is written as file i, in order, never on
    /// the main thread; the files hold the photos' bytes, and the cleanup opens with a page per photo and its size.
    @Test func photosAreLoadedAndStagedOneAfterAnother() async throws {
        let root = TestStagingRoot()
        defer { root.remove() }
        let controller = Self.stagingController(root)
        let tracker = ByteTracker()
        let bytes = (0..<5).map { CleanupPhotos.photo("Seite \($0)") }

        await controller.importPhotos(bytes.enumerated().map { TrackedPhoto(index: $0, data: $1, tracker: tracker) })

        #expect(tracker.mostLive == 1, "photos alive at once: \(tracker.log)")
        let expected: [ByteTracker.Event] = (0..<5).flatMap { [.loaded($0), .read($0), .released($0)] }
        #expect(tracker.log == expected, "each photo released before the next is loaded")
        #expect(tracker.live == 0)
        #expect(root.recordedWrites.map(\.index) == [0, 1, 2, 3, 4], "written in order")
        #expect(root.recordedWrites.allSatisfy { !$0.onMainThread }, "a write ran on the main thread")
        let cleanup = try #require(controller.cleanup)
        let folder = try #require(cleanup.staging?.url)
        let files = try (0..<5).map { try Data(contentsOf: folder.appending(path: String($0))) }
        #expect(files == bytes, "the files hold the photos' bytes")
        #expect(cleanup.pages.map(\.image) == [0, 1, 2, 3, 4])
        #expect(cleanup.pages.allSatisfy { $0.size == CGSize(width: 1200, height: 1600) })
        #expect(cleanup.leftOut == 0)
        #expect(!controller.isLoadingPhotos)
        await controller.cancelCleanup().value
    }

    /// The ends of a pick, for `theStagingFolderIsRemovedWhenThePickEnds`.
    enum PickEnd: CaseIterable, Sendable {
        case saveImported, saveDuplicate, cancel, noPhotoArrived, noneReadable
    }

    /// Plan test 6: the pick's folder is removed on every end of the pick. A Save removes it only once the import
    /// returned, whatever the outcome: the files are there while the import runs.
    @Test(arguments: PickEnd.allCases)
    func theStagingFolderIsRemovedWhenThePickEnds(_ end: PickEnd) async throws {
        let root = TestStagingRoot()
        defer { root.remove() }
        let importing = Checkpoint()
        defer { importing.release() }
        let id = UUID()
        let outcome: ImportOutcome =
            end == .saveDuplicate ? .duplicate(of: id, title: "Alt", isTrashed: false) : .imported(instanceID: id)
        let importer = StubImporter(
            images: ImageImportResult(outcome: outcome), onImportEditedImages: { await importing.pass() })
        let controller = Self.stagingController(root, importer: importer)
        let photos = ["eins", "zwei"].map { StubPhoto(data: CleanupPhotos.photo($0)) }

        switch end {
        case .noPhotoArrived:
            let report = await controller.importPhotos([StubPhoto(data: nil), StubPhoto(fails: true)])
            #expect(report.entries.map(\.outcome) == [.failed(.couldNotRead)])
        case .noneReadable:
            let report = await controller.importPhotos([StubPhoto(data: Data("kein Bild".utf8))])
            #expect(report.entries.map(\.outcome) == [.failed(.unreadableImage)])
        case .cancel:
            await controller.importPhotos(photos)
            let folder = try #require(controller.cleanup?.staging?.url)
            #expect(TestStagingRoot.exists(folder))
            await controller.cancelCleanup().value
        case .saveImported, .saveDuplicate:
            await controller.importPhotos(photos)
            let folder = try #require(controller.cleanup?.staging?.url)
            let save = Task { await controller.saveCleanup() }
            await importing.reached()
            #expect(TestStagingRoot.exists(folder.appending(path: "1")), "the files stay while the import runs")
            importing.release()
            #expect(await TestSupport.waitForEnd(of: save))
            #expect(await save.value.entries.map(\.outcome) == [outcome])
            #expect(importer.editedData == [photos.map(\.data)], "the import read the staged photos")
        }

        #expect(root.madeFolders.count == 1, "the pick made its folder")
        #expect(root.madeFolders.allSatisfy { !TestStagingRoot.exists($0) }, "the pick's folder is gone")
        #expect(root.folderNames.isEmpty, "\(root.folderNames)")
        #expect(controller.cleanup == nil && !controller.isLoadingPhotos)
    }

    /// Plan test 6b (with note 1 of the delta review): a second pick while one loads is refused, also while the
    /// first waits for a Save to be imported (the flag is set before the first `await`). It loads nothing, and the
    /// first pick's cleanup opens with only its folder under the root.
    @Test func aSecondPickWhileOneLoadsIsRefused() async throws {
        let root = TestStagingRoot()
        defer { root.remove() }
        let importing = Checkpoint()
        defer { importing.release() }
        let loading = Checkpoint()
        defer { loading.release() }
        let importer = StubImporter(
            images: ImageImportResult(outcome: .imported(instanceID: UUID())),
            onImportEditedImages: { await importing.pass() })
        let controller = Self.stagingController(root, importer: importer)
        let tracker = ByteTracker()
        func photo(_ index: Int, onLoad: (@Sendable () async -> Void)? = nil) -> TrackedPhoto {
            TrackedPhoto(index: index, data: CleanupPhotos.photo("Seite \(index)"), tracker: tracker, onLoad: onLoad)
        }
        // A Save whose sheet has not reported its dismissal: the next pick imports it first.
        await controller.importPhotos([StubPhoto(data: CleanupPhotos.photo("alt"))])
        controller.closeCleanupForSave()

        let pick = Task { await controller.importPhotos([photo(0), photo(1, onLoad: { await loading.pass() })]) }
        await importing.reached()
        #expect(controller.isLoadingPhotos, "set before the Save's import")
        let duringSave = await controller.importPhotos([photo(10)])
        importing.release()
        await loading.reached()
        let duringLoad = await controller.importPhotos([photo(11)])
        #expect(controller.isLoadingPhotos)
        loading.release()
        #expect(await TestSupport.waitForEnd(of: pick))

        #expect(duringSave.entries.isEmpty && duringLoad.entries.isEmpty)
        #expect(!tracker.log.contains(.loaded(10)) && !tracker.log.contains(.loaded(11)), "the second picks loaded")
        let cleanup = try #require(controller.cleanup)
        #expect(cleanup.pages.count == 2)
        let folder = try #require(cleanup.staging?.url)
        #expect(root.folderNames == [folder.lastPathComponent], "only the first pick's folder")
        #expect(!controller.isLoadingPhotos)
        await controller.cancelCleanup().value
    }

    /// Plan test 7: a photo whose file cannot be written is left out and counted, and the pick goes on; a pick whose
    /// folder cannot be created (its root is a file) is one failure, opens no cleanup and loads nothing.
    @Test func aPhotoThatCannotBeStagedIsLeftOutAndCounted() async throws {
        let root = TestStagingRoot()
        defer { root.remove() }
        let id = UUID()
        let importer = StubImporter(images: ImageImportResult(outcome: .imported(instanceID: id)))
        let controller = ImportController(
            importer: importer, reader: StubReader(), library: LibraryModel(source: SnapshotSource([Self.row(id)])),
            detector: StubPageDetector(), now: { Self.date },
            makeStaging: root.factory { data, url in
                if url.lastPathComponent == "1" { throw CocoaError(.fileWriteOutOfSpace) }
                try StagingFolder.atomicWriter(data, url)
            })
        let bytes = ["eins", "zwei", "drei"].map(CleanupPhotos.photo)

        await controller.importPhotos(bytes.map { StubPhoto(data: $0) })

        let cleanup = try #require(controller.cleanup)
        #expect(cleanup.pages.map(\.image) == [0, 1])
        #expect(try cleanup.photos.map { try $0.read() } == [bytes[0], bytes[2]])
        #expect(cleanup.leftOut == 1)
        let report = await controller.saveCleanup()
        #expect(report.entries.map(\.leftOut) == [1])
        #expect(controller.notices.shown?.message == String(localized: "One photo could not be read and was left out."))

        let file = root.url.appending(path: "root")
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        let refused = ImportController(
            importer: importer, reader: StubReader(), library: LibraryModel(source: SnapshotSource([])),
            detector: StubPageDetector(), now: { Self.date }, makeStaging: root.factory(root: file))
        let tracker = ByteTracker()

        let failed = await refused.importPhotos([TrackedPhoto(index: 0, data: bytes[0], tracker: tracker)])

        #expect(failed.entries.map(\.outcome) == [.failed(.couldNotRead)])
        #expect(refused.cleanup == nil)
        #expect(tracker.log.isEmpty, "a photo was loaded")
    }

    /// Plan test 8: a cancelled pick stops before the next photo, removes its folder, and opens and shows nothing.
    @Test func aCancelledPickStopsBeforeTheNextPhoto() async throws {
        let root = TestStagingRoot()
        defer { root.remove() }
        let held = Checkpoint()
        defer { held.release() }
        let controller = Self.stagingController(root)
        let tracker = ByteTracker()
        let hold: @Sendable () async -> Void = { await held.pass() }
        let photos = (0..<3).map { index in
            TrackedPhoto(
                index: index, data: CleanupPhotos.photo("Seite \(index)"), tracker: tracker,
                onLoad: index == 1 ? hold : nil)
        }

        let pick = Task { await controller.importPhotos(photos) }
        await held.reached()
        pick.cancel()
        held.release()
        #expect(await TestSupport.waitForEnd(of: pick))

        #expect(await pick.value.entries.isEmpty)
        #expect(!tracker.log.contains(.loaded(2)), "photo 2 was loaded: \(tracker.log)")
        #expect(controller.cleanup == nil, "a cleanup opened")
        #expect(controller.notices.shown == nil, "a notice was shown")
        #expect(root.madeFolders.count == 1)
        #expect(root.folderNames.isEmpty, "the folder stayed: \(root.folderNames)")
        #expect(!controller.isLoadingPhotos)
    }

    /// The files picker, ⌘O and a drop accept images as well as PDFs (part 3).
    @Test func thePickerAcceptsPDFsAndImages() {
        #expect(ImportController.importableTypes == [.pdf, .image])
    }

    @Test func theSyntheticFilesAreTwoPDFsAPortraitPhotoAndACopyOfTheFirst() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DokumentumTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = try UITestImportSynthetic.writeFiles(into: folder)

        #expect(
            urls.map(\.lastPathComponent) == [
                "Rechnung Stadtwerke.pdf", "Kontoauszug Oktober.pdf", "Kassenbon Bäckerei.jpg", "Rechnung Kopie.pdf",
            ])
        let bytes = try urls.map { try Data(contentsOf: $0) }
        #expect(bytes[0] == bytes[3])
        #expect(bytes[0] != bytes[1])
        // The photo is stored as landscape pixels with orientation 6 and becomes a portrait page.
        let page = try #require(
            try PDFBuilder.makePDF(fromImageData: [bytes[2]], into: folder.appending(path: "built.pdf")))
        let size = try #require(PDFDocument(url: page.url)?.page(at: 0)?.bounds(for: .mediaBox).size)
        #expect(size.height > size.width, "a portrait page: \(size)")
        #expect(
            !UITestImportSynthetic.isRequested(
                arguments: [UITestImportSynthetic.argument, "YES"],
                launchStore: LaunchStore(choice: .local, opened: .local)),
            "never into a store on disk")
        #expect(
            UITestImportSynthetic.isRequested(
                arguments: [UITestImportSynthetic.argument, "YES"],
                launchStore: LaunchStore(choice: .inMemory(seed: false), opened: .inMemory)))
    }

    /// Saving is "gespeichert" in German, never "gesichert" (maintainer decision of 2026-11-11, pklnx/dokumentum-legacy#160): the title line
    /// of the info panel and the import notice's line for a store failure.
    @Test func theGermanSaveFailureTextsSayGespeichert() throws {
        let path = try #require(Bundle.main.path(forResource: "de", ofType: "lproj"), "no German localization")
        let german = try #require(Bundle(path: path))
        func de(_ key: String) -> String { german.localizedString(forKey: key, value: "missing", table: nil) }
        #expect(de("The title could not be saved.") == "Der Titel konnte nicht gespeichert werden.")
        #expect(
            String(format: de("“%@” could not be saved in the archive."), "Rechnung.pdf")
                == "„Rechnung.pdf“ konnte nicht im Archiv gespeichert werden.")
    }

    /// T9, app (#61): a scan's no-room line is N1s and differs from the app's N1 (the scan's pages are not kept), the
    /// scan's other lines are the app's, and the kept line and title are N2 and N2t, in English and German.
    /// *Counter-proofs:* `.scan` without its own `.noRoom` line fails the first expectation; a `.noRoom` case giving
    /// the generic save failure fails the N1 rows.
    @Test func theNoRoomLinesOfTheAppAndTheScan() throws {
        let n1 =
            "“%@” was not imported: there is not enough free storage on this device. Free up storage, then import it again."
        let n1s =
            "“%@” was not saved: there is not enough free storage on this device. Free up storage, then scan the pages again."
        let n2 =
            "“%@” was not imported yet: there is not enough free storage on this device. It is kept and imported the next time you open Dokumentum after freeing up storage."
        let n2t = "Not imported yet"
        func live(_ key: String) -> String { Bundle.main.localizedString(forKey: key, value: "missing", table: nil) }
        let name = "Scan 1.pdf"
        let app = ImportNoticeStrings.app.failureLine(name, .noRoom)
        let scan = ImportNoticeStrings.scan.failureLine(name, .noRoom)
        #expect(scan != app)
        #expect(app == String(format: live(n1), name))
        #expect(scan == String(format: live(n1s), name))
        #expect(ImportNoticeStrings.scan.failureLine(name, .empty) == ImportNoticeStrings.app.failureLine(name, .empty))
        #expect(ImportNoticeStrings.app.keptLine(name) == String(format: live(n2), name))
        #expect(ImportNoticeStrings.app.notImportedYet() == live(n2t))

        let path = try #require(Bundle.main.path(forResource: "de", ofType: "lproj"), "no German localization")
        let german = try #require(Bundle(path: path))
        func de(_ key: String) -> String { german.localizedString(forKey: key, value: "missing", table: nil) }
        #expect(
            String(format: de(n1), "a.pdf")
                == "„a.pdf“ wurde nicht importiert: Auf diesem Gerät ist nicht genug Speicherplatz frei. Gib Speicherplatz frei und importiere die Datei dann noch einmal."
        )
        #expect(
            String(format: de(n1s), "a.pdf")
                == "„a.pdf“ wurde nicht gespeichert: Auf diesem Gerät ist nicht genug Speicherplatz frei. Gib Speicherplatz frei und scanne die Seiten dann noch einmal."
        )
        #expect(
            String(format: de(n2), "a.pdf")
                == "„a.pdf“ wurde noch nicht importiert: Auf diesem Gerät ist nicht genug Speicherplatz frei. Die Datei wird aufbewahrt und importiert, wenn du Speicherplatz freigegeben hast und Dokumentum wieder öffnest."
        )
        #expect(de(n2t) == "Noch nicht importiert")
    }
}
