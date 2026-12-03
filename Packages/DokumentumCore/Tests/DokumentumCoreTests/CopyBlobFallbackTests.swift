import CoreGraphics
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The blob fallback of the readers (pklnx/dokumentum-legacy#344, part 1b-R of #32; test 8, delta N14, N6, N8): the pick's slot is empty and
/// another copy's is full, so the file, the text, the thumbnail and the Spotlight contents come from that copy, under the
/// conditions of the plan's table. With a full slot on the pick, no second blob row is read (the SQL pins).
///
/// The pick is "Pick" (the later `modifiedAt`, the larger token, so a rule that picks by the token or the order of the
/// rows fails); the other copy is "Other".
struct CopyBlobFallbackTests {
    static let start = processingStart

    private static func copies(pick: CopySpec, other: CopySpec) -> [CopySpec] {
        [
            other.with {
                $0.title = "Other"
                $0.token = copyToken(1)
                $0.modifiedAt = start
            },
            pick.with {
                $0.title = "Pick"
                $0.token = copyToken(2)
                $0.modifiedAt = start.addingTimeInterval(10)
            },
        ]
    }

    /// A processed copy with a full file, a thumbnail and a text, each naming the copy.
    private static func full(_ title: String) -> CopySpec {
        CopyReaderSitesTests.readable(CopySpec(title))
    }

    // MARK: The file

    enum FileSlot: String, CustomStringConvertible {
        case full, noFile, emptyData
        var description: String { rawValue }
    }

    private static func spec(_ title: String, file slot: FileSlot) -> CopySpec {
        switch slot {
        case .full: CopySpec(title).with { $0.pdf = Data("pdf-\(title)".utf8) }
        case .noFile: CopySpec(title).with { $0.file = false }
        case .emptyData: CopySpec(title).with { $0.pdf = Data() }
        }
    }

    /// The pick's file is missing (`.noFile`) or has no data (`.noData`): the first other copy with a file with non-empty
    /// data gives it. With no full file anywhere, the result is the pick's. *Counter-proof:* no fallback fails every row
    /// that expects `.data`.
    @Test(
        arguments: [
            (FileSlot.noFile, FileSlot.full, "pdf-Other"),
            (FileSlot.emptyData, FileSlot.full, "pdf-Other"),
            (FileSlot.full, FileSlot.full, "pdf-Pick"),
            (FileSlot.full, FileSlot.noFile, "pdf-Pick"),
            (FileSlot.noFile, FileSlot.noFile, "noFile"),
            (FileSlot.noFile, FileSlot.emptyData, "noFile"),
            (FileSlot.emptyData, FileSlot.noFile, "noData"),
            (FileSlot.emptyData, FileSlot.emptyData, "noData"),
        ])
    func theFileFallsBackToAnotherCopy(pick: FileSlot, other: FileSlot, expected: String) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(
            Self.copies(pick: Self.spec("Pick", file: pick), other: Self.spec("Other", file: other)),
            into: store.container)

        let state = DocumentFileLoader.read(instanceID: id, in: store.container)

        switch state {
        case .data(let data): #expect(String(decoding: data, as: UTF8.self) == expected)
        case .noFile: #expect(expected == "noFile")
        case .noData: #expect(expected == "noData")
        case .noDocument: Issue.record("no document")
        }
    }

    // MARK: The text

    /// The text loader answers for the shown document: the document-level conditions are the pick's. The text falls back
    /// to another copy only when that copy's text is non-empty **and** it is `done`.
    @Test(
        arguments: [
            // pick state, pick text, other state, other text, the text read (nil: none)
            ("done", "", "done", "text-Other", "text-Other"),
            ("done", "", "pending", "text-Other", nil),
            ("done", "", "done", "", nil),
            ("done", "text-Pick", "done", "text-Other", "text-Pick"),
            ("pending", "", "done", "text-Other", nil),
            ("pending", "text-Pick", "done", "text-Other", nil),
        ] as [(String, String, String, String, String?)])
    func theTextFallsBackToAnotherProcessedCopy(
        pickState: String, pickText: String, otherState: String, otherText: String, expected: String?
    ) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(
            Self.copies(
                pick: CopySpec("Pick").with {
                    $0.stateRaw = pickState
                    $0.extractedText = pickText
                },
                other: CopySpec("Other").with {
                    $0.stateRaw = otherState
                    $0.extractedText = otherText
                }), into: store.container)

        #expect(DocumentTextLoader.read(instanceID: id, in: store.container)?.text == expected)
    }

    /// A document-level `deletedAt` of the pick still hides the text, and the dates are the pick's.
    @Test func aTrashedPickHidesTheTextAndTheDatesAreThePicks() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let pickCreated = Self.start.addingTimeInterval(500)
        let trashed = try TestSupport.insertCopies(
            Self.copies(
                pick: CopySpec("Pick").with {
                    $0.stateRaw = "done"
                    $0.deletedAt = Self.start
                },
                other: Self.full("Other")), into: store.container)
        #expect(DocumentTextLoader.read(instanceID: trashed, in: store.container) == nil)

        let live = try TestSupport.insertCopies(
            Self.copies(
                pick: CopySpec("Pick", createdAt: pickCreated).with { $0.stateRaw = "done" },
                other: Self.full("Other").with { $0.createdAt = Self.start }), into: store.container)
        let text = try #require(DocumentTextLoader.read(instanceID: live, in: store.container))
        #expect(text.text == "text-Other")
        #expect(text.createdAt == CopyDates.wholeMilliseconds(pickCreated), "the pick's date, not the copy's")
    }

    // MARK: The thumbnail

    enum ThumbSlot: Sendable, CustomStringConvertible {
        /// No thumbnail record.
        case missing
        /// A record without bytes.
        case empty
        case data(String)

        var description: String {
            switch self {
            case .missing: "missing"
            case .empty: "empty"
            case .data(let text): text
            }
        }

        var spec: CopySpec {
            switch self {
            case .missing: CopySpec("")
            case .empty:
                CopySpec("").with {
                    $0.thumbnail = true
                    $0.thumbnailData = Data()
                }
            case .data(let text):
                CopySpec("").with {
                    $0.thumbnail = true
                    $0.thumbnailData = Data(text.utf8)
                }
            }
        }
    }

    /// An empty `imageData` counts as empty, as no record does. *Counter-proof:* no fallback fails the first two rows.
    @Test(
        arguments: [
            (ThumbSlot.missing, ThumbSlot.data("thumb-Other"), "thumb-Other"),
            (ThumbSlot.empty, ThumbSlot.data("thumb-Other"), "thumb-Other"),
            (ThumbSlot.data("thumb-Pick"), ThumbSlot.data("thumb-Other"), "thumb-Pick"),
            (ThumbSlot.data("thumb-Pick"), ThumbSlot.missing, "thumb-Pick"),
            (ThumbSlot.missing, ThumbSlot.missing, nil),
            (ThumbSlot.missing, ThumbSlot.empty, nil),
            (ThumbSlot.empty, ThumbSlot.missing, nil),
        ] as [(ThumbSlot, ThumbSlot, String?)])
    func theThumbnailFallsBackToAnotherCopy(pick: ThumbSlot, other: ThumbSlot, expected: String?) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let id = try TestSupport.insertCopies(Self.copies(pick: pick.spec, other: other.spec), into: store.container)

        let data = ThumbnailLoader.data(for: id, in: store.container)

        #expect(data.map { String(decoding: $0, as: UTF8.self) } == expected)
    }

    // MARK: The Spotlight contents

    /// Each slot on its own: the text, and the thumbnail with an empty `imageData` read as empty, as in `ThumbnailLoader`
    /// (N8). The pick keeps a slot that is full; with no full slot anywhere the result is the pick's.
    @Test func theSpotlightContentsFallBackPerSlot() throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        func contents(pick: CopySpec, other: CopySpec) throws -> SpotlightStoreReader.Contents? {
            let id = try TestSupport.insertCopies(Self.copies(pick: pick, other: other), into: store.container)
            return try SpotlightStoreReader.contents(of: [id], in: ModelContext(store.container))[id]
        }
        func spec(text: String, thumbnail: Data?) -> CopySpec {
            CopySpec("").with {
                $0.extractedText = text
                $0.thumbnail = thumbnail != nil
                $0.thumbnailData = thumbnail
            }
        }
        let other = spec(text: "other text", thumbnail: Data("other thumbnail".utf8))

        // The text is empty on the pick, the thumbnail is full: the text comes from the other copy, the thumbnail stays.
        #expect(
            try contents(pick: spec(text: "", thumbnail: Data("pick thumbnail".utf8)), other: other)
                == .init(text: "other text", thumbnail: Data("pick thumbnail".utf8)))
        // The thumbnail has no data on the pick (the record exists): it comes from the other copy.
        #expect(
            try contents(pick: spec(text: "pick text", thumbnail: Data()), other: other)
                == .init(text: "pick text", thumbnail: Data("other thumbnail".utf8)))
        // No thumbnail record on the pick, and both slots empty: each from the other copy, from one copy here.
        #expect(
            try contents(pick: spec(text: "", thumbnail: nil), other: other)
                == .init(text: "other text", thumbnail: Data("other thumbnail".utf8)))
        // The other copy has the text only: the slots come from different copies.
        #expect(
            try contents(
                pick: spec(text: "", thumbnail: nil), other: spec(text: "other text", thumbnail: nil))
                == .init(text: "other text", thumbnail: nil))
        // A full pick is kept whole, and an empty other copy changes nothing.
        #expect(
            try contents(pick: spec(text: "pick text", thumbnail: Data("pick thumbnail".utf8)), other: other)
                == .init(text: "pick text", thumbnail: Data("pick thumbnail".utf8)))
        // No full slot anywhere: the pick's own values, an empty thumbnail record included.
        #expect(
            try contents(pick: spec(text: "", thumbnail: Data()), other: spec(text: "", thumbnail: Data()))
                == .init(text: "", thumbnail: Data()))
        #expect(
            try contents(pick: spec(text: "", thumbnail: nil), other: spec(text: "", thumbnail: nil))
                == .init(text: "", thumbnail: nil))
    }

    // MARK: The thumbnail cache

    /// The cache is keyed by `instanceID` and keeps an image of a copy that is no longer the pick: copies with different
    /// hashes show the other copy's image until the cache drops it (N8). The data read is always the pick's now. A
    /// fallback image is cached like any other.
    @Test func theCacheKeepsTheImageOfACopyThatIsNoLongerThePick() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let jpegs = try ["Eins", "Zwei"].map { try #require(Thumbnail.make(fromPDF: TestPDF.make(pages: [$0]))) }
        let id = try TestSupport.insertCopies(
            Self.copies(
                pick: CopySpec("Pick").with {
                    $0.thumbnail = true
                    $0.thumbnailData = jpegs[0]
                    $0.contentHash = "hash-a"
                },
                other: CopySpec("Other").with {
                    $0.thumbnail = true
                    $0.thumbnailData = jpegs[1]
                    $0.contentHash = "hash-b"
                }), into: store.container)
        let loader = ThumbnailLoader(container: store.container)
        let first = try #require(await loader.image(for: id))

        // The other copy is edited and becomes the pick.
        try TestSupport.edit("Other", of: id, in: store.container) { document, _ in
            document.modifiedAt = Self.start.addingTimeInterval(60)
        }
        #expect(ThumbnailLoader.data(for: id, in: store.container) == jpegs[1], "the read follows the new pick")
        let cached = try #require(await loader.image(for: id))
        #expect(cached === first, "the cache still holds the old pick's image")
        #expect(loader.keptCount == 1)

        let fresh = try #require(await ThumbnailLoader(container: store.container).image(for: id))
        #expect(fresh !== first, "a loader with an empty cache decodes the pick's")
    }

    /// A fallback image is cached like any other: the pick's thumbnail is missing, the other copy's is decoded and kept.
    @Test func aFallbackImageIsCached() async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let jpeg = try #require(Thumbnail.make(fromPDF: TestPDF.make(pages: ["Zwei"])))
        let id = try TestSupport.insertCopies(
            Self.copies(
                pick: CopySpec("Pick"),
                other: CopySpec("Other").with {
                    $0.thumbnail = true
                    $0.thumbnailData = jpeg
                }), into: store.container)
        let loader = ThumbnailLoader(container: store.container)

        #expect(await loader.image(for: id) != nil)
        #expect(loader.keptCount == 1)
    }
}

