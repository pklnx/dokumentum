import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import DokumentumCore

/// Images and photos become PDFs (plan of pklnx/dokumentum-legacy#4, part 3): the hash is the input's (T3), duplicates by that hash,
/// several photos in one document in their order, unreadable images. Every image is generated in the test.
struct DocumentImporterImageTests {
    static func importer(_ container: ModelContainer) throws -> DocumentImporter {
        try DocumentImporterTests.importer(container)
    }

    static func documents(in container: ModelContainer) throws -> [Document] {
        try DocumentImporterTests.documents(in: container)
    }

    @Test func anImageFileBecomesAOnePagePDFWhoseHashIsTheImagesBytes() async throws {
        let container = try TestSupport.makeContainer()
        let saves = SaveCounter(container)
        let image = TestImage.make(width: 1200, height: 900)

        let outcome = try await Self.importer(container).importFile(
            data: image, fileName: "Kassenbon.jpg", contentType: nil, source: .file)

        let document = try #require(try Self.documents(in: container).first)
        #expect(try Self.documents(in: container).count == 1)
        #expect(outcome == .imported(instanceID: document.instanceID))
        #expect(saves.count == 1, "document, file and text in one save")
        #expect(document.source == .image)
        #expect(document.title == "Kassenbon")
        #expect(document.originalFileName == "Kassenbon.jpg")
        #expect(document.isInbox)
        #expect(document.processingState == .pending)
        #expect(document.processingDeviceID == DocumentImporterTests.deviceID)
        let pdf = try #require(document.file?.pdfData)
        #expect(pdf.starts(with: Data("%PDF".utf8)), "the stored file is a PDF")
        #expect(document.pageCount == 1)
        #expect(document.fileSize == pdf.count)
        #expect(document.contentHash == ContentHash.sha256(image), "the hash of the image as received")
        #expect(document.contentHash != ContentHash.sha256(pdf), "never the built PDF's")
        #expect(document.text?.extractedText == "")
    }

    @Test func aSecondImportOfTheSameImageIsADuplicate() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let image = TestImage.make(width: 800, height: 600)
        let first = await importer.importFile(data: image, fileName: "Bon.jpg", contentType: nil, source: .file)
        guard case .imported(let id) = first else {
            Issue.record("not imported: \(first)")
            return
        }
        let saves = SaveCounter(container)

        let again = await importer.importFile(data: image, fileName: "Bon Kopie.jpg", contentType: .jpeg, source: .file)
        let asPhoto = await importer.importImages([image], fileName: "", title: "Photo", source: .image)

