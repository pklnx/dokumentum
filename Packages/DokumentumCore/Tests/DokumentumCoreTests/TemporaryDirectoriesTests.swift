import DokumentumCoreTestSupport
import DokumentumTestSupport
import Foundation
import Testing

/// The test folders are removed (pklnx/dokumentum-legacy#54, item 9): the registry creates them in `$TMPDIR` as
/// `DokumentumTests-<UUID>`, and `removeAll()` (what the exit hook runs) takes exactly those away.
struct TemporaryDirectoriesTests {
    /// A scratch parent of its own, so the test counts only its own folders and never touches `$TMPDIR` at large.
    private func withScratchParent(_ body: (URL) throws -> Void) throws {
        let parent = FileManager.default.temporaryDirectory.appending(
            path: "TemporaryDirectoriesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        try body(parent)
    }

    private func testFolders(in parent: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: parent.path).filter {
            $0.hasPrefix(TemporaryDirectories.prefix)
        }
    }

    @Test func removeAllRemovesTheFoldersItCreatedAndNothingElse() throws {
        try withScratchParent { parent in
            let neighbour = parent.appending(path: "DokumentumTests-not-a-uuid", directoryHint: .isDirectory)
            let other = parent.appending(path: "Other", directoryHint: .isDirectory)
            for folder in [neighbour, other] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let registry = TemporaryDirectories(parent: parent, installsExitHook: false)
            let made = try (0..<3).map { _ in try registry.make() }
            try Data("x".utf8).write(to: made[0].appending(path: "File"))
            // A failed test can leave its folder unreadable.
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: made[1].path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: made[1].path) }
            // ... and so can a subfolder.
            let nested = made[2].appending(path: "Sub/Deeper", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o000], ofItemAtPath: nested.deletingLastPathComponent().path)
            defer {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o700], ofItemAtPath: nested.deletingLastPathComponent().path)
            }
            #expect(try testFolders(in: parent).count == 4, "three new folders and the neighbour")

            #expect(registry.removeAll() == 3)

            #expect(try testFolders(in: parent) == ["DokumentumTests-not-a-uuid"], "only its own are gone")
            #expect(FileManager.default.fileExists(atPath: other.path))
            #expect(registry.folders.isEmpty)
            #expect(registry.removeAll() == 0, "a second call finds nothing")
        }
    }

    @Test func aRegisteredPathReplacedByASymbolicLinkIsSkippedAndItsTargetUntouched() throws {
        try withScratchParent { parent in
            let fileManager = FileManager.default
            let target = parent.appending(path: "Target", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: target.appending(path: "File"))
            try fileManager.setAttributes([.posixPermissions: 0o750], ofItemAtPath: target.path)
            let registry = TemporaryDirectories(parent: parent, installsExitHook: false)
            let made = try registry.make()
            try fileManager.removeItem(at: made)
            try fileManager.createSymbolicLink(at: made, withDestinationURL: target)

            #expect(registry.removeAll() == 0, "a link is not a real directory")

            let mode = try fileManager.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int
            #expect(mode == 0o750, "the chmod did not follow the link")
            #expect(fileManager.fileExists(atPath: target.appending(path: "File").path), "the target is not removed")
        }
    }

    @Test func onlyTheSharedRegistryInstallsTheExitHook() throws {
        try withScratchParent { parent in
            let registry = TemporaryDirectories(parent: parent)
            _ = try registry.make()
            #expect(!registry.hasInstalledExitHook, "the default installs no hook")
            let explicit = TemporaryDirectories(parent: parent, installsExitHook: false)
            _ = try explicit.make()
            #expect(!explicit.hasInstalledExitHook)
            registry.removeAll()
            explicit.removeAll()
        }
        _ = try TestSupport.makeTemporaryDirectory()
        #expect(TemporaryDirectories.shared.hasInstalledExitHook)
    }

    @Test func theSharedRegistryCreatesInTheSystemTemporaryFolder() throws {
        let url = try TestSupport.makeTemporaryDirectory()
        #expect(
            url.deletingLastPathComponent().standardizedFileURL.path
                == FileManager.default.temporaryDirectory.standardizedFileURL.path)
        #expect(url.lastPathComponent.hasPrefix(TemporaryDirectories.prefix))
        #expect(TemporaryDirectories.shared.folders.contains(url), "registered for removal at exit")
    }
}
