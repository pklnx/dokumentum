import DokumentumCore
import DokumentumKit
import Foundation
import SwiftData
import Testing

@testable import Dokumentum

/// **Every reader site meets the same copy**, the app target's rows (pklnx/dokumentum-legacy#344, part 1b-R of #32; test 1): `IntentLibrary`
/// and the Sync lab (`labDocument`, `details`). The sites of Core are in `CopyReaderSitesTests` and `SerialNumberCollisions`
/// has its own row in Kit. Two fixtures (N9):
///
/// - **(i)** copies with different titles and `modifiedAt` opposite to the token order and to the insertion order, and the
///   copy modified last also has the later `createdAt`: a reverted site, which picks the oldest `createdAt`, picks the
///   other copy for certain.
/// - **(ii)** copies equal in everything, the smaller token on the second-inserted copy, and the other insertion order:
///   a reverted site keeps the first row the store returns.
///
/// *Counter-proof per site:* revert that site and its row fails.
@MainActor
struct CopyReaderAppSitesTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 830_000_000)

    private static func token(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!
    }

    struct Copy {
        var title: String
        var token: Int
        var modifiedAt: TimeInterval = 0
        var createdAt: TimeInterval = 0
        /// The text, whose length names the copy in `details`.
        var text: String
    }

    enum Fixture: String, CaseIterable, CustomStringConvertible {
        case lastModified, smallerTokenInsertedSecond, smallerTokenInsertedFirst

        var description: String { rawValue }

        /// The copies in insertion order, and the title of the pick.
        var specs: (rows: [Copy], pick: String) {
            switch self {
            case .lastModified:
                return (
                    [
                        Copy(title: "First", token: 1, modifiedAt: 100, createdAt: 0, text: "11"),
                        Copy(title: "Last", token: 2, modifiedAt: 200, createdAt: 60, text: "2222"),
                    ], "Last"
                )
            case .smallerTokenInsertedSecond:
                return (
                    [Copy(title: "First", token: 2, text: "11"), Copy(title: "Second", token: 1, text: "2222")],
                    "Second"
                )
            case .smallerTokenInsertedFirst:
                return (
                    [Copy(title: "First", token: 1, text: "11"), Copy(title: "Second", token: 2, text: "2222")],
                    "First"
                )
            }
        }
    }

    enum Site: String, CaseIterable, CustomStringConvertible {
        case intentLibrary, labDocument, labDetails

        var description: String { rawValue }
    }

    /// Inserts the copies as lab documents (the lab acts on those only), each with a text of its own length.
    private static func insert(_ fixture: Fixture, into container: ModelContainer) throws -> UUID {
        let instanceID = UUID()
        for copy in fixture.specs.rows {
            let context = ModelContext(container)
            let document = Document(title: copy.title, createdAt: start.addingTimeInterval(copy.createdAt))
            document.instanceID = instanceID
            document.tiebreaker = token(copy.token)
            document.modifiedAt = start.addingTimeInterval(copy.modifiedAt)
            document.originalFileName = "\(SyncLabActions.prefix)copy.pdf"
            context.insert(document)
            let text = DocumentText(documentID: document.id, extractedText: copy.text)
            context.insert(text)
            document.text = text
            try context.save()
        }
        return instanceID
    }

    @Test(arguments: Site.allCases, Fixture.allCases)
    func aSiteMeetsThePick(site: Site, fixture: Fixture) async throws {
        let container = try makeInMemoryContainer()
        let id = try Self.insert(fixture, into: container)
        let (rows, pick) = fixture.specs

        switch site {
        case .intentLibrary:
            let library = try await IntentLibrary.read(IntentTestSupport.services(container))
            #expect(library.documents.filter { $0.instanceID == id }.map(\.title) == [pick], "one row, the pick")
        case .labDocument:
            let document = try SyncLabActions.labDocument(id, in: ModelContext(container))
            #expect(document.title == pick)
        case .labDetails:
            let details = try await SyncLabDocuments.details(of: id, in: container)
            let expected = try #require(rows.first { $0.title == pick }).text.utf8.count
            #expect(details.text.hasPrefix("\(expected) bytes"), "\(details.text)")
        }
    }
}
