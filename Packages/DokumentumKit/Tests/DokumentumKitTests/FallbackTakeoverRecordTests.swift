import DokumentumKit
import Foundation
import Testing

struct FallbackTakeoverRecordTests {
    @Test func aRecordForAnotherStoreOrDamagedIsInvalid() throws {
        let entry = FallbackTakeoverRecord.Entry(
            fingerprint: String(repeating: "a", count: 64), kind: .inserted, target: uuid(2))
        let record = FallbackTakeoverRecord(
            fallbackStore: "fallback", archiveStore: "archive",
            entries: [uuid(2).uuidString: entry])
        let bytes = try ArchiveFormat.encoder().encode(record)
        #expect(FallbackTakeoverRecord.read(bytes, fallbackStore: "fallback", archiveStore: "archive").record == record)
        for (fallback, archive) in [("other", "archive"), ("fallback", "other")] {
            let read = FallbackTakeoverRecord.read(bytes, fallbackStore: fallback, archiveStore: archive)
            #expect(read.status == .foreign && read.record == nil)
        }
        var future = record
        future.format = 2
        for bytes in [Data("junk".utf8), try ArchiveFormat.encoder().encode(future)] {
            let read = FallbackTakeoverRecord.read(bytes, fallbackStore: "fallback", archiveStore: "archive")
            #expect(read.status == .damaged && read.record == nil)
        }
        #expect(FallbackTakeoverRecord.read(nil, fallbackStore: "fallback", archiveStore: "archive").status == .missing)
    }

    /// A record written before `firstExportAccount` existed (the amendment for N2 of the review of pklnx/dokumentum-legacy#438) still decodes
    /// as valid, its mark kept and its account `nil`, so the gate starts that entry over; a record written now carries the
    /// key.
    @Test func aRecordWrittenBeforeTheAccountDecodes() throws {
        let legacy = """
            {
              "archiveStore" : "archive",
              "entries" : {
                "00000000-0000-0000-0000-000000000002" : {
                  "fingerprint" : "\(String(repeating: "a", count: 64))",
                  "firstExportLaunch" : "00000000-0000-0000-0000-000000000033",
                  "kind" : "inserted",
                  "target" : "00000000-0000-0000-0000-000000000002"
                }
              },
              "fallbackStore" : "fallback",
              "format" : 1
            }
            """
        let read = FallbackTakeoverRecord.read(Data(legacy.utf8), fallbackStore: "fallback", archiveStore: "archive")
        #expect(read.status == .valid)
        let entry = try #require(read.record?.entries[uuid(2).uuidString])
        #expect(entry.firstExportLaunch == uuid(0x33) && entry.firstExportAccount == nil)
        #expect(entry.targetRows == nil, "no archive rows bound: the release starts this entry over")
        var marked = entry
        marked.firstExportAccount = "ACCOUNT-A"
        let record = FallbackTakeoverRecord(
            fallbackStore: "fallback", archiveStore: "archive", entries: [uuid(2).uuidString: marked])
        let json = try #require(
            JSONSerialization.jsonObject(with: ArchiveFormat.encoder().encode(record)) as? [String: Any])
        let entries = try #require(json["entries"] as? [String: [String: Any]])
        #expect(entries[uuid(2).uuidString]?["firstExportAccount"] as? String == "ACCOUNT-A")
        #expect(
            FallbackTakeoverRecord.read(
                try ArchiveFormat.encoder().encode(record), fallbackStore: "fallback", archiveStore: "archive"
            ).record == record)
    }
}
