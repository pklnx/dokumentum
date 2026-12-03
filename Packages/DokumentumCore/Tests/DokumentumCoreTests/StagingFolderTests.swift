import DokumentumCoreTestSupport
import DokumentumTestSupport
import Foundation
import Testing

@testable import DokumentumCore

/// The folder in which a pick's photos wait (pklnx/dokumentum-legacy#73, item 2), and in which an image import builds its PDF (pklnx/dokumentum-legacy#451): its
/// lifetime and the launch's removal of leftovers. Every test uses a temporary root, never `<tmp>/PhotoImport` or
/// `<tmp>/PDFBuild`.
struct StagingFolderTests {
    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    /// Plan test 6c: the folder goes with its last reference, and not while a staged source still holds it.
    @Test func theFolderGoesWithItsLastReference() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        var folder: StagingFolder? = try StagingFolder(root: root)
        let url = try #require(folder?.url)
        var first: StagedImageFile? = try folder?.stage(Data("eins".utf8), index: 0)
        var second: StagedImageFile? = try folder?.stage(Data("zwei".utf8), index: 1)
        #expect(try first?.read() == Data("eins".utf8))
        #expect(url.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
        #expect(url.appending(path: "1").path() == second?.url.path())

        folder = nil
        #expect(Self.exists(url), "a staged source still holds the folder")
        first = nil
        #expect(Self.exists(url), "the second source still holds it")
        second = nil
        #expect(!Self.exists(url), "gone with its last reference")
        #expect(Self.exists(root), "the root stays")
    }

    /// `remove()` removes the folder once; the files read nothing afterwards.
    @Test func removeRemovesTheFolderOnce() throws {
        let folder = try StagingFolder(root: try TestSupport.makeTemporaryDirectory())
        let file = try folder.stage(Data("eins".utf8), index: 0)

        folder.remove()
        folder.remove()

        #expect(!Self.exists(folder.url))
        #expect(throws: CocoaError.self) { try file.read() }
    }

    /// A root that cannot hold a folder (it is a file) fails the folder's creation.
    @Test func aRootThatIsAFileCannotHoldAFolder() throws {
        let file = try TestSupport.makeTemporaryDirectory().appending(path: "root")
        try Data("x".utf8).write(to: file)

        #expect(throws: CocoaError.self) { try StagingFolder(root: file) }
    }

    /// Plan test 10: `removeLeftovers(in:)` removes the folders in a temporary root and nothing outside it; the
    /// launch removes leftovers only where the temporary folder is the app's own: on iOS and on a sandboxed Mac. The
    /// same for the PDF build root (pklnx/dokumentum-legacy#451) and the text layer's work root (#44, plan test 11).
    /// *Counter-proof (#44):* `defaultWorkRoot` outside `<tmp>/ProcessingWork`, or leftovers that keep their files, fail.
    @Test func leftoversAreRemovedOnlyFromTheAppsOwnTemporaryFolder() throws {
        let parent = try TestSupport.makeTemporaryDirectory()
        let root = parent.appending(path: "PhotoImport")
        let outside = parent.appending(path: "Other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let leftovers = try (0..<2).map { _ in try StagingFolder(root: root) }
        for leftover in leftovers { _ = try leftover.stage(Data("eins".utf8), index: 0) }
        let file = root.appending(path: "note")
        try Data("x".utf8).write(to: file)

        StagingFolder.removeLeftovers(in: root)

        #expect(leftovers.allSatisfy { !Self.exists($0.url) }, "the folders in the root are gone")
        #expect(Self.exists(root) && Self.exists(file), "the root and a file in it stay")
        #expect(Self.exists(outside), "nothing outside the root")
        StagingFolder.removeLeftovers(in: parent.appending(path: "missing"))

        // The PDF build root (pklnx/dokumentum-legacy#451, plan test 6): a build folder with its file left by a crash goes the same way.
        let buildRoot = try TestSupport.makeBuildRoot()
        let build = try StagingFolder(root: buildRoot)
        try Data("%PDF-1.4".utf8).write(to: DocumentImporter.buildFile(in: build))
        StagingFolder.removeLeftovers(in: buildRoot)
        #expect(!Self.exists(build.url), "the build folder is gone")
        #expect(Self.exists(buildRoot))

        // The text layer's work root (#44, plan test 11): a work folder with chunk files and a layered file left by a
        // crash goes the same way.
        let workRoot = try TestSupport.makeTemporaryDirectory().appending(path: "ProcessingWork")
        let work = try StagingFolder(root: workRoot)
        for name in ["chunk-0.pdf", "chunk-1.pdf", "layered.pdf"] {
            try Data("%PDF-1.4".utf8).write(to: work.url.appending(path: name))
        }
        StagingFolder.removeLeftovers(in: workRoot)
        #expect(!Self.exists(work.url), "the work folder is gone")
        #expect(Self.exists(workRoot))
        #expect(
            DocumentStage.defaultWorkRoot.path(percentEncoded: false)
                == FileManager.default.temporaryDirectory.appending(path: "ProcessingWork", directoryHint: .isDirectory)
                .path(percentEncoded: false))

        #expect(StagingFolder.removesLeftoversAtLaunch(isIOS: true, environment: [:]))
        #expect(
            StagingFolder.removesLeftoversAtLaunch(
                isIOS: false, environment: ["APP_SANDBOX_CONTAINER_ID": "space.pklnx.Dokumentum"]))
        #expect(
            !StagingFolder.removesLeftoversAtLaunch(isIOS: false, environment: ["HOME": "/Users/x"]),
            "the unsigned Mac build shares its temporary folder")
    }
}
