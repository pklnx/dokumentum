import CoreData
import Darwin
import DokumentumCoreTestSupport
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// The store lives in the app's own container, never in the app group (plan of pklnx/dokumentum-legacy#2, "Store setup and
/// location"). These tests only build configurations; nothing opens the real store.
struct ArchiveStoreLocationTests {
    private let expected = URL.applicationSupportDirectory.appending(path: "Dokumentum/Dokumentum.store")

    @Test func theStoreIsInApplicationSupport() {
        #expect(ArchiveStore.storeURL == expected)
        #expect(ArchiveStore.fallbackStoreURL.deletingLastPathComponent() == expected.deletingLastPathComponent())
        #expect(ArchiveStore.fallbackStoreURL != expected)
    }

    @Test func cloudKitAndLocalUseTheSameFile() {
        let cloudKit = ArchiveStore.configuration(for: .cloudKit)
        let local = ArchiveStore.configuration(for: .local)
        #expect(cloudKit.url == expected)
        #expect(local.url == expected)
        #expect(cloudKit.cloudKitContainerIdentifier == "iCloud.space.pklnx.Dokumentum")
        #expect(local.cloudKitContainerIdentifier == nil)
        #expect(!cloudKit.isStoredInMemoryOnly && !local.isStoredInMemoryOnly)
    }

