import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumTestSupport
import Foundation
import Testing

/// SHA-256 over the bytes as received, as 64 lowercase hex characters (FIPS 180-2 test vectors).
struct ContentHashTests {
    @Test func theTestVectors() {
        #expect(
            ContentHash.sha256(Data("abc".utf8))
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(
            ContentHash.sha256(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    /// Photos picked together (part 3): the hash of the bytes joined in their order, built without joining.
    @Test func theHashOfSeveralItemsIsTheHashOfTheirBytesJoined() {
        #expect(
            ContentHash.sha256(concatenating: [Data("a".utf8), Data(), Data("bc".utf8)])
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(ContentHash.sha256(concatenating: []) == ContentHash.sha256(Data()))
        #expect(
            ContentHash.sha256(concatenating: [Data("bc".utf8), Data("a".utf8)])
                != ContentHash.sha256(concatenating: [Data("a".utf8), Data("bc".utf8)]))
    }

    /// pklnx/dokumentum-legacy#73, item 2 (plan test 1): the hash over sources, read one at a time, is the hash over the joined bytes, from
    /// bytes in memory and from staged files alike; the bytes are counted, and a source that cannot be read throws.
    @Test func theHashOverSourcesEqualsTheHashOverTheJoinedBytes() throws {
        let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let parts = [Data("a".utf8), Data(), Data("bc".utf8)]

        let inMemory = try ContentHash.sha256(
            concatenating: parts.map { InMemoryImageBytes($0) as any ImageBytesSource })
        #expect(inMemory.hash == abc)
        #expect(inMemory.bytes == 3)

        let folder = try StagingFolder(root: try TestSupport.makeTemporaryDirectory())
        let files = try parts.enumerated().map { try folder.stage($1, index: $0) }
        let staged = files.map { $0 as any ImageBytesSource }
        let fromFiles = try ContentHash.sha256(concatenating: staged)
        #expect(fromFiles.hash == abc)
        #expect(fromFiles.bytes == 3)

        let empty = try ContentHash.sha256(concatenating: [] as [any ImageBytesSource])
        #expect(empty.hash == ContentHash.sha256(Data()) && empty.bytes == 0)

        try FileManager.default.removeItem(at: files[2].url)
        #expect(throws: CocoaError.self) { try ContentHash.sha256(concatenating: staged) }
    }
}
