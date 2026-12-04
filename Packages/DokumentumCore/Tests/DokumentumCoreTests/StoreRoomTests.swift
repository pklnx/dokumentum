import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import DokumentumCore

// #61, part 1: the room check before every save that writes an external file (`StoreRoom`). These tests pin the
// rule and the registry (T3), the import's commit (T1, T1r, T2, T4) and the hand-off's rule (T13). Every store is on
// disk (`ProcessingStore`): a store in memory is not checked. The free space comes from the importer's seams, never
// from the disk; the thumbnail is a fixed blob (`StoreRoomFixtures.thumbnail`), so its bytes are known.

/// The free space a test gives, as a function of the PDF the import stores: the PDF's bytes are known for a PDF
/// import and read from the import's build file for an image import (the file the commit maps), so a line can be put
/// at an exact byte.
final class RoomScript: Sendable {
    private let state = Mutex<[URL]>([])
    private let buildRoot: URL
    private let pdfSize: Int?
    private let free: @Sendable (_ size: Int64) -> TextLayer.Free?

    /// - Parameters:
    ///   - pdfSize: the PDF's bytes; `nil` reads the one build file under `buildRoot`.
    ///   - free: the figures, given the PDF's bytes.
    init(buildRoot: URL, pdfSize: Int?, free: @escaping @Sendable (Int64) -> TextLayer.Free?) {
        self.buildRoot = buildRoot
        self.pdfSize = pdfSize
        self.free = free
    }

    /// The folders the reader was asked for, in order.
    var asked: [URL] { state.withLock { $0 } }

    var reader: StoreRoom.Reader {
        { url in
            self.state.withLock { $0.append(url) }
            return self.free(Int64(self.pdfSize ?? Self.buildFileSize(in: self.buildRoot)))
        }
    }

    /// The size of `<root>/<one folder>/document.pdf`; 0 when there is none.
    static func buildFileSize(in root: URL) -> Int {
        for name in TestSupport.entries(in: root) {
            let file = root.appending(path: name).appending(path: "document.pdf")
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize { return size }
        }
        return 0
    }
}

enum StoreRoomFixtures {
    /// The thumbnail every importer of these tests renders: a fixed blob, so its bytes count exactly.
    static let thumbnail = Data(repeating: 7, count: 3_000)
    static let margin = TextLayer.roomMargin

    /// Both figures the same.
    static func free(_ bytes: Int64) -> TextLayer.Free { TextLayer.Free(important: bytes, plain: bytes) }

    static func importer(
        _ store: ProcessingStore, buildRoot: URL, seams: DocumentImporter.Seams
    ) -> DocumentImporter {
        DocumentImporter(
            container: store.container, deviceID: deviceA, now: TestClock().function,
            makeThumbnail: { _ in thumbnail }, buildRoot: buildRoot, seams: seams)
    }

    static func storeURL(_ store: ProcessingStore) throws -> URL {
        try #require(StoreRoom.storeURL(of: store.container))
    }

    static func documentCount(_ store: ProcessingStore) throws -> Int {
        try ModelContext(store.container).fetchCount(FetchDescriptor<Document>())
    }

    /// The import kinds of T1: a PDF, images, edited images.
    enum Kind: String, CaseIterable, CustomTestStringConvertible {
        case pdf, images, editedImages
        var testDescription: String { rawValue }

        static let pdfBytes = TestPDF.make(pages: ["Stadtwerke Musterstadt Rechnung", "Seite zwei der Rechnung"])
        static let photos = [
            TestImage.make(width: 640, height: 480, shade: 251), TestImage.make(width: 480, height: 640),
        ]

        /// The PDF's bytes when known before the import (a PDF import); `nil` for an image import (its build file).
        var pdfSize: Int? { self == .pdf ? Self.pdfBytes.count : nil }

