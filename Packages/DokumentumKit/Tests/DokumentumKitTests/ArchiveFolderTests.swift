import DokumentumKit
import Foundation
import Synchronization
import Testing

/// The archive folder format's dates, encoder and reader (pklnx/dokumentum-legacy#17, part 1; plan §1, B3, N6–N8). The exporter's tests in
/// DokumentumCore write real folders; these build folders by hand, so the reader's refusals and its tolerance of
/// references it cannot resolve are pinned on Linux too.
struct ArchiveFolderTests {
    // MARK: Dates

    /// Rounded down (toward the past) to the millisecond, also with a sub-millisecond part of 0.5 ms and more, where
    /// rounding to the nearest would go up.
    @Test func datesAreRoundedDownToTheMillisecond() {
        func string(_ seconds: Double) -> String { ArchiveDate.string(from: Date(timeIntervalSince1970: seconds)) }
        #expect(string(1_700_000_000) == "2023-11-14T22:13:20.000Z")
        #expect(string(1_700_000_000.123) == "2023-11-14T22:13:20.123Z")
        #expect(string(1_700_000_000.0007) == "2023-11-14T22:13:20.000Z")
        #expect(string(1_700_000_000.0005) == "2023-11-14T22:13:20.000Z")
        #expect(string(1_700_000_000.9996) == "2023-11-14T22:13:20.999Z")
        #expect(string(1_700_000_059.9999) == "2023-11-14T22:14:19.999Z")
    }

    /// Before 1970 the millisecond rounds toward the past too.
    @Test func datesBefore1970AreRoundedTowardThePast() {
        func string(_ seconds: Double) -> String { ArchiveDate.string(from: Date(timeIntervalSince1970: seconds)) }
        #expect(string(-0.0003) == "1969-12-31T23:59:59.999Z")
        #expect(string(-86_400.5007) == "1969-12-30T23:59:59.499Z")
        #expect(string(-1_000_000_000) == "1938-04-24T22:13:20.000Z")
        #expect(string(-2_208_988_800) == "1900-01-01T00:00:00.000Z")
    }

    @Test func aDateReadsBackAtItsMillisecond() throws {
        for seconds in [0, 1_700_000_000.1239, -0.0003, -86_400.5007, 951_782_400.5, 4_102_444_799.999] {
            let date = Date(timeIntervalSince1970: seconds)
            let string = ArchiveDate.string(from: date)
            let read = try #require(ArchiveDate.date(from: string), "\(string)")
            #expect(ArchiveDate.milliseconds(read) == ArchiveDate.milliseconds(date), "\(string)")
            #expect(ArchiveDate.string(from: read) == string)
        }
    }

    @Test func yearsOutsideFourDigitsCarryASign() throws {
        let dates = [
            "0000-03-01T00:00:00.000Z", "-0001-12-31T23:59:59.999Z", "+10000-01-01T00:00:00.000Z",
            "9999-12-31T23:59:59.999Z",
        ]
        for string in dates {
            let date = try #require(ArchiveDate.date(from: string), "\(string)")
            #expect(ArchiveDate.string(from: date) == string)
        }
    }

    /// A year whose milliseconds overflow `Int64` is not of this format: the writer's `milliseconds` are an `Int64`
    /// (a date beyond clamps into it), so it names no wider one, and reading a wider string — a crafted or corrupt
    /// file — returns `nil` instead of trapping the reader. `+292278994` is the last year whose first moment fits
    /// `Int64.max`, `-292275055` the first whose last fits `Int64.min`; one year more, or a moment of the two that
    /// does not fit, is refused.
    @Test func yearsBeyondWhatInt64MillisecondsHoldAreRefused() {
        #expect(ArchiveDate.date(from: "+1000000000-01-01T00:00:00.000Z") == nil)
        #expect(ArchiveDate.date(from: "+9223372036854775807-01-01T00:00:00.000Z") == nil)
        #expect(ArchiveDate.date(from: "+292278994-01-01T00:00:00.000Z") != nil)
        #expect(ArchiveDate.date(from: "+292278995-01-01T00:00:00.000Z") == nil)
        #expect(ArchiveDate.date(from: "+292278994-12-31T23:59:59.999Z") == nil)
        #expect(ArchiveDate.date(from: "-292275055-01-01T00:00:00.000Z") == nil)
        #expect(ArchiveDate.date(from: "-292275055-12-31T23:59:59.999Z") != nil)
        #expect(ArchiveDate.date(from: "-292275056-12-31T23:59:59.999Z") == nil)
    }