    @Test func theStoreIsNotInTheAppGroup() {
        let group = "group.space.pklnx.dokumentum"
        for url in [ArchiveStore.storeURL, ArchiveStore.fallbackStoreURL] {
            #expect(!url.path.localizedCaseInsensitiveContains(group))
            #expect(!url.path.contains("Group Containers"))
            #expect(!url.path.contains("/Shared/AppGroup/"))
            if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
                #expect(!url.standardizedFileURL.path.hasPrefix(container.standardizedFileURL.path))
            }
        }
    }

    /// In a test run every live path is refused: the store, its fallback, their side files, and the app
    /// group container. Only the paths are checked; nothing opens them.
    @Test func aTestRunRefusesTheLiveStorePaths() throws {
        let live = ArchiveStore.storeURL.deletingLastPathComponent()
        let home = URL.homeDirectory
        let refused = [
            ArchiveStore.storeURL, ArchiveStore.fallbackStoreURL, live,
            live.appending(path: "Dokumentum.store-wal"),
            live.appending(path: ".Dokumentum_SUPPORT/_EXTERNAL_DATA/Blob"),
            URL.applicationSupportDirectory.appending(path: "Other/../Dokumentum/Dokumentum.store"),
            home.appending(path: "Library/Group Containers/group.space.pklnx.dokumentum/Archive.store"),
            URL(filePath: "/private/var/mobile/Containers/Shared/AppGroup/0A1B2C3D/Archive.store"),
        ]
        for url in refused {
            #expect(ArchiveStore.isLiveStorePath(url), "\(url.path)")
            #expect(throws: ArchiveStore.LiveStorePathRefused(url: url)) {
                try ArchiveStore.refuseLiveStorePath(url, isRunningTests: true)
            }
            // Outside tests the app opens them as always.
            try ArchiveStore.refuseLiveStorePath(url, isRunningTests: false)
        }
        let allowed = [
            FileManager.default.temporaryDirectory.appending(path: "DokumentumTests-X/Test.store"),
            live.deletingLastPathComponent().appending(path: "Dokumentum2/Dokumentum.store"),
            live.deletingLastPathComponent().appending(path: "Dokumentum.store"),
            URL(filePath: "/dev/null"),
        ]
        for url in allowed {
            #expect(!ArchiveStore.isLiveStorePath(url), "\(url.path)")
            try ArchiveStore.refuseLiveStorePath(url, isRunningTests: true)
        }
    }

    /// A symlink inside the test's own temp folder that leads into an app group container is a live path, so
    /// the guard resolves symlinks, not only `..`: nothing in the link's own path says "Group Containers", only
    /// where it points. The folders and the empty file below are the test's own, in its temp folder; the
    /// resolution no longer needs the whole path to exist (the next tests link to a folder without a store, to an
    /// ancestor and to nothing). Nothing opens the file, and no real path is created, read or written.
    @Test func aSymlinkIntoAnAppGroupContainerIsALivePath() throws {
        let temp = FileManager.default.temporaryDirectory
            .appending(path: "DokumentumTests-LiveLink-\(UUID().uuidString)", directoryHint: .isDirectory)
        let group = temp.appending(
            path: "Real/Group Containers/group.space.pklnx.dokumentum", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Data().write(to: group.appending(path: "Archive.store"))
        let link = temp.appending(path: "Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: group)

        let url = link.appending(path: "Archive.store")
        #expect(!url.path.contains("Group Containers"), "the link's own path must not say it")
        #expect(ArchiveStore.isLiveStorePath(url), "\(url.path)")
        #expect(throws: ArchiveStore.LiveStorePathRefused(url: url)) {
            try ArchiveStore.refuseLiveStorePath(url, isRunningTests: true)
        }
        try ArchiveStore.refuseLiveStorePath(url, isRunningTests: false)

        // A link to a folder of the test's own is not live.
        let own = temp.appending(path: "Own", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try Data().write(to: own.appending(path: "Test.store"))
        let ownLink = temp.appending(path: "OwnLink")
        try FileManager.default.createSymbolicLink(at: ownLink, withDestinationURL: own)
        #expect(!ArchiveStore.isLiveStorePath(ownLink.appending(path: "Test.store")))
    }

    // MARK: The live-path guard follows links to where the file system goes (pklnx/dokumentum-legacy#54, item 8)

    /// A temp folder of the test's own with an app group folder below it, no store in it, and a link to that folder.
    private struct GroupLink {
        let temp: URL
        /// `Real/Group Containers`
        let groups: URL
        /// `Real/Group Containers/group.space.pklnx.dokumentum`, existing and empty.
        let group: URL
        /// `Link`, a link to `group`.
        let link: URL

        /// The store file the guard must call live: its own path says nothing about a group.
        var storeURL: URL { link.appending(path: "Archive.store") }

        init() throws {
            temp = try TestSupport.makeTemporaryDirectory()
            groups = temp.appending(path: "Real/Group Containers", directoryHint: .isDirectory)
            group = groups.appending(path: "group.space.pklnx.dokumentum", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
            link = temp.appending(path: "Link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: group)
        }

        func addLink(_ name: String, to target: String) throws -> URL {
            let url = temp.appending(path: name)
            try FileManager.default.createSymbolicLink(
                atPath: url.path(percentEncoded: false), withDestinationPath: target)
            return url
        }
    }

    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return url.withUnsafeFileSystemRepresentation { lstat($0!, &info) } == 0
    }

    private static func contents(of url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []).sorted()
    }

    private static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Asserts the guard's whole chain for `url`: live, refused in a test run, not refused outside one.
    private func expectRefused(_ url: URL, liveFolder: URL? = nil, _ label: String = "") throws {
        if let liveFolder {
            #expect(ArchiveStore.isLiveStorePath(url, liveFolder: liveFolder), "\(label) \(url.path)")
        } else {
            #expect(ArchiveStore.isLiveStorePath(url), "\(label) \(url.path)")
            #expect(throws: ArchiveStore.LiveStorePathRefused(url: url)) {
                try ArchiveStore.refuseLiveStorePath(url, isRunningTests: true)
            }
        }
        try ArchiveStore.refuseLiveStorePath(url, isRunningTests: false)
    }

    /// T1 (G1). A link to an existing group folder that holds no store yet is live. `open` refuses it and creates
    /// nothing in the target: the old resolution (`resolvingSymlinksInPath`) leaves a link unresolved when the
    /// store file is missing, so it said "not live" and `open` created the store in the group folder.
    @Test func aLinkToAGroupFolderWithoutAStoreIsLive() throws {
        let fixture = try GroupLink()
        let url = fixture.storeURL
        #expect(!url.path.contains("Group Containers"), "the link's own path must not say it")
        try expectRefused(url)
        #expect(throws: ArchiveStore.LiveStorePathRefused(url: url)) {
            try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
        }
        #expect(Self.contents(of: fixture.group).isEmpty, "nothing was created in the target")
    }

    /// T2 (G2, G2'). A link to an existing ancestor, with the folders below it missing, is live: the group shape
    /// (`Group Containers` is the ancestor) and the Application Support shape, against a stand-in live folder.
    @Test func aLinkToAnAncestorWithMissingPartsIsLive() throws {
        let fixture = try GroupLink()
        let toGroups = try fixture.addLink("ToGroups", to: fixture.groups.path(percentEncoded: false))
        let sub = toGroups.appending(path: "Sub/Archive.store")
        try expectRefused(sub, "the group shape")
        #expect(throws: ArchiveStore.LiveStorePathRefused(url: sub)) {
            try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: sub))
        }
        #expect(!Self.exists(fixture.groups.appending(path: "Sub")), "no folder was created in the target")

        let standIn = fixture.temp.appending(path: "AppSupport", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: standIn, withIntermediateDirectories: true)
        let toStandIn = try fixture.addLink("ToAppSupport", to: standIn.path(percentEncoded: false))
        let liveFolder = standIn.appending(path: "Dokumentum", directoryHint: .isDirectory)
        let store = toStandIn.appending(path: "Dokumentum/Dokumentum.store")
        try expectRefused(store, liveFolder: liveFolder, "the Application Support shape")
        #expect(!ArchiveStore.isLiveStorePath(toStandIn.appending(path: "Other/Test.store"), liveFolder: liveFolder))
    }

    /// T3. Links that do not resolve are live, by where their text points: absolute and relative dangling links, a
    /// dangling link at the store path, and a link into a group folder below a folder that cannot be searched
    /// (mode 000: `realpath` fails with EACCES, and the kernel cannot create there either).
    @Test func linksThatDoNotResolveAreLive() throws {
        let fixture = try GroupLink()
        let missing = fixture.groups.appending(path: "Missing", directoryHint: .isDirectory)
        let absolute = try fixture.addLink("Absolute", to: missing.path(percentEncoded: false))
        let relative = try fixture.addLink("Relative", to: "Real/Group Containers/Missing")
        let atStorePath = try fixture.addLink(
            "AtStorePath", to: missing.appending(path: "Archive.store").path(percentEncoded: false))
        for url in [absolute.appending(path: "Archive.store"), relative.appending(path: "Archive.store"), atStorePath] {
            try expectRefused(url)
            #expect(throws: ArchiveStore.LiveStorePathRefused(url: url)) {
                try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
            }
        }
        #expect(!Self.exists(missing), "nothing was created in the target")

        // The group folder lies below a folder with mode 000; the link itself can still be read.
        let locked = fixture.temp.appending(path: "Real2/Group Containers", directoryHint: .isDirectory)
        let lockedGroup = locked.appending(path: "G", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lockedGroup, withIntermediateDirectories: true)
        let toLocked = try fixture.addLink("ToLocked", to: lockedGroup.path(percentEncoded: false))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        try expectRefused(toLocked.appending(path: "Archive.store"), "a link below a mode-000 folder")
    }

    /// T4 (G4). `..` after a link: `Link/../Other/Archive.store` is `Real/Group Containers/Other/Archive.store`,
    /// while the standardized path says `<temp>/Other/Archive.store`. The guard answers before anything exists;
    /// then `open` refuses and creates nothing. `..` after a name that does not exist cannot be resolved: live.
    @Test func dotDotAfterALinkIsLive() throws {
        let fixture = try GroupLink()
        let url = fixture.link.appending(path: "../Other/Archive.store")
        #expect(
            url.standardizedFileURL.path(percentEncoded: false)
                == fixture.temp.appending(path: "Other/Archive.store").path(percentEncoded: false))
        // Asserted before anything creates the store: once it exists, `standardizedFileURL` resolves the `..` itself.
        #expect(ArchiveStore.isLiveStorePath(url), "\(url.path)")
        try expectRefused(url)
        #expect(throws: ArchiveStore.LiveStorePathRefused(url: url)) {
            try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: url))
        }
        #expect(!Self.exists(fixture.groups.appending(path: "Other")), "nothing was created in the target")

        let afterMissing = fixture.temp.appending(path: "Missing/../Other/Archive.store")
        try expectRefused(afterMissing, "`..` after a name that does not exist")
    }

    /// T5. The case rule, on names that do not exist, so the answer is the same on any disk: a lower-case
    /// `group containers` component, and a lower-case `dokumentum` below the stand-in folder, whose `Dokumentum` is
    /// missing. G5 (an existing folder reached with the wrong case) is one more row; `realpath` returns the case
    /// on the disk there, so that row needs no case rule of its own.
    @Test func caseIsIgnored() throws {
        let fixture = try GroupLink()
        try expectRefused(fixture.temp.appending(path: "group containers/Sub/Archive.store"), "group containers")
        let standIn = fixture.temp.appending(path: "AppSupport", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: standIn, withIntermediateDirectories: true)
        try expectRefused(
            standIn.appending(path: "dokumentum/Dokumentum.store"),
            liveFolder: standIn.appending(path: "Dokumentum", directoryHint: .isDirectory), "the live folder")
        try FileManager.default.createDirectory(
            at: fixture.groups.appending(path: "Sub5", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try expectRefused(fixture.temp.appending(path: "real/group containers/Sub5/Archive.store"), "G5")
    }

    /// T6. The data volume's firmlink form (`/System/Volumes/Data/…`, macOS) and the `/private/var` form of a
    /// stand-in folder are the live folder, whichever way the path is written.
    @Test func theDataVolumeFormAndThePrivateFormAreLive() throws {
        let fixture = try GroupLink()
        let standIn = fixture.temp.appending(path: "AppSupport", directoryHint: .isDirectory)
        let liveFolder = standIn.appending(path: "Dokumentum", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: liveFolder, withIntermediateDirectories: true)
        let physical = Self.realPath(liveFolder)
        let privateForm = URL(filePath: physical).appending(path: "Dokumentum.store")
        try expectRefused(privateForm, liveFolder: liveFolder, "the physical form")
        #if os(macOS)
            let dataVolume = URL(filePath: "/System/Volumes/Data" + physical).appending(path: "Dokumentum.store")
            if Self.exists(URL(filePath: "/System/Volumes/Data")) {
                try expectRefused(dataVolume, liveFolder: liveFolder, "the firmlink form")
            }
        #endif
    }

    /// T7. No over-refusal: paths that only look odd are not live.
    @Test func ordinaryOddPathsAreNotLive() throws {
        let fixture = try GroupLink()
        let temp = fixture.temp
        // An own link to an own folder, and a plain store.
        let own = temp.appending(path: "Own", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let ownLink = try fixture.addLink("OwnLink", to: own.path(percentEncoded: false))
        // A link loop, a file as the parent, a folder with mode 000, a name that is too long.
        let loopA = try fixture.addLink("LoopA", to: temp.appending(path: "LoopB").path(percentEncoded: false))
        _ = try fixture.addLink("LoopB", to: loopA.path(percentEncoded: false))
        let file = temp.appending(path: "File")
        try Data().write(to: file)
        let locked = temp.appending(path: "Locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let tooLong = temp.appending(path: String(repeating: "n", count: 300) + "/Test.store")
        let urls = [
            temp.appending(path: "Test.store"), ownLink.appending(path: "Test.store"),
            loopA.appending(path: "Test.store"),
            file.appending(path: "Test.store"), locked.appending(path: "Test.store"), tooLong,
            URL(filePath: "/dev/null"),
        ]
        for url in urls {
            #expect(!ArchiveStore.isLiveStorePath(url), "\(url.path)")
            try ArchiveStore.refuseLiveStorePath(url, isRunningTests: true)
        }

        // The stand-in's siblings are not the live folder.
        let standIn = temp.appending(path: "AppSupport", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: standIn, withIntermediateDirectories: true)
        let liveFolder = standIn.appending(path: "Dokumentum", directoryHint: .isDirectory)
        for url in ["Dokumentum2/Dokumentum.store", "Dokumentum.store", "Other/Test.store"] {
            #expect(!ArchiveStore.isLiveStorePath(standIn.appending(path: url), liveFolder: liveFolder), "\(url)")
        }

        // A live folder that cannot be resolved (`..` after a name that does not exist) is compared as written: a
        // path below it is live, and no other path becomes live because of it.
        let unresolvable = temp.appending(path: "Missing/../AppSupport/Dokumentum", directoryHint: .isDirectory)
        #expect(LiveStorePath.physicalPath(unresolvable.path(percentEncoded: false)) == nil)
        #expect(
            ArchiveStore.isLiveStorePath(
                standIn.appending(path: "Dokumentum/Dokumentum.store"), liveFolder: unresolvable))
        for url in ["Dokumentum2/Dokumentum.store", "Dokumentum.store"] {
            #expect(!ArchiveStore.isLiveStorePath(standIn.appending(path: url), liveFolder: unresolvable), "\(url)")
        }
        #expect(!ArchiveStore.isLiveStorePath(temp.appending(path: "Test.store"), liveFolder: unresolvable))
    }

    /// T8. Both test helpers refuse T1's link before they create anything.
    @Test func theTestStoreHelpersRefuseALiveLink() throws {
        let fixture = try GroupLink()
        let url = fixture.storeURL
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: NSManagedObjectModel())
        #expect(throws: ArchiveStore.LiveStorePathRefused(url: url)) {
            try TestSupport.addTestStore(to: coordinator, at: url)
        }
        #expect(throws: ArchiveStore.LiveStorePathRefused(url: url)) {
            try TestSupport.openTestContainer(for: ArchiveStore.schema, migrationPlan: nil, at: url)
        }
        #expect(Self.contents(of: fixture.group).isEmpty, "nothing was created in the target")
        // A store of the test's own is opened, written and read as before.
        let own = try TestSupport.makeTemporaryDirectory().appending(path: "Own.store")
        TestSupport.keepAlive(try TestSupport.openTestContainer(for: ArchiveStore.schema, migrationPlan: nil, at: own))
        #expect(Self.exists(own))
    }

    /// T10. Outside a test run nothing is refused: every live row passes `refuseLiveStorePath` with
    /// `isRunningTests: false`, and the check of T1's link answers "absent" as for any new store.
    @Test func outsideATestRunNothingIsRefused() throws {
        let fixture = try GroupLink()
        let toGroups = try fixture.addLink("ToGroups", to: fixture.groups.path(percentEncoded: false))
        let dangling = try fixture.addLink(
            "Dangling", to: fixture.groups.appending(path: "Missing").path(percentEncoded: false))
        let urls = [
            fixture.storeURL, toGroups.appending(path: "Sub/Archive.store"), dangling.appending(path: "Archive.store"),
            fixture.link.appending(path: "../Other/Archive.store"),
            fixture.temp.appending(path: "Missing/../Other/Archive.store"),
            fixture.temp.appending(path: "group containers/Sub/Archive.store"),
        ]
        for url in urls {
            #expect(ArchiveStore.isLiveStorePath(url), "\(url.path)")
            try ArchiveStore.refuseLiveStorePath(url, isRunningTests: false)
        }
        #expect(try StoreCompatibility.check(at: fixture.storeURL, isRunningTests: false) == .absent)
        #expect(Self.contents(of: fixture.group).isEmpty, "the check created nothing")
    }

    /// `open` itself refuses a live path in a test run, before it creates a folder. The probe is an app group
    /// path under `/Shared`, which the read-only system volume cannot hold: without the guard the open fails
    /// with a file error instead, and still writes nothing.
    @Test func openRefusesALivePathInATestRun() {
        #expect(TestEnvironment.isRunningTests)
        let probe = URL(filePath: "/Shared/AppGroup/DokumentumGuardProbe/Probe.store")
        #expect(throws: ArchiveStore.LiveStorePathRefused(url: probe)) {
            try ArchiveStore.open(ArchiveStore.configuration(for: .local, at: probe))
        }
        #expect(!FileManager.default.fileExists(atPath: "/Shared"))
    }

    @Test func testStoresAreInMemoryAndNeverSynced() {
        let memory = ArchiveStore.configuration(for: .inMemory(seed: true))
        #expect(memory.isStoredInMemoryOnly)
        #expect(memory.cloudKitContainerIdentifier == nil)
    }
}