        func run(_ importer: DocumentImporter) async -> ImportOutcome {
            switch self {
            case .pdf:
                await importer.importFile(
                    data: Self.pdfBytes, fileName: "Rechnung.pdf", contentType: nil, source: .file)
            case .images:
                await importer.importImages(Self.photos, fileName: "", title: "Foto", source: .image).outcome
            case .editedImages:
                await importer.importEditedImages(
                    Self.photos.map { EditedImage(data: $0) }, title: "Foto", source: .image
                ).outcome
            }
        }
    }
}

struct StoreRoomTests {
    typealias F = StoreRoomFixtures

    // MARK: - T3: the rule and the registry

    /// T3 (#61): the rule and the registry, on store URLs of their own (no store is opened):
    /// - two reservations of `b` on one store with free = 2b + margin − 1 (the second's line minus one): the second is
    ///   refused while the first is held and granted after its release;
    /// - another store's reservation does not count;
    /// - a free space that cannot be read grants;
    /// - (Q1) plain = bytes − 1 with important = bytes + margin + 1 MiB is refused; plain = bytes is granted;
    /// - `volumeFree(url)?.combined == volumeCapacity(url)` on a temporary folder. *On this Mac both figures may be
    ///   equal; then the case pins only the derivation.*
    ///
    /// *Counter-proofs:* not subtracting reservations grants the second; keying globally refuses the other store's;
    /// refusing on `nil` fails the `nil` case; dropping the plain condition grants the Q1 case; `volumeCapacity`
    /// reading `plain` only fails the derived figure where the figures differ.
    @Test func theRuleCountsReservationsPerStoreAndBothFigures() throws {
        let folder = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = folder.appending(path: "One.store")
        let other = folder.appending(path: "Other.store")
        let bytes: Int64 = 1 << 20
        let line = F.free(2 * bytes + F.margin - 1)

        let first = try #require(StoreRoom.reserve(store: one, bytes: bytes) { line }, "the first fits")
        #expect(StoreRoom.reserved(one) == bytes)
        #expect(StoreRoom.reserve(store: one, bytes: bytes) { line } == nil, "the second is refused while held")
        let otherStore = try #require(
            StoreRoom.reserve(store: other, bytes: bytes) { F.free(bytes + F.margin) }, "another store's do not count")
        otherStore.release()
        first.release()
        #expect(StoreRoom.reserved(one) == 0)
        let second = try #require(StoreRoom.reserve(store: one, bytes: bytes) { line }, "granted after the release")
        second.release()
        second.release()
        #expect(StoreRoom.reserved(one) == 0, "a release counts once")

        let unread = try #require(StoreRoom.reserve(store: one, bytes: bytes) { nil }, "an unreadable figure grants")
        unread.release()

