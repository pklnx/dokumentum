#if DEBUG
    import DokumentumCore
    import DokumentumKit
    import Foundation

    /// The dedupe's Debug launch arguments (#32, part 3c, pklnx/dokumentum-legacy#363; plan rev 4 on #38, 1.3 and 4.5), for the device check
    /// on two devices. Release builds do not contain them: a Release launch takes `DedupeLaunch.release`,
    /// seven days and the CloudKit switch off (`DedupeGate.cloudKitAllowedInRelease`), whatever it is passed.
    /// - `-DedupeSettleMinutes <n>`: the settle in minutes instead of seven days, modelled on `-TrashRetentionMinutes`.
    ///   Only a finite number of at least one second (`minimumSettle`) counts; anything less is rejected and the launch
    ///   keeps seven days (pklnx/dokumentum-legacy#363: a settle of zero would release every group at the first import; N7 of the second review
    ///   of pklnx/dokumentum-legacy#384: a tiny positive value can add nothing to a `Date`, so it would be that zero unseen).
    /// - `-DedupeOnCloudKit`: the CloudKit switch (N20) on, so `.importGate` may delete after the settle.
    enum DedupeArguments {
        static let settleArgument = "-DedupeSettleMinutes"
        static let cloudKitArgument = "-DedupeOnCloudKit"
        /// The shortest settle the argument sets: one second.
        static let minimumSettle: TimeInterval = 1

        /// The minutes `arguments` ask for: a finite number of at least `minimumSettle` after the argument, otherwise
        /// `nil` (seven days).
        static func settleMinutes(arguments: [String]) -> Double? {
            guard let index = arguments.firstIndex(of: settleArgument), index + 1 < arguments.count,
                let minutes = Double(arguments[index + 1]), minutes.isFinite, minutes * 60 >= minimumSettle
            else { return nil }
            return minutes
        }

        /// The settle of this launch: the override in seconds, or `DedupeGate.standardSettle`.
        static func settle(arguments: [String]) -> TimeInterval {
            settleMinutes(arguments: arguments).map { $0 * 60 } ?? DedupeGate.standardSettle
        }

        /// Whether the launch turns the CloudKit switch on.
        static func cloudKitAllowed(arguments: [String]) -> Bool {
            arguments.contains(cloudKitArgument)
        }

        /// The dedupe's settings of a Debug launch.
        static func launch(
            choice: StoreChoice, opened: ArchiveStore.OpenedStore, arguments: [String], isRunningTests: Bool
        ) -> DedupeLaunch {
            DedupeLaunch(
                choice: choice, opened: opened, arguments: arguments, isRunningTests: isRunningTests,
                settle: settle(arguments: arguments), cloudKitAllowed: cloudKitAllowed(arguments: arguments))
        }
    }
#endif