        #expect(again == .duplicate(of: id, title: "Bon", isTrashed: false))
        #expect(asPhoto == ImageImportResult(outcome: .duplicate(of: id, title: "Bon", isTrashed: false)))
        #expect(saves.count == 0, "a duplicate writes nothing")
        #expect(try Self.documents(in: container).count == 1)
    }

    /// The first check, before the PDF is built, finds the duplicate: it never reaches the commit step, whether
    /// the image comes as a file or as a photo. The import that goes through first is the control that the counter
    /// counts.
    @Test func aDuplicateImageIsFoundBeforeThePDFIsBuilt() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let commits = CommitCounter()
        let image = TestImage.make(width: 800, height: 600)
        let first = await commits.run {
            await importer.importImages([image], fileName: "", title: "Eins", source: .image)
        }
        guard case .imported(let id) = first.outcome else {
            Issue.record("not imported: \(first)")
            return
        }
        #expect(commits.count == 1, "an import that goes through reaches the commit step")

        let asPhoto = await commits.run {
            await importer.importImages([image], fileName: "", title: "Zwei", source: .image)
        }
        let asFile = await commits.run {
            await importer.importFile(data: image, fileName: "Drei.jpg", contentType: nil, source: .file)
        }

        let duplicate = ImportOutcome.duplicate(of: id, title: "Eins", isTrashed: false)
        #expect(asPhoto == ImageImportResult(outcome: duplicate))
        #expect(asFile == duplicate)
        #expect(commits.count == 1, "the duplicates were found before the commit step")
    }

    @Test func threePhotosGiveOneThreePageDocumentInTheirOrder() async throws {
        let container = try TestSupport.makeContainer()
        let photos = [
            TestImage.make(width: 1200, height: 900),
            TestImage.make(width: 900, height: 1200, exifOrientation: 6),
            TestImage.make(width: 600, height: 600, type: .png),
        ]

        let result = try await Self.importer(container).importImages(
            photos, fileName: "", title: "Photo 7.11.2026, 20:15", source: .image)

        let document = try #require(try Self.documents(in: container).first)
        #expect(try Self.documents(in: container).count == 1)
        #expect(result == ImageImportResult(outcome: .imported(instanceID: document.instanceID), leftOut: 0))
        #expect(document.title == "Photo 7.11.2026, 20:15")
        #expect(document.originalFileName == "")
        #expect(document.source == .image)
        #expect(document.pageCount == 3)
        #expect(document.contentHash == ContentHash.sha256(photos.reduce(Data(), +)), "the photos joined in order")
        let pdf = try #require(document.file?.pdfData)
        #expect(
            TestPDFReader.pageSizes(pdf) == [
                CGSize(width: 595, height: 446), CGSize(width: 595, height: 793), CGSize(width: 595, height: 595),
            ], "the pages in selection order")
    }

    /// The documented consequence of the hash rule (T3, PQ5): the same photos in another order are another
    /// selection, so another document; the same order again is a duplicate.
    @Test func theSamePhotosInAnotherOrderAreNotADuplicate() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let (a, b, c) = (
            TestImage.make(width: 300, height: 200, shade: 250), TestImage.make(width: 300, height: 200, shade: 240),
            TestImage.make(width: 300, height: 200, shade: 230)
        )

        let first = await importer.importImages([a, b, c], fileName: "", title: "Eins", source: .image)
        let reordered = await importer.importImages([c, a, b], fileName: "", title: "Zwei", source: .image)
        let again = await importer.importImages([a, b, c], fileName: "", title: "Drei", source: .image)

        guard case .imported(let id) = first.outcome, case .imported = reordered.outcome else {
            Issue.record("not imported: \(first), \(reordered)")
            return
        }
        #expect(again.outcome == .duplicate(of: id, title: "Eins", isTrashed: false))
        #expect(try Self.documents(in: container).map(\.title) == ["Eins", "Zwei"])
    }

    @Test func anUnreadablePhotoIsLeftOutCountedAndStillInTheHash() async throws {
        let container = try TestSupport.makeContainer()
        let photos = [TestImage.make(width: 400, height: 300), Data("kein Bild".utf8)]

        let result = try await Self.importer(container).importImages(
            photos, fileName: "", title: "Foto", source: .image)

        let document = try #require(try Self.documents(in: container).first)
        #expect(result == ImageImportResult(outcome: .imported(instanceID: document.instanceID), leftOut: 1))
        #expect(document.pageCount == 1)
        #expect(document.contentHash == ContentHash.sha256(photos.reduce(Data(), +)))
    }

    /// The image path never rasterizes a PDF (pklnx/dokumentum-legacy#86, T3): Photos goes there without a type check. Alone it fails;
    /// among photos it is left out and counted, and its bytes stay in the hash.
    @Test func aPDFAmongPhotosIsNeverRasterized() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let saves = SaveCounter(container)
        let pdf = TestPDF.make(pages: ["Vertrag", "Seite 2", "Seite 3"])

        let alone = await importer.importImages([pdf], fileName: "", title: "Foto", source: .image)

        #expect(alone == ImageImportResult(outcome: .failed(.unreadableImage)))
        #expect(saves.count == 0)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<Document>()) == 0)

        let photo = TestImage.make(width: 400, height: 300)
        let mixed = await importer.importImages([photo, pdf], fileName: "", title: "Foto", source: .image)

        let document = try #require(try Self.documents(in: container).first, "not imported: \(mixed)")
        #expect(mixed == ImageImportResult(outcome: .imported(instanceID: document.instanceID), leftOut: 1))
        #expect(document.pageCount == 1)
        #expect(document.contentHash == ContentHash.sha256(photo + pdf), "the PDF's bytes stay in the hash")
    }

    @Test(arguments: [
        ("Kaputt.jpg", Data("kein Bild".utf8), ImportFailure.unreadableImage),
        ("Leer.png", Data(), .empty),
        ("Notiz.txt", Data("Text".utf8), .unsupportedType),
    ])
    func anImageThatFailsInsertsNothing(fileName: String, data: Data, failure: ImportFailure) async throws {
        let container = try TestSupport.makeContainer()
        let saves = SaveCounter(container)

        let outcome = try await Self.importer(container).importFile(
            data: data, fileName: fileName, contentType: nil, source: .file)
        let photos = try await Self.importer(container).importImages(
            [Data("kein Bild".utf8)], fileName: "", title: "Foto", source: .image)

        #expect(outcome == .failed(failure))
        #expect(photos == ImageImportResult(outcome: .failed(.unreadableImage)))
        #expect(saves.count == 0)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<Document>()) == 0)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<DocumentFile>()) == 0)
    }

    /// Building takes time, so the commit checks again: the first import is held after its PDF was built while
    /// the second imports the same image completely. One document, one duplicate.
    @Test func twoConcurrentImportsOfTheSameImageGiveOneDocumentAndOneDuplicate() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let image = TestImage.make(width: 640, height: 480)
        let held = Checkpoint()
        defer { held.release() }

        let environment = ProcessingEnvironment(defaultsSuite: nil, importWillCommit: { await held.pass() })
        let first = Task {
            await ProcessingEnvironment.$current.withValue(environment) {
                await importer.importImages([image], fileName: "", title: "Eins", source: .image)
            }
        }
        await held.reached()
        let second = await importer.importFile(data: image, fileName: "Zwei.jpg", contentType: nil, source: .file)
        held.release()
        let firstResult = await first.value

        let document = try #require(try Self.documents(in: container).first)
        #expect(try Self.documents(in: container).count == 1)
        #expect(second == .imported(instanceID: document.instanceID))
        #expect(
            firstResult
                == ImageImportResult(outcome: .duplicate(of: document.instanceID, title: "Zwei", isTrashed: false)))
    }

    /// A multi-page TIFF through Files, ⌘O or drop (no type) and through the share queue (a declared type) is one
    /// document with a page per frame (pklnx/dokumentum-legacy#90); the hash is still the file's bytes, so the same TIFF again is a
    /// duplicate.
    @Test(arguments: [("Fax.tiff", nil), ("Fax", UTType.tiff)] as [(String, UTType?)])
    func aMultiPageTIFFFileBecomesOneDocumentWithAPagePerFrame(fileName: String, contentType: UTType?) async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let saves = SaveCounter(container)
        let tiff = TestImage.makeTIFF(frames: PDFBuilderTests.faxFrames)

        let outcome = await importer.importFile(data: tiff, fileName: fileName, contentType: contentType, source: .file)

        let document = try #require(try Self.documents(in: container).first)
        #expect(try Self.documents(in: container).count == 1)
        #expect(outcome == .imported(instanceID: document.instanceID))
        #expect(saves.count == 1)
        #expect(document.source == .image)
        #expect(document.title == "Fax")
        #expect(document.pageCount == 3)
        #expect(document.contentHash == ContentHash.sha256(tiff), "the hash of the TIFF as received")
        let pdf = try #require(document.file?.pdfData)
        #expect(TestPDFReader.pageSizes(pdf) == PDFBuilderTests.faxPageSizes)

        let again = await importer.importFile(data: tiff, fileName: fileName, contentType: contentType, source: .file)

        #expect(again == .duplicate(of: document.instanceID, title: "Fax", isTrashed: false))
        #expect(try Self.documents(in: container).count == 1)
    }

    /// A TIFF picked in Photos together with a photo: its frames follow the photo (pklnx/dokumentum-legacy#90).
    @Test func aTIFFAmongPhotosGivesAPagePerFrame() async throws {
        let container = try TestSupport.makeContainer()
        let photos = [TestImage.make(width: 640, height: 480), TestImage.makeTIFF(frames: PDFBuilderTests.faxFrames)]

        let result = try await Self.importer(container).importImages(
            photos, fileName: "", title: "Foto", source: .image)

        let document = try #require(try Self.documents(in: container).first)
        #expect(result == ImageImportResult(outcome: .imported(instanceID: document.instanceID), leftOut: 0))
        #expect(document.pageCount == 4)
        #expect(document.contentHash == ContentHash.sha256(photos.reduce(Data(), +)))
        let pdf = try #require(document.file?.pdfData)
        #expect(TestPDFReader.pageSizes(pdf) == [CGSize(width: 595, height: 446)] + PDFBuilderTests.faxPageSizes)
    }

    /// A HEIC photo, the iPhone's format, where ImageIO can encode one to test with (not on every system).
    @Test(.enabled(if: TestImage.canEncodeHEIC, "ImageIO cannot encode HEIC here"))
    func aHEICPhotoBecomesAPortraitPage() async throws {
        let container = try TestSupport.makeContainer()
        let photo = TestImage.make(width: 900, height: 1200, type: .heic, exifOrientation: 6)

        let result = try await Self.importer(container).importImages(
            [photo], fileName: "", title: "HEIC", source: .image)

        let document = try #require(try Self.documents(in: container).first)
        #expect(result.outcome == .imported(instanceID: document.instanceID))
        #expect(document.contentHash == ContentHash.sha256(photo))
        let pdf = try #require(document.file?.pdfData)
        #expect(TestPDFReader.pageSizes(pdf) == [CGSize(width: 595, height: 793)])
    }
}

