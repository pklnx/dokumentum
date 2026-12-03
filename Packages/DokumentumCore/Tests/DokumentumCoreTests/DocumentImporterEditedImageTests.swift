import CoreGraphics
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Edited photos become one document (pklnx/dokumentum-legacy#5, step 4, plan tests 7 and 8): pages in order with their edits, and
/// the duplicate hash of today's photo import (the coordinator's decision on pklnx/dokumentum-legacy#5: the original bytes of the
/// images that keep a page, each image once; the edits do not enter it). Every image is rendered in the test.
struct DocumentImporterEditedImageTests {
    static func importer(_ container: ModelContainer) throws -> DocumentImporter {
        try DocumentImporterTests.importer(container)
    }

    static func documents(in container: ModelContainer) throws -> [Document] {
        try DocumentImporterTests.documents(in: container)
    }

    static let otherCorners = PageQuad(
        topLeft: CGPoint(x: 0.12, y: 0.10), topRight: CGPoint(x: 0.86, y: 0.12),
        bottomRight: CGPoint(x: 0.88, y: 0.88), bottomLeft: CGPoint(x: 0.10, y: 0.86))

    /// Test 7: three photographed pages, the middle one removed by the caller, the first cropped and turned
    /// once; an item that is no image is left out and counted.
    @Test func editedPhotosBecomeOneDocumentWithTheirEdits() async throws {
        let container = try TestSupport.makeContainer()
        let first = TestPage.photographed(corners: TestPage.tiltedCorners)
        let removed = TestPage.photographed(corners: Self.otherCorners)
        let third = TestPage.photographed(corners: Self.otherCorners, tinted: true)
        let junk = Data("kein Bild".utf8)
        let items = [
            EditedImage(
                data: first, edit: PageEdit(corners: TestPage.tiltedCorners, quarterTurns: 1, filter: .enhanced)),
            EditedImage(data: removed, pages: []),
            EditedImage(data: junk),
            EditedImage(data: third, edit: PageEdit(corners: Self.otherCorners, filter: .grayscale)),
        ]

        let result = try await Self.importer(container).importEditedImages(
            items, title: "Photo 11.11.2026, 9:00", source: .image)

        let document = try #require(try Self.documents(in: container).first)
        #expect(try Self.documents(in: container).count == 1)
        #expect(result == ImageImportResult(outcome: .imported(instanceID: document.instanceID), leftOut: 1))
        #expect(document.source == .image)
        #expect(document.title == "Photo 11.11.2026, 9:00")
        #expect(document.originalFileName == "")
        #expect(document.pageCount == 2)
        #expect(document.processingState == .pending)
        #expect(document.contentHash == ContentHash.sha256(concatenating: [first, junk, third]))
        let pdf = try #require(document.file?.pdfData)
        let sizes = TestPDFReader.pageSizes(pdf)
        try #require(sizes.count == 2)
        #expect(sizes[0].width > sizes[0].height, "page 1 is landscape after one turn: \(sizes[0])")
        #expect(sizes[1].height > sizes[1].width, "page 2 is portrait: \(sizes[1])")
        let marker = try #require(TestPDFReader.color(pdf, page: 0, atFraction: CGPoint(x: 0.91, y: 0.13)))
        #expect(PageCleanupTests.isDark(marker, 60), "page 1's marker at the top right: \(marker)")
        let corner = try #require(TestPDFReader.color(pdf, page: 1, atFraction: CGPoint(x: 0.02, y: 0.98)))
        #expect(min(corner.0, corner.1, corner.2) >= 150, "page 2 cropped, no desk: \(corner)")
        let band = try #require(TestPDFReader.color(pdf, page: 1, atFraction: TestPixels.center(TestPage.redBand)))
        #expect(abs(band.0 - band.1) <= 3 && abs(band.1 - band.2) <= 3, "page 2 grey: \(band)")
    }

    /// The source passed is the document's.
    @Test func theSourceIsThePassedOne() async throws {
        let container = try TestSupport.makeContainer()

        _ = try await Self.importer(container).importEditedImages(
            [EditedImage(data: TestImage.make(width: 400, height: 300))], title: "Scan", source: .scan)

        #expect(try Self.documents(in: container).first?.source == .scan)
    }

    /// Test 8 (today's rule): identity edits and other edits of the same photos are duplicates of
    /// `importImages` of them.
    @Test func theSamePhotosAreADuplicateWhateverTheEdits() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let photos = [TestPage.photographed(corners: TestPage.tiltedCorners), TestImage.make(width: 640, height: 480)]
        let plain = await importer.importImages(photos, fileName: "", title: "Photo", source: .image)
        guard case .imported(let id) = plain.outcome else {
            Issue.record("not imported: \(plain)")
            return
        }
        let duplicate = ImageImportResult(outcome: .duplicate(of: id, title: "Photo", isTrashed: false))

        let identity = await importer.importEditedImages(
            photos.map { EditedImage(data: $0) }, title: "x", source: .image)
        let edited = await importer.importEditedImages(
            [
                EditedImage(data: photos[0], edit: PageEdit(corners: TestPage.tiltedCorners, filter: .enhanced)),
                EditedImage(data: photos[1], edit: PageEdit(quarterTurns: 3, filter: .blackAndWhite)),
            ], title: "x", source: .image)

        #expect(identity == duplicate)
        #expect(edited == duplicate)
        #expect(try Self.documents(in: container).count == 1)
    }

    /// The first check, before the PDF is built with the edits, finds the duplicate: it never reaches the commit
    /// step. The import that goes through first is the control that the counter counts.
    @Test func aDuplicateIsFoundBeforeThePDFIsBuilt() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let commits = CommitCounter()
        let photos = [EditedImage(data: TestImage.make(width: 400, height: 300))]
        let first = await commits.run { await importer.importEditedImages(photos, title: "Eins", source: .image) }
        guard case .imported(let id) = first.outcome else {
            Issue.record("not imported: \(first)")
            return
        }
        #expect(commits.count == 1, "an import that goes through reaches the commit step")

        let again = await commits.run { await importer.importEditedImages(photos, title: "Zwei", source: .image) }

        #expect(again == ImageImportResult(outcome: .duplicate(of: id, title: "Eins", isTrashed: false)))
        #expect(commits.count == 1, "the duplicate was found before the commit step")
    }

    /// Test 8: a removed photo's bytes leave the hash, so the rest is a new document.
    @Test func aRemovedPhotoLeavesTheHash() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let photos = [TestImage.make(width: 400, height: 300), TestImage.make(width: 640, height: 480)]
        _ = await importer.importImages(photos, fileName: "", title: "Photo", source: .image)

        let result = await importer.importEditedImages(
            [EditedImage(data: photos[0]), EditedImage(data: photos[1], pages: [])], title: "Photo 2", source: .image)

        guard case .imported = result.outcome else {
            Issue.record("not a new document: \(result)")
            return
        }
        let documents = try Self.documents(in: container)
        #expect(documents.count == 2)
        #expect(documents.contains { $0.contentHash == ContentHash.sha256(photos[0]) && $0.pageCount == 1 })
    }

    /// Findings 1 and 2 of the plan review on pklnx/dokumentum-legacy#5: a multi-page TIFF expanded to a page per frame is hashed
    /// once, so it is a duplicate of `importImages` of the same file, with edits and with a frame removed.
    @Test func aTIFFExpandedToFramesIsHashedOnce() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let tiff = TestImage.makeTIFF(frames: PDFBuilderTests.faxFrames)
        let plain = await importer.importImages([tiff], fileName: "", title: "Fax", source: .image)
        guard case .imported(let id) = plain.outcome else {
            Issue.record("not imported: \(plain)")
            return
        }
        #expect(try Self.documents(in: container).first?.pageCount == 3, "the fixture has three frames")

        let allFrames = await importer.importEditedImages(
            [
                EditedImage(
                    data: tiff,
                    pages: [
                        EditedPage(frame: 0, edit: PageEdit(quarterTurns: 1)), EditedPage(frame: 1),
                        EditedPage(frame: 2, edit: PageEdit(filter: .grayscale)),
                    ])
            ], title: "x", source: .image)
        let twoFrames = await importer.importEditedImages(
            [EditedImage(data: tiff, pages: [EditedPage(frame: 0), EditedPage(frame: 2)])], title: "x", source: .image)

        let duplicate = ImageImportResult(outcome: .duplicate(of: id, title: "Fax", isTrashed: false))
        #expect(allFrames == duplicate)
        #expect(twoFrames == duplicate)
        #expect(try Self.documents(in: container).count == 1)
    }

    /// Nothing to import: no image keeps a page, or every kept image is empty.
    @Test func noKeptPageFailsAsEmpty() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)

        let none = await importer.importEditedImages(
            [EditedImage(data: TestImage.make(width: 40, height: 30), pages: [])], title: "x", source: .image)
        let empty = await importer.importEditedImages([EditedImage(data: Data())], title: "x", source: .image)
        let unreadable = await importer.importEditedImages(
            [EditedImage(data: Data("kein Bild".utf8))], title: "x", source: .image)

        #expect(none == ImageImportResult(outcome: .failed(.empty)))
        #expect(empty == ImageImportResult(outcome: .failed(.empty)))
        #expect(unreadable == ImageImportResult(outcome: .failed(.unreadableImage)))
        #expect(try Self.documents(in: container).isEmpty)
    }

    // MARK: One photo at a time (pklnx/dokumentum-legacy#73, item 2)

    /// A read that fails.
    struct Unreadable: Error {}

    /// Plan test 3: Save reads one photo at a time, once for the hash and once for the build, and the hash is the one
    /// over the joined bytes. `released(i)` comes before the next read, in both passes.
    @Test func saveReadsOnePhotoAtATime() async throws {
        let container = try TestSupport.makeContainer()
        let tracker = ByteTracker()
        let photos = (0..<4).map { TestImage.make(width: 400 + 40 * $0, height: 300, shade: 250 - $0) }
        let items = photos.enumerated().map { index, data in
            EditedImage(bytes: TrackedImageBytes(index: index, data: data, tracker: tracker))
        }

        let result = try await Self.importer(container).importEditedImages(items, title: "Photo", source: .image)

        let document = try #require(try Self.documents(in: container).first)
        #expect(result == ImageImportResult(outcome: .imported(instanceID: document.instanceID)))
        #expect(document.pageCount == 4)
        #expect(document.contentHash == ContentHash.sha256(concatenating: photos))
        #expect(tracker.mostLive == 1, "photos alive at once: \(tracker.log)")
        #expect((0..<4).allSatisfy { tracker.reads(of: $0) == 2 }, "read once to hash, once to build: \(tracker.log)")
        let pass: [ByteTracker.Event] = (0..<4).flatMap { [.read($0), .released($0)] }
        #expect(tracker.log == pass + pass)
        #expect(tracker.live == 0)
    }

    /// Plan test 5: a photo that cannot be read for the hash fails the whole import with an existing failure, and
    /// nothing is stored; one that cannot be read only for the build (its second read) is left out and counted, and
    /// the document is stored with the other pages.
    @Test func aPhotoThatCannotBeReadAtSaveFailsTheWholeImport() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let photos = (0..<3).map { TestImage.make(width: 400, height: 300 + 30 * $0) }
        /// Photo 1's read number `read` (0: the hash pass, 1: the build) throws.
        func items(failing read: Int) -> [EditedImage] {
            let tracker = ByteTracker()
            return photos.enumerated().map { index, data in
                EditedImage(
                    bytes: TrackedImageBytes(
                        index: index, data: data, tracker: tracker,
                        onRead: { count in if index == 1, count == read { throw Unreadable() } }))
            }
        }

        let hashPass = await importer.importEditedImages(items(failing: 0), title: "Photo", source: .image)

        #expect(hashPass == ImageImportResult(outcome: .failed(.couldNotRead)))
        #expect(try Self.documents(in: container).isEmpty, "nothing stored")

        let buildPass = await importer.importEditedImages(items(failing: 1), title: "Photo", source: .image)

        let document = try #require(try Self.documents(in: container).first)
        #expect(buildPass == ImageImportResult(outcome: .imported(instanceID: document.instanceID), leftOut: 1))
        #expect(document.pageCount == 2)
        #expect(document.contentHash == ContentHash.sha256(concatenating: photos), "its bytes are in the hash")
    }

    /// Plan test 9: a pick staged as files (a JPEG and a 3-frame TIFF) hashes and pages like `importImages` of the
    /// same bytes, so photos imported before the staging are still duplicates; a second Save of the staged pick is
    /// a duplicate too.
    @Test func aStagedPickIsADuplicateOfTheSamePhotosInMemory() async throws {
        let container = try TestSupport.makeContainer()
        let importer = try Self.importer(container)
        let jpeg = TestPage.photographed(corners: TestPage.tiltedCorners)
        let tiff = TestImage.makeTIFF(frames: PDFBuilderTests.faxFrames)
        let folder = try StagingFolder(root: try TestSupport.makeTemporaryDirectory())
        let staged = [
            EditedImage(bytes: try folder.stage(jpeg, index: 0)),
            EditedImage(
                bytes: try folder.stage(tiff, index: 1),
                pages: [EditedPage(frame: 0), EditedPage(frame: 1), EditedPage(frame: 2)]),
        ]

        let fromFiles = await importer.importEditedImages(staged, title: "Staged", source: .image)
        guard case .imported(let id) = fromFiles.outcome else {
            Issue.record("not imported: \(fromFiles)")
            return
        }
        let document = try #require(try Self.documents(in: container).first)
        #expect(document.contentHash == ContentHash.sha256(concatenating: [jpeg, tiff]))
        let inMemory = try TestSupport.makeContainer()
        let plain = try await Self.importer(inMemory).importImages(
            [jpeg, tiff], fileName: "", title: "x", source: .image)
        let plainDocument = try #require(try Self.documents(in: inMemory).first)
        #expect(plain.outcome == .imported(instanceID: plainDocument.instanceID))
        #expect(document.contentHash == plainDocument.contentHash, "the hash of the photos in memory")
        #expect(document.pageCount == 4 && plainDocument.pageCount == 4)

        let again = await importer.importEditedImages(staged, title: "Again", source: .image)

        #expect(again == ImageImportResult(outcome: .duplicate(of: id, title: "Staged", isTrashed: false)))
        #expect(try Self.documents(in: container).count == 1)
    }
}
