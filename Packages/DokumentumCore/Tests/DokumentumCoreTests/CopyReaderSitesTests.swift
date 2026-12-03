import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// **Every reader site meets the same copy** (pklnx/dokumentum-legacy#344, part 1b-R of #32; test 1): one row per changed reader site of the
/// plan's table that lives in Core, each run on the three fixtures of `CopyPickSitesTests` (the writers' sites of
/// 1b-W). The copies carry content that names them, so a site that returns a blob says which copy it read. Kit
/// (`SerialNumberCollisions`) and the app target (`IntentLibrary`, the Sync lab) have their own rows.
///
/// - **Fixture (i):** different titles, `modifiedAt` opposite to the token order and to the insertion order, and the
///   copy modified last also has the later `createdAt`: a reverted site, which picks the oldest `createdAt`, picks the
///   other copy for certain.
/// - **Fixture (ii):** copies equal in everything but the token, the smaller token on the second-inserted copy (and
///   the other insertion order): a reverted site keeps the first row the store returns.
///
/// *Counter-proof per site:* revert that site (oldest `createdAt`, or the first row) and its row fails, named in the
/// hand-back.
struct CopyReaderSitesTests {
    typealias Fixture = CopyPickSitesTests.Fixture

    /// The sites of the table in Core, and what each says about the copy it met.
    enum Site: String, CaseIterable, CustomStringConvertible {
        case list, spotlightDocuments, spotlightContents, searchMetadata, fileLoader, textLoader, thumbnailLoader

        var description: String { rawValue }

        /// The title of the copy the site met, or of the copy whose content it returned.
        func copy(of id: UUID, in container: ModelContainer) throws -> String? {
            let context = ModelContext(container)
            switch self {
            case .list:
                // One row per `instanceID`, or the count says so.
                let rows = try StoreLibrarySource.read(in: context).documents.filter { $0.instanceID == id }
                return rows.count == 1 ? rows[0].title : "\(rows.count) rows"
            case .spotlightDocuments:
                return try SpotlightStoreReader.documents(in: context)[id]?.title
            case .spotlightContents:
                return try SpotlightStoreReader.contents(of: [id], in: context)[id].map {
                    $0.text.replacingOccurrences(of: "text-", with: "")
                }
            case .searchMetadata:
                return try SearchStoreReader.metadata(in: context)[id]?.title
            case .fileLoader:
                guard case .data(let data) = DocumentFileLoader.read(instanceID: id, in: container) else { return nil }
                return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "pdf-", with: "")
            case .textLoader:
                return DocumentTextLoader.read(instanceID: id, in: container)?.text
                    .replacingOccurrences(of: "text-", with: "")
            case .thumbnailLoader:
                return ThumbnailLoader.data(for: id, in: container).map {
                    String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "thumb-", with: "")
                }
            }
        }
    }

    /// A copy that names itself in its blobs: processed, with a file, a thumbnail and a text.
    static func readable(_ spec: CopySpec) -> CopySpec {
        let title = spec.title
        return spec.with {
            $0.stateRaw = "done"
            $0.pdf = Data("pdf-\(title)".utf8)
            $0.thumbnail = true
            $0.thumbnailData = Data("thumb-\(title)".utf8)
            $0.extractedText = "text-\(title)"
        }
    }

    @Test(arguments: Site.allCases, Fixture.allCases)
    func aSiteMeetsThePick(site: Site, fixture: Fixture) throws {
        let store = try ProcessingStore()
        defer { store.remove() }
        let (rows, pick) = fixture.specs
        let id = try TestSupport.insertCopies(rows.map(Self.readable), into: store.container)

        #expect(try site.copy(of: id, in: store.container) == pick)
    }
}