/// The PDF of an image import is built into a file and stored from it (pklnx/dokumentum-legacy#451): the bytes handed to the store are the
/// file's, mapped; the build folder goes on every end; a build that cannot be written stores nothing.
extension DocumentImporterImageTests {
    /// The two image paths.
    enum Path: String, CaseIterable, CustomTestStringConvertible {
        case images, editedImages
        var testDescription: String { rawValue }

        func run(_ importer: DocumentImporter, _ photos: [Data]) async -> ImageImportResult {
            switch self {
            case .images: await importer.importImages(photos, fileName: "", title: "Foto", source: .image)
            case .editedImages:
                await importer.importEditedImages(photos.map { EditedImage(data: $0) }, title: "Foto", source: .image)
            }
        }
    }

    enum Store: String, CaseIterable, CustomTestStringConvertible {
        case inMemory, onDisk
        var testDescription: String { rawValue }

        func make() throws -> ModelContainer {
            switch self {
            case .inMemory: try TestSupport.makeContainer()
            case .onDisk: try TestSupport.makeContainerOnDisk()
            }
        }
    }

    /// An importer with test seams over a build root of its own.
    static func importer(
        _ container: ModelContainer, buildRoot: URL, seams: DocumentImporter.Seams
    ) -> DocumentImporter {
        DocumentImporter(
            container: container, deviceID: DocumentImporterTests.deviceID, now: { DocumentImporterTests.importTime },
            buildRoot: buildRoot, seams: seams)
    }