/// The SQL of the fallback (N8): with a full slot on the pick, no second blob row is read; the fallback reads another
/// copy's blob only when the pick's slot is empty. `swift test` only (`SQLLog.isReadable`).
struct CopyBlobFallbackSQLTests {
    /// How many statements read `table`.
    private static func reads(of table: String, in statements: [String]) -> Int {
        statements.filter { SQLLog.statement($0, names: table) && $0.contains("SELECT") }.count
    }

    enum Reader: String, CaseIterable, CustomStringConvertible {
        case file, text, thumbnail, spotlightText, spotlightThumbnail

        var description: String { rawValue }

        var table: String {
            switch self {
            case .file: "ZDOCUMENTFILE"
            case .text, .spotlightText: "ZDOCUMENTTEXT"
            case .thumbnail, .spotlightThumbnail: "ZDOCUMENTTHUMBNAIL"
            }
        }

        func read(_ id: UUID, in container: ModelContainer) throws {
            switch self {
            case .file: _ = DocumentFileLoader.read(instanceID: id, in: container)
            case .text: _ = DocumentTextLoader.read(instanceID: id, in: container)
            case .thumbnail: _ = ThumbnailLoader.data(for: id, in: container)
            case .spotlightText, .spotlightThumbnail:
                _ = try SpotlightStoreReader.contents(of: [id], in: ModelContext(container))
            }
        }

