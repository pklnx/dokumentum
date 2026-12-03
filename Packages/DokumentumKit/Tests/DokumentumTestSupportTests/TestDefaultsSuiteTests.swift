import Foundation
import Testing

@testable import DokumentumTestSupport

/// The defaults-suite helper (pklnx/dokumentum-legacy#387). macOS only: on iOS the simulator's container is thrown away with the
/// simulator, and on Linux `UserDefaults` keeps suites in memory only, so there is no plist to check.
#if os(macOS)
    struct TestDefaultsSuiteTests {
        /// `remove()` clears the domain's values like `removePersistentDomain` alone, and also takes the suite's
        /// plist out of the Preferences folder, which that call leaves behind. `cfprefsd` writes the plist when
        /// it likes: it may come late or not at all, so the test does not wait for it (pklnx/dokumentum-legacy#462). If no file is at
        /// `plistURL` after the `set`, the test writes the file `cfprefsd` would have written, a binary plist
        /// with the suite's one key. The first check pins the premise, that a suite that was written to has a
        /// file at `plistURL`; the last pins that `remove()` takes it away.
        @Test func removalTakesTheSuitesPlistFileToo() throws {
            let suite = TestDefaultsSuite(topic: "Probe")
            let defaults = try #require(UserDefaults(suiteName: suite.name))
            defaults.set(true, forKey: "probe")
            if !FileManager.default.fileExists(atPath: suite.plistURL.path) {
                let standIn = try PropertyListSerialization.data(
                    fromPropertyList: ["probe": true], format: .binary, options: 0)
                try standIn.write(to: suite.plistURL)
            }
            #expect(
                FileManager.default.fileExists(atPath: suite.plistURL.path),
                "the suite has no plist: the premise of this test is gone")

            suite.remove()

            #expect(
                !FileManager.default.fileExists(atPath: suite.plistURL.path),
                "the suite's plist stayed in the Preferences folder")
        }

        /// `remove()` also hands the suite to the shared registry, and the first removal installs the exit
        /// hook (review B1): without the registration the hook's deletions would silently stop, and without
        /// the hook nothing would run them.
        @Test func removalRegistersTheSuiteAndInstallsTheExitHook() {
            let suite = TestDefaultsSuite(topic: "Probe")

            suite.remove()

            #expect(RemovedSuitePlists.shared.names.contains(suite.name), "remove() did not register the suite")
            #expect(RemovedSuitePlists.shared.hasInstalledExitHook, "the exit hook was never installed")
        }

        /// A plist that came back after the removal — `cfprefsd` writes the empty state of a removed suite up to
        /// about fifteen seconds later, so the file can reappear after the deletion — is deleted once more when
        /// the process ends, by the exit hook `RemovedSuitePlists.removeAll()`. A registry of its own stands in
        /// for `shared`, so this test cannot clear what another test registered.
        @Test func theExitHookDeletesAFileThatCameBackAfterTheRemoval() throws {
            let suite = TestDefaultsSuite(topic: "Probe")
            defer { try? FileManager.default.removeItem(at: suite.plistURL) }
            let plists = RemovedSuitePlists()
            plists.register(suite.name)
            try Data().write(to: suite.plistURL)
            #expect(FileManager.default.fileExists(atPath: suite.plistURL.path))

            plists.removeAll()

            #expect(
                !FileManager.default.fileExists(atPath: suite.plistURL.path),
                "the exit hook left the returned file")
        }

        /// Only a name of a suite this module made — the prefix, a topic, `-`, a UUID, and no path in it —
        /// reaches the deletion (review N3): the exit hook deletes files by name alone, so a registered name
        /// without them is skipped, and its file stays.
        @Test func aNameThatIsNotASuiteOfThisModuleIsNotDeleted() throws {
            let suite = TestDefaultsSuite(topic: "Probe")
            #expect(TestDefaultsSuite.isOwnSuiteName(suite.name))
            #expect(!TestDefaultsSuite.isOwnSuiteName("DokumentumTests-not-a-suite"))
            #expect(!TestDefaultsSuite.isOwnSuiteName("Other-\(UUID().uuidString)"))
            #expect(!TestDefaultsSuite.isOwnSuiteName("DokumentumTests/Path/\(UUID().uuidString)"))
            // `DokumentumTests-a/b-<UUID>` passes the prefix and the UUID rules; only the `/` rule
            // refuses it (delta review N1), so this expect pins that rule alone.
            #expect(!TestDefaultsSuite.isOwnSuiteName("DokumentumTests-a/b-\(UUID().uuidString)"))

            // End to end: a registered foreign name's file survives `removeAll()`. The name carries a
            // short random part, so two test processes never collide on its file (delta review N3),
            // and no UUID, so it still fails the suffix rule.
            let plists = RemovedSuitePlists()
            let foreign = "DokumentumTests-not-a-suite-\(Int.random(in: 100_000...999_999))"
            #expect(!TestDefaultsSuite.isOwnSuiteName(foreign))
            plists.register(foreign)
            let url = FileManager.default.homeDirectoryForCurrentUser
                .appending(path: "Library/Preferences/\(foreign).plist")
            defer { try? FileManager.default.removeItem(at: url) }
            try Data().write(to: url)
            #expect(FileManager.default.fileExists(atPath: url.path))

            plists.removeAll()

            #expect(FileManager.default.fileExists(atPath: url.path), "a foreign name's plist was deleted")
        }

        /// The janitor runs once per process, at the first `TestDefaultsSuite` use (pklnx/dokumentum-legacy#397): whichever test
        /// makes this process's first suite, by the time this test makes one the sweep has been claimed.
        /// A wiring no test pins is wiring a break can silently drop (the lesson of review B1 in pklnx/dokumentum-legacy#392).
        @Test func theFirstSuiteUseRunsTheJanitor() {
            _ = TestDefaultsSuite(topic: "Probe")

            #expect(SuitePlistJanitor.shared.hasClaimed, "no suite use of this process ran the janitor")
        }

        /// A temporary folder of the test's own, standing in for ~/Library/Preferences: no test of the
        /// janitor ever sweeps the real folder.
        private func makeFolder() throws -> URL {
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "DokumentumTests-janitor-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }

        private func write(_ name: String, in folder: URL, age: TimeInterval) throws -> URL {
            let url = folder.appending(path: "\(name).plist")
            try Data().write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }

        /// The janitor takes a plist older than its age limit whose name is a suite of this module, and
        /// leaves one that fails the name check, however old: it deletes only this module's own files, each
        /// by its exact path. The foreign name carries a short random part, so it cannot collide, and no
        /// UUID, so it still fails the suffix rule.
        @Test func theJanitorDeletesOldSuitesPlistsOnly() throws {
            let folder = try makeFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let old = SuitePlistJanitor.ageLimit + 60
            let ownName = TestDefaultsSuite(topic: "Probe").name
            let own = try write(ownName, in: folder, age: old)
            let foreign = "DokumentumTests-not-a-suite-\(Int.random(in: 100_000...999_999))"
            #expect(!TestDefaultsSuite.isOwnSuiteName(foreign))
            let foreignURL = try write(foreign, in: folder, age: old)

            SuitePlistJanitor(folder: folder).sweep()

            #expect(!FileManager.default.fileExists(atPath: own.path), "the janitor left an old suite's plist behind")
            #expect(
                FileManager.default.fileExists(atPath: foreignURL.path),
                "the janitor deleted a plist that is not a suite of this module")
        }

        /// A janitor's first `sweepOnce` deletes an old own plist; a second call does nothing, whatever was
        /// written since, because the once-claim is spent (pklnx/dokumentum-legacy#397, review B1).
        @Test func theFirstSweepOnceDeletesAndTheSecondDoesNothing() throws {
            let folder = try makeFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let old = SuitePlistJanitor.ageLimit + 60
            let first = try write("DokumentumTests-Probe-\(UUID().uuidString)", in: folder, age: old)
            let janitor = SuitePlistJanitor(folder: folder)

            janitor.sweepOnce(environment: [:])

            #expect(!FileManager.default.fileExists(atPath: first.path), "sweepOnce deleted nothing")
            #expect(janitor.hasClaimed)
            let second = try write("DokumentumTests-Probe-\(UUID().uuidString)", in: folder, age: old)

            janitor.sweepOnce(environment: [:])

            #expect(FileManager.default.fileExists(atPath: second.path), "a second sweepOnce swept again")
        }

        /// With the variable at `0` the sweep does nothing, but the claim is made.
        @Test func theSwitchAtZeroSweepsNothing() throws {
            let folder = try makeFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let old = try write(
                "DokumentumTests-Probe-\(UUID().uuidString)", in: folder, age: SuitePlistJanitor.ageLimit + 60)
            let janitor = SuitePlistJanitor(folder: folder)

            janitor.sweepOnce(environment: [SuitePlistJanitor.disableVariable: "0"])

            #expect(FileManager.default.fileExists(atPath: old.path), "the switch at 0 did not stop the sweep")
            #expect(janitor.hasClaimed)
        }

        /// The janitor a suite use claims is the one on `~/Library/Preferences`.
        @Test func theSharedJanitorSweepsThePreferencesFolder() {
            let preferences = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences")

            #expect(SuitePlistJanitor.shared.folder.standardizedFileURL == preferences.standardizedFileURL)
        }

        /// Only regular files go: a directory with a suite's name stays, with what is in it (review N1).
        @Test func aDirectoryWithASuitesNameStays() throws {
            let folder = try makeFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let directory = folder.appending(path: "DokumentumTests-Probe-\(UUID().uuidString).plist")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let inside = directory.appending(path: "inside")
            try Data().write(to: inside)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-SuitePlistJanitor.ageLimit - 60)],
                ofItemAtPath: directory.path)

            SuitePlistJanitor(folder: folder).sweep()

            #expect(FileManager.default.fileExists(atPath: inside.path), "the janitor deleted a directory")
        }

        /// A fresh plist stays: a test process may still be running with it, so the janitor never takes a
        /// file younger than its age limit.
        @Test func theJanitorKeepsFreshPlists() throws {
            let folder = try makeFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = try write(TestDefaultsSuite(topic: "Probe").name, in: folder, age: 0)

            SuitePlistJanitor(folder: folder).sweep()

            #expect(
                FileManager.default.fileExists(atPath: url.path),
                "the janitor took a fresh plist, one a parallel process may still be using")
        }

        /// The pass over the real folder is on unless the environment variable is `0`: nothing else, not
        /// even another falsy-looking value, switches it off.
        @Test func theRealFolderPassIsOnUnlessTheVariableIsZero() {
            let name = SuitePlistJanitor.disableVariable
            #expect(name == "DOKUMENTUM_PLIST_JANITOR")
            #expect(!SuitePlistJanitor.isDisabled(in: [:]))
            #expect(!SuitePlistJanitor.isDisabled(in: [name: "1"]))
            #expect(!SuitePlistJanitor.isDisabled(in: [name: "false"]))
            #expect(SuitePlistJanitor.isDisabled(in: [name: "0"]))
        }
    }
#endif