    /// Plan test 3, the test of the second Done-when item: the `Data` handed to the store is backed by the build file
    /// (mapped, no copy of the PDF in memory) and as long as the stored `fileSize`; the stored bytes are the same and
    /// pass the structural check; the build root is empty afterwards. The in-memory store gets small photos (N7 of
    /// the plan review: an in-memory store copies a lot). The helper is checked here too. Counter-proofs:
    /// `Data(contentsOf:)` without `.alwaysMapped`; the PDF built by a Quartz context into `NSMutableData` and handed
    /// to the commit as it is.
    @Test(arguments: Path.allCases, Store.allCases)
    func theStoredPDFComesFromTheBuildFileNotFromMemory(_ path: Path, _ store: Store) async throws {
        let container = try store.make()
        let root = try TestSupport.makeBuildRoot()
        let handed = Mutex<[Data]>([])
        let importer = Self.importer(
            container, buildRoot: root, seams: .init(commitWillStore: { data in handed.withLock { $0.append(data) } }))
        let size = store == .inMemory ? 64 : 1200
        let photos = (0..<3).map { TestImage.make(width: size, height: size * 3 / 4, shade: 250 - $0) }

        let result = await path.run(importer, photos)

        let document = try #require(try Self.documents(in: container).first)
        #expect(result == ImageImportResult(outcome: .imported(instanceID: document.instanceID)))
        let stored = try #require(document.file?.pdfData)
        let data = try #require(handed.withLock { $0.count == 1 ? $0.first : nil }, "handed to the store once")
        #expect(TestSupport.isFileBacked(data), "the store got the build file, mapped")
        #expect(data.count == document.fileSize)
        #expect(stored == data)
        #expect(PDFStructureCheck.problems(in: stored, pages: 3) == [])
        #expect(TestSupport.entries(in: root) == [], "the build folder is gone")

        // The helper: a mapped file is file-backed; the same bytes read into memory, or new bytes, are not.
        let file = try TestSupport.makeTemporaryDirectory().appending(path: "copy.pdf")
        try stored.write(to: file)
        #expect(TestSupport.isFileBacked(try Data(contentsOf: file, options: .alwaysMapped)))
        #expect(!TestSupport.isFileBacked(try Data(contentsOf: file)))
        #expect(!TestSupport.isFileBacked(Data(count: stored.count)))
    }

