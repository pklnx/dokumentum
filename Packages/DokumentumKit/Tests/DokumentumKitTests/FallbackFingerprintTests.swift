import DokumentumKit
import Foundation
import Testing

struct FallbackFingerprintTests {
    @Test func theFingerprintCoversEveryField() throws {
        #expect(
            FallbackFingerprint.sha256(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(
            FallbackFingerprint.sha256(Data("abc".utf8))
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(
            FallbackFingerprint.sha256(Data(String(repeating: "a", count: 1000).utf8))
                == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
        var document = ArchiveFolderTests.document(title: "Title")
        document.file = .init(id: uuid(10), instanceID: uuid(11), createdAt: document.createdAt)
        document.text = .init(id: uuid(12), instanceID: uuid(13), createdAt: document.createdAt)
        document.pdfSHA256 = FallbackFingerprint.sha256(Data("PDF".utf8))
        document.pdfByteCount = 3
        document.deletedAt = document.createdAt
        document.deadlineSetAt = document.createdAt
        document.deadlineDoneAt = document.createdAt
        document.archiveSerialNumber = 7
        document.correspondent = uuid(20)
        document.documentType = uuid(21)
        document.tags = [uuid(22), uuid(23)]
        let records = [
            correspondent(20, "Sender"), metadata(.documentType, 21, "Invoice"),
            tag(22, "Tax"), tag(23, "Child", parent: 22),
        ]
        func content(_ document: ArchiveDocumentRecord, _ text: String? = "Text") -> FallbackFingerprint.Content {
            .init(document: document, metadata: records, extractedText: text)
        }
        let base = content(document)
        let hash = try FallbackFingerprint.hash(base)
        let json = try #require(
            JSONSerialization.jsonObject(with: ArchiveFormat.encoder().encode(document)) as? [String: Any])
        let relationships: Set<String> = ["correspondent", "documentType", "tags"]
        for key in json.keys where !relationships.contains(key) {
            var changed = json
            switch json[key] {
            case let object as [String: Any]:
                for field in object.keys {
                    var nested = object
                    nested[field] = field == "createdAt" ? "2026-01-01T00:00:00.000Z" : UUID().uuidString
                    changed[key] = nested
                    let record = try ArchiveFormat.decoder().decode(
                        ArchiveDocumentRecord.self,
                        from: JSONSerialization.data(withJSONObject: changed))
                    #expect(try FallbackFingerprint.hash(content(record)) != hash, "\(key).\(field)")
                }
                continue
            case let value as String:
                if UUID(uuidString: value) != nil {
                    changed[key] = UUID().uuidString
                } else if ArchiveDate.date(from: value) != nil {
                    changed[key] = "2026-01-01T00:00:00.000Z"
                } else {
                    changed[key] = value + "changed"
                }
            case let value as NSNumber:
                changed[key] =
                    String(cString: value.objCType) == "c"
                    ? NSNumber(value: !value.boolValue) : NSNumber(value: value.intValue + 1)
            default: Issue.record("Uncovered document key: \(key)")
            }
            let record = try ArchiveFormat.decoder().decode(
                ArchiveDocumentRecord.self,
                from: JSONSerialization.data(withJSONObject: changed))
            #expect(try FallbackFingerprint.hash(content(record)) != hash, "\(key)")
        }
        #expect(try FallbackFingerprint.hash(content(document, "")) != hash)
        #expect(try FallbackFingerprint.hash(content(document, "")) != FallbackFingerprint.hash(content(document, nil)))
        for index in records.indices {
            var renamed = records
            renamed[index].name += " changed"
            #expect(
                try FallbackFingerprint.hash(.init(document: document, metadata: renamed, extractedText: "Text"))
                    != hash)
        }
        var reordered = document
        reordered.tags.reverse()
        #expect(try FallbackFingerprint.hash(content(reordered)) == hash)
        var renamedIDs = records
        for index in renamedIDs.indices { renamedIDs[index].instanceID = uuid(100 + index) }
        renamedIDs[3].parentInstanceID = renamedIDs[2].instanceID
        reordered.correspondent = renamedIDs[0].instanceID
        reordered.documentType = renamedIDs[1].instanceID
        reordered.tags = [renamedIDs[2].instanceID, renamedIDs[3].instanceID]
        #expect(
            try FallbackFingerprint.hash(.init(document: reordered, metadata: renamedIDs, extractedText: "Text"))
                == hash)
        let encoded = try #require(
            JSONSerialization.jsonObject(with: ArchiveFormat.encoder().encode(content(document, nil))) as? [String: Any]
        )
        #expect(encoded["textSHA256"] is NSNull)
        #expect(base.tags == ["tax", "tax\u{1F}child"])
    }

    @Test func theFingerprintIgnoresAssignedBlobs() throws {
        let document = ArchiveFolderTests.document(title: "Unlinked")
        let base = FallbackFingerprint.Content(document: document, metadata: [], extractedText: nil)
        // A sibling's presence can change export assignment. Neither candidate enters the linked-only content.
        for assigned in ["first unlinked PDF", "second unlinked PDF"] {
            var exported = document
            exported.pdfSHA256 = FallbackFingerprint.sha256(Data(assigned.utf8))
            exported.pdfByteCount = assigned.utf8.count
            #expect(
                try FallbackFingerprint.hash(base)
                    == FallbackFingerprint.hash(.init(document: document, metadata: [], extractedText: nil)))
            #expect(
                try FallbackFingerprint.hash(base)
                    != FallbackFingerprint.hash(.init(document: exported, metadata: [], extractedText: nil)))
        }
    }

    /// N1 of the review of pklnx/dokumentum-legacy#430: version 1's exact bytes, pinned. A field added to `ArchiveDocumentRecord`, an option of
    /// `ArchiveFormat.encoder()`, the prefix line, the name normalization or the text hash changes this value, and with it
    /// every recorded fingerprint: then every entry stops matching and the release stops until content is recorded
    /// again. Such a change needs `FallbackFingerprint.version` 2, not a new expected value here. The content is fixed in
    /// full (identities, dates, names), so the value is the same on every platform the tests run on (Linux included).
    /// Counter-proof: drop the prefix line, or encode without `.sortedKeys`.
    @Test func versionOneIsPinned() throws {
        let created = Date(timeIntervalSince1970: 1_790_000_000.25)
        let document = ArchiveDocumentRecord(
            id: uuid(1), instanceID: uuid(2), title: "Pinned letter", createdAt: created,
            modifiedAt: created.addingTimeInterval(60), documentDate: created, isInbox: false, pageCount: 2,
            fileSize: 1234, textSourceRaw: "pdf", processingStateRaw: "done",
            contentHash: FallbackFingerprint.sha256(Data("original".utf8)), originalFileName: "Letter.pdf",
            sourceRaw: "file", deletedAt: nil, deadlineDay: "2026-12-01", deadlineLabel: "Pay",
            deadlineSetAt: created, deadlineDoneAt: nil, deadlineDismissedDay: "", notes: "A note",
            isFavorite: true, archiveSerialNumber: 42, correspondent: uuid(20), documentType: uuid(21),
            tags: [uuid(23), uuid(22)], file: .init(id: uuid(10), instanceID: uuid(11), createdAt: created),
            text: .init(id: uuid(12), instanceID: uuid(13), createdAt: created),
            pdfSHA256: FallbackFingerprint.sha256(Data("document.pdf".utf8)), pdfByteCount: 12)
        let metadata = [
            correspondent(20, "Sender GmbH"), metadata(.documentType, 21, "Invoice"),
            tag(22, "Tax"), tag(23, "Child", parent: 22),
        ]
        let content = FallbackFingerprint.Content(document: document, metadata: metadata, extractedText: "Text body")
        #expect(FallbackFingerprint.version == 1)
        let hash = try FallbackFingerprint.hash(content)
        #expect(hash == "05d8b950f86199b4af2e8be9872836f2da3e5abc3a239f20f257c966f3a4a3ae", "\(hash)")
    }
}
