import Foundation
import SwiftData

/// Which of the two store files a refusal came from: the archive's file, or the second fallback's (pklnx/dokumentum-legacy#54, PR B). The
/// refused screen's "Try Again" checks that file again, so a refusal from the fallback file cannot loop.
public enum StoreFile: Sendable, Equatable {
    case primary
    case fallback
}

/// Why this launch shows the refused screen, and the file to check again. The URL is only for the re-check: it is
/// never logged and not part of `LaunchStore`.
public struct LaunchRefusal: Equatable, Sendable {
    public let reason: StoreRefused.Reason
    public let file: URL

    public init(reason: StoreRefused.Reason, file: URL) {
        self.reason = reason
        self.file = file
    }
}

/// What the app's launch works with once the store is opened (or refused): the container, and the choice and store
/// it actually runs on. On a refused launch the choice is `ArchiveStore.refusedLaunchChoice`, never the requested
/// one, so everything that keys on `choice.isOnDisk` stays off (pklnx/dokumentum-legacy#54, PR B).
public struct LaunchResult {
    /// The effective choice: the requested one when a store opened, `ArchiveStore.refusedLaunchChoice` when refused.
    public let choice: StoreChoice
    public let opened: ArchiveStore.OpenedStore
    public let container: ModelContainer
    /// `nil` when a store opened.
    public let refusal: LaunchRefusal?
    /// This launch's second fallback file; absent for in-memory and refused launches.
    public let fallbackURL: URL?

    public init(
        choice: StoreChoice, opened: ArchiveStore.OpenedStore, container: ModelContainer, refusal: LaunchRefusal?,
        fallbackURL: URL? = nil
    ) {
        self.choice = choice
        self.opened = opened
        self.container = container
        self.refusal = refusal
        self.fallbackURL = fallbackURL
    }
}

/// What a refused launch does in the background (pklnx/dokumentum-legacy#54, PR B): the pure rule, so Linux tests can run it.
public enum LaunchRefusalPolicy {
    /// Whether the process ends at once: only an `unreadable` refusal while protected data is unavailable. That is the
    /// store of a device that has not been unlocked since it started; waiting does not change `tooNew` or
    /// `incompatible`, and an idle process does no harm there.
    public static func endsAtOnce(reason: StoreRefused.Reason, protectedDataAvailable: Bool) -> Bool {
        reason == .unreadable && !protectedDataAvailable
    }
}