    /// How an import ends in plan test 4.
    enum End: String, CaseIterable, CustomTestStringConvertible {
        case imported, duplicateInCommit, notAPDF, saveRefused
        var testDescription: String { rawValue }
    }

    struct SaveRefused: Error {}

    /// Plan test 4: the build folder goes on every end: imported, a duplicate found by the commit's check, a built
    /// file that does not open as a PDF (the writer wrote elsewhere), a store that refuses the save. Each run made its
    /// folder (the opened file is under the root). Counter-proof: no `defer` removal and no removal in
    /// `StagingFolder`'s `deinit`.
    @Test(arguments: Path.allCases, End.allCases)
    func theBuildFolderIsRemovedOnEveryEnd(_ path: Path, _ end: End) async throws {
        let container = try TestSupport.makeContainer()
        let root = try TestSupport.makeBuildRoot()
        let opened = Mutex<[URL]>([])
        var seams = DocumentImporter.Seams()
        seams.openBuildFile = { url in
            opened.withLock { $0.append(url) }
            guard end == .notAPDF else { return try PDFWriter.createFile(url) }
            // The writer writes into a file next to the one that is checked, which stays empty.
            try Data().write(to: url)
            return try PDFWriter.createFile(url.deletingLastPathComponent().appending(path: "elsewhere.pdf"))
        }
        if end == .saveRefused { seams.save = { _ in throw SaveRefused() } }
        let importer = Self.importer(container, buildRoot: root, seams: seams)
        let photos = [TestImage.make(width: 640, height: 480), TestImage.make(width: 480, height: 640)]
        let environment = ProcessingEnvironment(
            defaultsSuite: nil,
            importWillCommit: {
                guard end == .duplicateInCommit else { return }
                let context = ModelContext(container)
                let other = Document(title: "Zuerst", createdAt: DocumentImporterTests.importTime)
                other.contentHash = ContentHash.sha256(concatenating: photos)
                context.insert(other)
                try? context.save()
            })

        let result = await ProcessingEnvironment.$current.withValue(environment) { await path.run(importer, photos) }

        switch end {
        case .imported:
            #expect(try Self.documents(in: container).count == 1)
            guard case .imported = result.outcome else { throw Unexpected(result: result) }
        case .duplicateInCommit:
            guard case .duplicate = result.outcome else { throw Unexpected(result: result) }
        case .notAPDF: #expect(result == ImageImportResult(outcome: .failed(.unreadableImage)))
        case .saveRefused: #expect(result == ImageImportResult(outcome: .failed(.storeFailed)))
        }
        let files = opened.withLock { $0 }
        #expect(
            files.count == 1 && files.allSatisfy { $0.path().hasPrefix(root.path()) }, "a folder was made: \(files)")
        #expect(TestSupport.entries(in: root) == [], "the build folder is gone")
    }

    struct Unexpected: Error {
        let result: ImageImportResult
    }

    /// Plan test 5: a build that cannot be written stores nothing and gives `.storeFailed` ("could not be saved in
    /// the archive"): a build root that is a file, so no folder can be made; and a write of page 2 that fails in the
    /// file itself. For that, the build file's descriptor is replaced by a read-only one of the same file when photo 2
    /// is read for the build (after page 1 is written), so the writer's real `FileHandle.write(contentsOf:)` fails
    /// (`EBADF`); when photo 3 is read, the original descriptor is put back (a later write would succeed). Counter-
    /// proofs: a write error taken as a left-out page fails the second case; `FileHandle.write(_:)`, which raises an
    /// Objective-C exception instead of throwing, ends the test process.
    @Test func aBuildThatCannotBeWrittenStoresNothing() async throws {
        let container = try TestSupport.makeContainer()
        let saves = SaveCounter(container)
        let photos = (0..<3).map { TestImage.make(width: 640, height: 480, shade: 250 - $0) }
        let rootFile = try TestSupport.makeTemporaryDirectory().appending(path: "PDFBuild")
        try Data("x".utf8).write(to: rootFile)

        let noFolder = await Self.importer(container, buildRoot: rootFile, seams: .init())
            .importImages(photos, fileName: "", title: "Foto", source: .image)

        #expect(noFolder == ImageImportResult(outcome: .failed(.storeFailed)))

        let root = try TestSupport.makeBuildRoot()
        let file = Mutex<(url: URL, descriptor: Int32, saved: Int32)?>(nil)
        var seams = DocumentImporter.Seams()
        seams.openBuildFile = { url in
            let handle = try PDFWriter.createFile(url)
            file.withLock { $0 = (url, handle.fileDescriptor, -1) }
            return handle
        }
        let importer = Self.importer(container, buildRoot: root, seams: seams)
        let tracker = ByteTracker()
        let items = photos.enumerated().map { index, data in
            EditedImage(
                bytes: TrackedImageBytes(
                    index: index, data: data, tracker: tracker,
                    onRead: { read in
                        guard read == 1 else { return }  // the build's read, not the hash's
                        file.withLock { file in
                            guard var opened = file else { return }
                            if index == 1 {
                                opened.saved = dup(opened.descriptor)
                                let readOnly = open(opened.url.path(percentEncoded: false), O_RDONLY)
                                dup2(readOnly, opened.descriptor)
                                close(readOnly)
                            } else if index == 2, opened.saved >= 0 {
                                dup2(opened.saved, opened.descriptor)
                                close(opened.saved)
                                opened.saved = -1
                            }
                            file = opened
                        }
                    }))
        }

        let failedWrite = await importer.importEditedImages(items, title: "Foto", source: .image)

        #expect(failedWrite == ImageImportResult(outcome: .failed(.storeFailed)))
        #expect(tracker.reads(of: 2) == 1, "the build stopped at page 2")
        let saved = file.withLock { $0?.saved ?? -1 }
        if saved >= 0 { close(saved) }
        #expect(file.withLock { $0 != nil }, "the build file was opened")
        #expect(saves.count == 0)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<Document>()) == 0)
        #expect(TestSupport.entries(in: root) == [], "the build folder is gone")
    }
}
