import DokumentumCore
import DokumentumKit
import Foundation
import Testing

@testable import Dokumentum

#if DEBUG
    /// The dedupe's Debug launch arguments (pklnx/dokumentum-legacy#363): `-DedupeSettleMinutes <n>` and `-DedupeOnCloudKit`. Release builds do
    /// not contain the type; they take `DedupeLaunch.release`, whose switch `DedupeLaunchTests` pins in Core.
    struct DedupeArgumentsTests {
        @Test func aPositiveNumberOfMinutesIsTheSettle() {
            #expect(DedupeArguments.settleMinutes(arguments: ["app", "-DedupeSettleMinutes", "10"]) == 10)
            #expect(DedupeArguments.settle(arguments: ["-DedupeSettleMinutes", "0.5"]) == 30)
        }

        /// Zero or less, or anything that is not a finite number, keeps seven days (pklnx/dokumentum-legacy#363: a settle of zero would release
        /// every group at the first import). *Counter-proof:* accepting zero fails the `"0"` case.
        @Test func anythingElseKeepsSevenDays() {
            for arguments in [
                [], ["app"], ["-DedupeSettleMinutes"], ["-DedupeSettleMinutes", "0"], ["-DedupeSettleMinutes", "-5"],
                ["-DedupeSettleMinutes", "YES"], ["-DedupeSettleMinutes", "inf"], ["-DedupeSettleMinutes", "nan"],
                ["-OtherArgument", "2"],
            ] {
                #expect(DedupeArguments.settleMinutes(arguments: arguments) == nil, "\(arguments)")
                #expect(DedupeArguments.settle(arguments: arguments) == DedupeGate.standardSettle, "\(arguments)")
            }
        }

        /// A tiny positive value is rejected too: below one second a settle can add nothing to a `Date` near now, so it
        /// would be the zero settle unseen (N7 of the second review of pklnx/dokumentum-legacy#384). One second and more counts.
        /// *Counter-proof:* accepting every positive number fails the `"0.01"` and `"1e-12"` cases.
        @Test func lessThanOneSecondKeepsSevenDays() {
            for minutes in ["0.01", "1e-12", "4.9e-324"] {
                let arguments = ["app", "-DedupeSettleMinutes", minutes]
                #expect(DedupeArguments.settleMinutes(arguments: arguments) == nil, "\(minutes)")
                #expect(DedupeArguments.settle(arguments: arguments) == DedupeGate.standardSettle, "\(minutes)")
            }
            #expect(DedupeArguments.settleMinutes(arguments: ["app", "-DedupeSettleMinutes", "0.02"]) == 0.02)
            let now = Date(timeIntervalSinceReferenceDate: 840_000_000)
            #expect(now.addingTimeInterval(1e-12 * 60) == now, "the value that is rejected adds nothing to a date")
        }

        @Test func theCloudKitSwitchNeedsItsArgument() {
            #expect(DedupeArguments.cloudKitAllowed(arguments: ["app", "-DedupeOnCloudKit"]))
            #expect(!DedupeArguments.cloudKitAllowed(arguments: ["app"]))
            #expect(!DedupeArguments.cloudKitAllowed(arguments: ["app", "-DedupeOnCloudKitX"]))
        }

        /// A Debug launch's settings: the mode from `TrashPurgeMode.decide` (a `-UITest*` launch on disk has none, so
        /// `.never`), the settle and the switch from the arguments.
        @Test func theLaunchTakesTheModeOfTheTableAndTheArguments() {
            let cloudKit = DedupeArguments.launch(
                choice: .cloudKit, opened: .cloudKit,
                arguments: ["app", "-DedupeOnCloudKit", "-DedupeSettleMinutes", "10"], isRunningTests: false)
            #expect(
                cloudKit == DedupeLaunch(decided: .importGate, settle: 600, cloudKitAllowed: true, holdsRelink: false))
            let uiTest = DedupeArguments.launch(
                choice: .local, opened: .local, arguments: ["app", "-UITestLocalStore", "YES"], isRunningTests: false)
            #expect(uiTest.decided == nil)
            #expect(uiTest.mode == .never)
            #expect(!uiTest.keepsSightings)
            #expect(!uiTest.holdsRelink)
            #expect(!cloudKit.holdsRelink)
            // On the Debug path too (pklnx/dokumentum-legacy#416), pass 4 holds on the synced file whose mode is not `.importGate`: a CloudKit
            // choice opened locally, and a `-UITest*` argument that leaves the CloudKit choice on the synced file.
            // `-UITestLocalStore` (choice `.local`, `uiTest` above) does not. *Counter-proof:* the hold from
            // `decided == .never` (before B1 of the second review of pklnx/dokumentum-legacy#417) fails the `-UITestToday` line.
            let openedLocally = DedupeArguments.launch(
                choice: .cloudKit, opened: .local, arguments: ["app"], isRunningTests: false)
            #expect(openedLocally.mode == .never)
            #expect(openedLocally.holdsRelink)
            let uiTestArguments = ["app", "-UITestToday", "YES"]
            let uiTestOnTheSyncedFile = DedupeArguments.launch(
                choice: .cloudKit, opened: .cloudKit, arguments: uiTestArguments, isRunningTests: false)
            #expect(uiTestOnTheSyncedFile.decided == nil)
            #expect(uiTestOnTheSyncedFile.holdsRelink)
        }
    }
#endif