        /// A pick whose slot of this reader is full or empty, and another copy with a full one.
        func copies(pickIsFull: Bool) -> [CopySpec] {
            func spec(_ title: String, full: Bool) -> CopySpec {
                CopySpec(title).with {
                    $0.stateRaw = "done"
                    switch self {
                    case .file:
                        $0.pdf = full ? Data("pdf".utf8) : Data()
                    case .text:
                        $0.extractedText = full ? "text" : ""
                    case .thumbnail, .spotlightThumbnail:
                        $0.thumbnail = true
                        $0.thumbnailData = full ? Data("thumb".utf8) : Data()
                    case .spotlightText:
                        $0.extractedText = full ? "text" : ""
                    }
                    // Spotlight reads both slots: keep the other slot full on both copies, so only this one matters.
                    if self == .spotlightText {
                        $0.thumbnail = true
                        $0.thumbnailData = Data("thumb".utf8)
                    }
                    if self == .spotlightThumbnail { $0.extractedText = "text" }
                }
            }
            return [
                spec("Other", full: true).with {
                    $0.token = copyToken(1)
                    $0.modifiedAt = processingStart
                },
                spec("Pick", full: pickIsFull).with {
                    $0.token = copyToken(2)
                    $0.modifiedAt = processingStart.addingTimeInterval(10)
                },
            ]
        }
    }

    /// *Counter-proof:* reading every copy's blob fails the first expectation (two reads with a full slot on the pick).
    @Test(
        .enabled(
            if: SQLLog.isReadable, "Core Data logs no SQL in the xctest runner (measured on pklnx/dokumentum-legacy#29)"
        ),
        arguments: Reader.allCases)
    func aFullSlotOnThePickReadsNoSecondBlob(reader: Reader) async throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let full = try TestSupport.insertCopies(reader.copies(pickIsFull: true), into: store.container)
        let empty = try TestSupport.insertCopies(reader.copies(pickIsFull: false), into: store.container)

        let recording = try SQLLog.Recording()
        try reader.read(full, in: store.container)
        let statements = try await recording.statements()
        #expect(
            Self.reads(of: reader.table, in: statements) == 1, "a full pick: one read of the blob table: \(statements)")

        let fallbackRecording = try SQLLog.Recording()
        try reader.read(empty, in: store.container)
        let fallbackStatements = try await fallbackRecording.statements()
        #expect(
            Self.reads(of: reader.table, in: fallbackStatements) == 2,
            "an empty pick reads the pick's and then the other copy's: \(fallbackStatements)")
    }
}