    @Test func onlyTheWrittenFormReads() {
        for string in [
            "", "2026-11-16", "2026-11-16T13:32:05Z", "2026-11-16T13:32:05.123", "2026-02-30T00:00:00.000Z",
            "2026-11-16 13:32:05.123Z", "2026-13-01T00:00:00.000Z", "2026-11-16T24:00:00.000Z",
            "+026-11-16T00:00:00.000Z",
        ] {
            #expect(ArchiveDate.date(from: string) == nil, "\(string)")
        }
    }

    // MARK: Encoder

    /// Sorted keys, pretty-printed, slashes as they are, and every absent optional as `null`.
    @Test func theEncoderWritesSortedKeysAndNulls() throws {
        let record = Self.document(title: "A/B")
        let data = try ArchiveFormat.encoder().encode(record)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("\"title\" : \"A/B\""))
        #expect(text.contains("\"deletedAt\" : null"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in [
            "deletedAt", "deadlineSetAt", "deadlineDoneAt", "archiveSerialNumber", "correspondent", "documentType",
            "file", "text", "pdfSHA256", "pdfByteCount",
        ] {
            #expect(object[key] is NSNull, "\(key)")
        }
        let keys = text.split(separator: "\n").filter { $0.hasPrefix("  \"") }.map {
            $0.dropFirst(3).prefix { $0 != "\"" }
        }
        #expect(keys == keys.sorted())
        #expect(keys.count == 30)
    }

    // MARK: Reader

    @Test func aWrittenFolderReadsBack() throws {
        let tag = Self.tag(name: "Strom")
        var document = Self.document(title: "Rechnung")
        document.tags = [tag.instanceID]
        let folder = try Self.writeFolder(documents: [("2026-11-16 Rechnung (aaaa)", document)], tags: [tag])
        let read = try ArchiveFolder.read(at: folder)
        #expect(read.manifest.format == "dokumentum-archive")
        #expect(read.manifest.version == "1.0")
        #expect(read.manifest.complete)
        #expect(read.documents.map(\.record) == [document])
        #expect(read.documents.map(\.folderName) == ["2026-11-16 Rechnung (aaaa)"])
        #expect(read.documents.first?.pdf?.lastPathComponent == "document.pdf")
        #expect(read.documents.first?.text == nil)
        #expect(read.tags == [tag])
        #expect(read.unresolved.isEmpty)
    }

    @Test func aDocumentInTheTrashReadsAsTrashed() throws {
        var document = Self.document(title: "Alt")
        document.deletedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = try Self.writeFolder(documents: [], trash: [("x", document)])
        let read = try ArchiveFolder.read(at: folder)
        #expect(read.documents.map(\.isInTrash) == [true])
    }

    @Test func aPartialFolderIsIncomplete() throws {
        let folder = try Self.writeFolder(documents: [], name: "Dokumentum Archive 2026-11-16 1432.partial")
        #expect(throws: ArchiveFolder.ReadError.incomplete) { try ArchiveFolder.read(at: folder) }
    }

    @Test func aFolderWithoutAManifestIsIncomplete() throws {
        let folder = try Self.writeFolder(documents: [], manifest: nil)
        #expect(throws: ArchiveFolder.ReadError.incomplete) { try ArchiveFolder.read(at: folder) }
    }

    @Test func aManifestThatIsNotCompleteIsIncomplete() throws {
        let folder = try Self.writeFolder(documents: [], manifest: #"{"format":"dokumentum-archive","version":"1.0"}"#)
        #expect(throws: ArchiveFolder.ReadError.incomplete) { try ArchiveFolder.read(at: folder) }
        let notTrue = try Self.writeFolder(
            documents: [], manifest: #"{"complete":false,"format":"dokumentum-archive","version":"1.0"}"#)
        #expect(throws: ArchiveFolder.ReadError.incomplete) { try ArchiveFolder.read(at: notTrue) }
    }

    @Test func anotherFormatIsNotAnArchive() throws {
        for manifest in [
            #"{"complete":true,"format":"paperless","version":"1.0"}"#, #"{"complete":true,"version":"1.0"}"#,
            #"{"complete":true,"format":"dokumentum-archive","version":"one"}"#, "not json",
        ] {
            let folder = try Self.writeFolder(documents: [], manifest: manifest)
            #expect(throws: ArchiveFolder.ReadError.notAnArchive, "\(manifest)") { try ArchiveFolder.read(at: folder) }
        }
    }

    @Test func aHigherMajorVersionIsNewer() throws {
        let folder = try Self.writeFolder(
            documents: [], manifest: #"{"complete":true,"format":"dokumentum-archive","version":"2.0"}"#)
        #expect(throws: ArchiveFolder.ReadError.newerVersion("2.0")) { try ArchiveFolder.read(at: folder) }
    }

    /// A later 1.x adds keys; this reader ignores them.
    @Test func aLaterMinorVersionWithUnknownKeysReads() throws {
        let manifest = try Self.manifestJSON(version: "1.7", extra: ["newKey": "value"])
        let folder = try Self.writeFolder(documents: [("d", Self.document(title: "A"))], manifest: manifest)
        let read = try ArchiveFolder.read(at: folder)
        #expect(read.manifest.version == "1.7")
        #expect(read.documents.count == 1)
    }

    @Test func aDocumentThatDoesNotDecodeIsNamed() throws {
        let folder = try Self.writeFolder(documents: [("d", Self.document(title: "A"))])
        try Data("{}".utf8).write(to: folder.appending(path: "documents/d/document.json"))
        #expect(throws: ArchiveFolder.ReadError.unreadable("documents/d/document.json")) {
            try ArchiveFolder.read(at: folder)
        }
    }

    /// References the folder cannot resolve are reported, not refused.
    @Test func unresolvedReferencesAreReported() throws {
        let missing = UUID()
        let missingParent = UUID()
        let missingTarget = UUID()
        var document = Self.document(title: "A")
        document.correspondent = missing
        document.documentType = missing
        document.tags = [missing]
        var orphan = Self.tag(name: "Kind")
        orphan.parent = missingParent
        var tombstone = Self.metadata(name: "Alt")
        tombstone.mergedIntoID = missingTarget
        let folder = try Self.writeFolder(
            documents: [("d", document)], tags: [orphan], correspondents: [tombstone])
        let read = try ArchiveFolder.read(at: folder)
        #expect(
            Set(read.unresolved) == [
                .correspondent(document: document.instanceID, target: missing),
                .documentType(document: document.instanceID, target: missing),
                .tag(document: document.instanceID, target: missing),
                .parent(tag: orphan.instanceID, target: missingParent),
                .mergedInto(kind: .correspondent, tombstone: tombstone.instanceID, targetID: missingTarget),
            ])
        #expect(read.chainEnd(of: tombstone.instanceID) == .missing(lastTombstone: tombstone.instanceID))
    }

    /// The chain rule of `MetadataChains`: a target `id` shared by two records goes to the first live one in keeper
    /// order, and a two-step chain runs through a tombstone no document names.
    @Test func chainsResolveByTheRepairsRule() throws {
        let sharedID = UUID()
        var older = Self.metadata(name: "Neu", createdAt: 100)
        older.id = sharedID
        var younger = Self.metadata(name: "Neu", createdAt: 200)
        younger.id = sharedID
        var first = Self.metadata(name: "Alt", createdAt: 50)
        first.mergedIntoID = sharedID
        let end = Self.metadata(name: "Ende", createdAt: 10)
        var middle = Self.metadata(name: "Mitte", createdAt: 20)
        middle.mergedIntoID = end.id
        var start = Self.metadata(name: "Anfang", createdAt: 30)
        start.mergedIntoID = middle.id
        var loopA = Self.metadata(name: "A", createdAt: 1)
        var loopB = Self.metadata(name: "B", createdAt: 2)
        loopA.mergedIntoID = loopB.id
        loopB.mergedIntoID = loopA.id
        var document = Self.document(title: "D")
        document.correspondent = start.instanceID
        let folder = try Self.writeFolder(
            documents: [("d", document)], correspondents: [younger, older, first, end, middle, start, loopA, loopB])
        let read = try ArchiveFolder.read(at: folder)
        #expect(read.chainEnd(of: first.instanceID) == .live(older.instanceID))
        #expect(read.chainEnd(of: start.instanceID) == .live(end.instanceID))
        #expect(read.chainEnd(of: loopB.instanceID) == .loop(minimum: loopA.instanceID))
        #expect(read.chainEnd(of: end.instanceID) == nil)
        #expect(read.unresolved.isEmpty)
    }

    // MARK: Fixtures

    static func document(title: String) -> ArchiveDocumentRecord {
        // A date the reader gives back is built by `CopyDates` (at or just above the millisecond, pklnx/dokumentum-legacy#339), so the
        // fixture is too: the plain `Date(timeIntervalSince1970: 1_700_000_000.123)` reads back one step higher.
        let date = CopyDates.wholeMilliseconds(Date(timeIntervalSince1970: 1_700_000_000.123))
        return ArchiveDocumentRecord(
            id: UUID(), instanceID: UUID(), title: title, createdAt: date, modifiedAt: date, documentDate: date,
            isInbox: true, pageCount: 1, fileSize: 10, textSourceRaw: "", processingStateRaw: "pending",
            contentHash: "", originalFileName: "", sourceRaw: "file", deletedAt: nil, deadlineDay: "",
            deadlineLabel: "", deadlineSetAt: nil, deadlineDoneAt: nil, deadlineDismissedDay: "", notes: "",
            isFavorite: false, archiveSerialNumber: nil, correspondent: nil, documentType: nil, tags: [], file: nil,
            text: nil, pdfSHA256: nil, pdfByteCount: nil)
    }

    static func tag(name: String) -> ArchiveTagRecord {
        ArchiveTagRecord(
            id: UUID(), instanceID: UUID(), name: name, colorHex: "#3B82F6",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), mergedIntoID: nil, mergedAt: nil, matchModeRaw: "",
            matchPattern: "", parent: nil)
    }

    static func metadata(name: String, createdAt: Double = 1_700_000_000) -> ArchiveMetadataRecord {
        ArchiveMetadataRecord(
            id: UUID(), instanceID: UUID(), name: name, createdAt: Date(timeIntervalSince1970: createdAt),
            mergedIntoID: nil, mergedAt: nil, matchModeRaw: "", matchPattern: "")
    }

    static func manifestJSON(version: String = "1.0", extra: [String: String] = [:]) throws -> String {
        let manifest = ArchiveManifest(
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000), app: .init(version: "26.11.1", build: "7"),
            counts: .init(documents: 0, trash: 0, tags: 0, correspondents: 0, documentTypes: 0, savedViews: 0))
        var object = try #require(
            try JSONSerialization.jsonObject(with: ArchiveFormat.encoder().encode(manifest)) as? [String: Any])
        object["version"] = version
        for (key, value) in extra { object[key] = value }
        return try #require(String(data: JSONSerialization.data(withJSONObject: object), encoding: .utf8))
    }

    /// A folder written by hand; `manifest: nil` leaves it out.
    static func writeFolder(
        documents: [(String, ArchiveDocumentRecord)], trash: [(String, ArchiveDocumentRecord)] = [],
        tags: [ArchiveTagRecord] = [], correspondents: [ArchiveMetadataRecord] = [],
        documentTypes: [ArchiveMetadataRecord] = [], name: String = "Dokumentum Archive 2026-11-16 1432",
        manifest: String?? = .some(nil)
    ) throws -> URL {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appending(path: "ArchiveFolderTests-\(UUID().uuidString)")
        ScratchRoots.register(root)
        let folder = root.appending(path: name)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = ArchiveFormat.encoder()
        switch manifest {
        case .some(.some(let text)): try Data(text.utf8).write(to: folder.appending(path: "manifest.json"))
        case .some(.none): try Data(manifestJSON().utf8).write(to: folder.appending(path: "manifest.json"))
        case .none: break
        }
        try encoder.encode(tags).write(to: folder.appending(path: "tags.json"))
        try encoder.encode(correspondents).write(to: folder.appending(path: "correspondents.json"))
        try encoder.encode(documentTypes).write(to: folder.appending(path: "document-types.json"))
        try encoder.encode([ArchiveSavedViewRecord]()).write(to: folder.appending(path: "saved-views.json"))
        for (subfolder, entries) in [("documents", documents), ("trash", trash)] {
            for (name, record) in entries {
                let documentFolder = folder.appending(path: subfolder).appending(path: name)
                try fileManager.createDirectory(at: documentFolder, withIntermediateDirectories: true)
                try encoder.encode(record).write(to: documentFolder.appending(path: "document.json"))
                try Data("%PDF".utf8).write(to: documentFolder.appending(path: "document.pdf"))
            }
        }
        return folder
    }
}

/// The scratch roots `ArchiveFolderTests.writeFolder` made. The helper is static and returns a folder the caller
/// reads later (also from `ArchiveImportPlanTests`), so the roots are removed when the test process exits, not per
/// test (pklnx/dokumentum-legacy#54, item 9; this package cannot use the Core test support, it also builds on Linux).
private enum ScratchRoots {
    private struct State {
        var roots: [URL] = []
        var hookInstalled = false
    }

    private static let state = Mutex(State())

    static func register(_ root: URL) {
        let install = state.withLock { state -> Bool in
            state.roots.append(root)
            defer { state.hookInstalled = true }
            return !state.hookInstalled
        }
        if install {
            atexit { ScratchRoots.removeAll() }
        }
    }

    static func removeAll() {
        let roots = state.withLock { state -> [URL] in
            defer { state.roots = [] }
            return state.roots
        }
        for root in roots { try? FileManager.default.removeItem(at: root) }
    }
}