        let important = bytes + F.margin + (1 << 20)
        #expect(
            !StoreRoom.fits(bytes: bytes, free: TextLayer.Free(important: important, plain: bytes - 1), reserved: 0))
        #expect(StoreRoom.fits(bytes: bytes, free: TextLayer.Free(important: important, plain: bytes), reserved: 0))
        #expect(StoreRoom.fits(bytes: bytes, free: TextLayer.Free(important: important, plain: nil), reserved: 0))

        let free = try #require(TextLayer.volumeFree(folder))
        #expect(free.combined == TextLayer.volumeCapacity(folder))
        #expect(free.combined == max(free.important ?? 0, free.plain ?? 0))
    }

    // MARK: - T1, T1r: the commit's check

    /// T1 (#61): a PDF, images and edited images on a store on disk, the seam one byte below the commit's need (the
    /// PDF + the thumbnail + the margin): `.failed(.noRoom)`, the save seam counts 0, no document, no hand-off (no
    /// `incoming-` and no final name), no registered name, the build root empty. At the need the import is
    /// `.imported`. The commit read the store file's folder. *Counter-proofs:* without the check the import saves;
    /// `<=` for `<` refuses the at-line case; a need without the thumbnail imports below the line; reading the build
    /// root fails the folder assertion.
    @Test(arguments: StoreRoomFixtures.Kind.allCases, [false, true])
    func anImportWithoutRoomIsRefused(_ kind: StoreRoomFixtures.Kind, atTheLine: Bool) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let handOff = try #require(ProcessingHandOff(container: store.container))
        let buildRoot = try TestSupport.makeBuildRoot()
        let thumbnail = Int64(F.thumbnail.count)
        let script = RoomScript(buildRoot: buildRoot, pdfSize: kind.pdfSize) { size in
            F.free(size + thumbnail + F.margin - (atTheLine ? 0 : 1))
        }
        let saves = Mutex(0)
        var seams = DocumentImporter.Seams()
        seams.free = script.reader
        seams.save = { context in
            saves.withLock { $0 += 1 }
            try context.save()
        }

        let outcome = await kind.run(F.importer(store, buildRoot: buildRoot, seams: seams))

        let storeFolder = StoreRoom.folder(of: try F.storeURL(store))
        #expect(script.asked.contains(storeFolder), "the commit read the store file's folder: \(script.asked)")
        #expect(!script.asked.contains(buildRoot))
        if atTheLine {
            guard case .imported = outcome else {
                Issue.record("\(outcome)")
                return
            }
            #expect(saves.withLock { $0 } == 1)
            #expect(try F.documentCount(store) == 1)
        } else {
            #expect(outcome == .failed(.noRoom))
            #expect(saves.withLock { $0 } == 0, "nothing was saved")
            #expect(try F.documentCount(store) == 0)
            #expect(TestSupport.entries(in: handOff.folder) == [], "no hand-off")
        }
        #expect(ProcessingHandOff.inFlight.names(in: handOff.folder).isEmpty, "no name stays registered")
        #expect(TestSupport.entries(in: buildRoot) == [], "the build folder went")
        #expect(StoreRoom.reserved(try F.storeURL(store)) == 0)
    }

    /// T1r (#61, B1): the test holds a reservation of R bytes on the same store. With free = need + R − 1 the import
    /// is `.failed(.noRoom)`; with need + R it is `.imported`. *Counter-proof:* a commit that checks the free space
    /// without subtracting reservations imports in the first case.
    @Test(arguments: [false, true])
    func anImportCountsAnotherReservation(atTheLine: Bool) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let storeURL = try F.storeURL(store)
        let held: Int64 = 5 << 20
        let other = try #require(StoreRoom.reserve(store: storeURL, bytes: held) { nil })
        defer { other.release() }
        let need = Int64(F.Kind.pdfBytes.count) + Int64(F.thumbnail.count) + F.margin
        var seams = DocumentImporter.Seams()
        seams.free = { _ in F.free(need + held - (atTheLine ? 0 : 1)) }

        let outcome = await F.Kind.pdf.run(F.importer(store, buildRoot: try TestSupport.makeBuildRoot(), seams: seams))

        if atTheLine {
            guard case .imported = outcome else {
                Issue.record("\(outcome)")
                return
            }
        } else {
            #expect(outcome == .failed(.noRoom))
            #expect(try F.documentCount(store) == 0)
        }
        #expect(StoreRoom.reserved(storeURL) == held, "only the test's own reservation is left")
    }

    // MARK: - T2

    /// T2 (#61): the seam gives 0 bytes, and the same bytes are already in the store when the commit runs (inserted in
    /// the `importWillCommit` hook, so the first duplicate check passed and the commit's own finds it): the result is
    /// `.duplicate`, not `.noRoom`. *Counter-proof:* the room check before the commit's duplicate check gives
    /// `.noRoom`.
    @Test func aDuplicateNeedsNoRoom() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        var seams = DocumentImporter.Seams()
        seams.free = { _ in F.free(0) }
        let hash = ContentHash.sha256(F.Kind.pdfBytes)
        let environment = ProcessingEnvironment(
            defaultsSuite: nil,
            importWillCommit: {
                let context = ModelContext(store.container)
                let other = Document(title: "Zuerst", createdAt: processingStart)
                other.contentHash = hash
                other.processingStateRaw = "done"
                context.insert(other)
                try context.save()
            })
        let importer = F.importer(store, buildRoot: try TestSupport.makeBuildRoot(), seams: seams)

        let outcome = await ProcessingEnvironment.$current.withValue(environment) { await F.Kind.pdf.run(importer) }

        guard case .duplicate = outcome else {
            Issue.record("\(outcome)")
            return
        }
    }

    // MARK: - T4

    /// T4 (#61): the importer's `save` seam sees `StoreRoom.reserved(store)` equal to the PDF's and the thumbnail's
    /// bytes; after the import it is 0, also after a save that throws. *Counter-proofs:* releasing before the save
    /// gives 0 in the seam; no release on the throw path leaves the bytes reserved.
    @Test(arguments: [false, true])
    func theCommitHoldsItsReservationThroughTheSave(saveThrows: Bool) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let storeURL = try F.storeURL(store)
        let inSave = Mutex<Int64?>(nil)
        var seams = DocumentImporter.Seams()
        seams.free = { _ in F.free(1 << 40) }
        seams.save = { context in
            inSave.withLock { $0 = StoreRoom.reserved(storeURL) }
            if saveThrows { throw ProcessingHandOffTests.SaveRefused() }
            try context.save()
        }

        let outcome = await F.Kind.pdf.run(F.importer(store, buildRoot: try TestSupport.makeBuildRoot(), seams: seams))

        #expect(inSave.withLock { $0 } == Int64(F.Kind.pdfBytes.count + F.thumbnail.count), "held through the save")
        #expect(StoreRoom.reserved(storeURL) == 0, "released after the save")
        if saveThrows { #expect(outcome == .failed(.storeFailed)) }
    }

    // MARK: - T13: the hand-off

    /// Where T13's hand-off is made.
    enum HandOffCase: String, CaseIterable, CustomTestStringConvertible {
        /// The PDF import's `incoming-` write, before the commit reserves: 2 × size + T.
        case pdf
        /// The image import's copy fallback (the link fails), inside the commit's reservation: its own size beyond the
        /// store's reservations, the commit's own included.
        case copy
        var testDescription: String { rawValue }
    }

    /// The line of T13's case.
    enum Line: String, CaseIterable, CustomTestStringConvertible {
        /// Combined 2 × size + T + margin − 1.
        case below
        /// Combined 2 × size + T + margin.
        case at
        /// Plain 2 × size + T − 1, combined large.
        case plainBelow
        /// A held reservation of R, combined 2 × size + T + margin + R − 1.
        case reservedBelow
        /// The same, + R.
        case reservedAt
        var testDescription: String { rawValue }

        var made: Bool { self == .at || self == .reservedAt }
    }

    struct LinkFailed: Error {}

    /// T13 (#61, N1 and N4; extends #60's test 11): a hand-off that takes room is made only when it leaves the commit's
    /// save its room, both figures and the store's reservations counted. The PDF import's `incoming-` write needs 2 ×
    /// size + T; the image import's copy fallback, inside the commit's reservation of size + T, its own size beyond the
    /// reservations held; both give the line combined ≥ 2 × size + T + margin and plain ≥ 2 × size + T. Below the line,
    /// below it on the plain figure alone, or below it with another reservation held, the import is `.imported`
    /// without a hand-off (the write seam counts 0 for a PDF; no copy for images); at the line it is made.
    /// *Counter-proofs:* `writeIncoming` without the thumbnail makes `pdf`/`below`; without the plain condition the
    /// `plainBelow` cases make one; without subtracting reservations the `reservedBelow` cases make one; the copy asking
    /// 2 × size + T beyond `reserved(store)` (its commit's reservation counted twice) fails the copy's `at` and
    /// `reservedAt`.
    @Test(arguments: HandOffCase.allCases, Line.allCases)
    func theHandOffCountsTheThumbnailBothFiguresAndReservations(_ handOffCase: HandOffCase, _ line: Line) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let storeURL = try F.storeURL(store)
        let handOff = try #require(ProcessingHandOff(container: store.container))
        let buildRoot = try TestSupport.makeBuildRoot()
        let thumbnail = Int64(F.thumbnail.count)
        let held: Int64 = 3 << 20
        var other: StoreRoom.Reservation?
        if line == .reservedBelow || line == .reservedAt {
            other = try #require(StoreRoom.reserve(store: storeURL, bytes: held) { nil })
        }
        defer { other?.release() }
        let kind: F.Kind = handOffCase == .pdf ? .pdf : .images
        let script = RoomScript(buildRoot: buildRoot, pdfSize: kind.pdfSize) { size in
            let full = 2 * size + thumbnail
            switch line {
            case .below: return F.free(full + F.margin - 1)
            case .at: return F.free(full + F.margin)
            case .plainBelow: return TextLayer.Free(important: 1 << 40, plain: full - 1)
            case .reservedBelow: return F.free(full + F.margin + held - 1)
            case .reservedAt: return F.free(full + F.margin + held)
            }
        }
        let writes = Mutex(0)
        var seams = DocumentImporter.Seams()
        seams.free = script.reader
        seams.writeHandOff = { data, url in
            writes.withLock { $0 += 1 }
            try ProcessingHandOff.newFileWriter(data, url)
        }
        if handOffCase == .copy { seams.linkHandOff = { _, _ in throw LinkFailed() } }

        let outcome = await kind.run(F.importer(store, buildRoot: buildRoot, seams: seams))

        guard case .imported = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(
            TestSupport.entries(in: handOff.folder).count == (line.made ? 1 : 0),
            "\(TestSupport.entries(in: handOff.folder))")
        if handOffCase == .pdf { #expect(writes.withLock { $0 } == (line.made ? 1 : 0)) }
        #expect(script.asked.contains(handOff.folder), "the hand-off read its folder")
        #expect(ProcessingHandOff.inFlight.names(in: handOff.folder).isEmpty)
        #expect(StoreRoom.reserved(storeURL) == (other == nil ? 0 : held))
    }

    /// T13r (first review of #69, NB1, the reviewer's probe P2): the hand-off reads the reservations before the free
    /// space. Another save holds R on the store; the hand-off's read of its folder gives combined = plain = 2 × size +
    /// T + margin + R − 1 (the figure before that save wrote) and that save releases R inside the read. The PDF import's
    /// `incoming-` write must not be made: R's bytes are counted in the reservations read first. The commit then still
    /// fits (size + T beside nothing reserved) and the import is `.imported` without a hand-off.
    /// *Counter-proof:* reading the free space before the reservations (the head before this fix) reads R as gone and
    /// makes the hand-off (a hand-off in the folder, one write).
    @Test func theHandOffReadsTheReservationsBeforeTheFreeSpace() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let storeURL = try F.storeURL(store)
        let handOff = try #require(ProcessingHandOff(container: store.container))
        let buildRoot = try TestSupport.makeBuildRoot()
        let held: Int64 = 3 << 20
        let other = try #require(StoreRoom.reserve(store: storeURL, bytes: held) { nil })
        defer { other.release() }
        let line = 2 * Int64(F.Kind.pdfBytes.count) + Int64(F.thumbnail.count) + F.margin + held - 1
        let handOffFolder = handOff.folder.standardizedFileURL
        let releasedInRead = Mutex(false)
        var seams = DocumentImporter.Seams()
        seams.free = { url in
            // Only the hand-off's read releases R: the commit's read runs under `StoreRoom`'s lock.
            if url.standardizedFileURL == handOffFolder {
                other.release()
                releasedInRead.withLock { $0 = true }
            }
            return F.free(line)
        }
        let writes = Mutex(0)
        seams.writeHandOff = { data, url in
            writes.withLock { $0 += 1 }
            try ProcessingHandOff.newFileWriter(data, url)
        }

        let outcome = await F.Kind.pdf.run(F.importer(store, buildRoot: buildRoot, seams: seams))

        guard case .imported = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(releasedInRead.withLock { $0 }, "R was released inside the hand-off's read")
        #expect(writes.withLock { $0 } == 0, "no incoming- write")
        #expect(TestSupport.entries(in: handOff.folder).isEmpty, "\(TestSupport.entries(in: handOff.folder))")
        #expect(ProcessingHandOff.inFlight.names(in: handOff.folder).isEmpty)
        #expect(StoreRoom.reserved(storeURL) == 0)
    }
}
