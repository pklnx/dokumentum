import Foundation

/// Why the sidebar's footer says "Sync off" (plan of pklnx/dokumentum-legacy#3, part 2; the "Sync off: <reason>" text is pklnx/dokumentum-legacy#2's P1).
/// It is derived from the store the app opened, never from a guess about the iCloud account: a CloudKit store
/// has no reason here and shows pklnx/dokumentum-legacy#31's sync status instead (`CloudSyncMonitor`). Kit's `SyncOffReason` is the other
/// half: the account's state behind a CloudKit store.
public enum StoreSyncOffReason: String, Sendable, CaseIterable {
    /// A build without the CloudKit entitlement (the unsigned Mac build): a local store.
    case noICloudAccess
    /// An in-memory store (`-UITestSeed`, `-UITestEmptyStore`): nothing is saved.
    case sampleData
    /// The build can sync, but the CloudKit store could not be opened, so the same file opened as a local
    /// store.
    case cloudKitStoreFailed
    /// The archive's file could not be opened at all, so the separate fallback store opened (`localFallback`).
    case archiveFailed

    /// The reason for the store that opened for `choice`; `nil` for a CloudKit store.
    public static func reason(choice: StoreChoice, opened: ArchiveStore.OpenedStore) -> StoreSyncOffReason? {
        switch opened {
        case .cloudKit: nil
        case .inMemory, .sampleData: .sampleData
        case .local: choice == .cloudKit ? .cloudKitStoreFailed : .noICloudAccess
        case .localFallback: .archiveFailed
        }
    }
}

/// What the library window needs to know about the store of this launch: the footer's reason, whether the
/// debug command asks before it writes, and whether the launch was refused (pklnx/dokumentum-legacy#54, PR B). Decided from the launch's
/// choice, the store that opened and the refusal, in one place the tests cover, so no call site passes a flag of
/// its own.
public struct LaunchStore: Hashable, Sendable {
    /// The launch's effective choice (`LaunchResult.choice`).
    public let choice: StoreChoice
    public let opened: ArchiveStore.OpenedStore
    /// Why the launch was refused; `nil` when a store opened. The reason only: the file to check again is the
    /// refused screen's own (`LaunchRefusal`).
    public let refusal: StoreRefused?

    public init(choice: StoreChoice, opened: ArchiveStore.OpenedStore, refusal: StoreRefused? = nil) {
        self.choice = choice
        self.opened = opened
        self.refusal = refusal
    }

    /// The footer's "Sync off" reason; `nil` for a CloudKit store, and for a refused launch, which shows no footer.
    public var syncOffReason: StoreSyncOffReason? {
        refusal == nil ? StoreSyncOffReason.reason(choice: choice, opened: opened) : nil
    }

    /// Whether "Add Sample Documents" asks first: for every store on disk, whatever opened. A CloudKit choice
    /// that fell back to `.local` still writes into the synced archive's file, and a local store is the
    /// person's real archive too. Only the in-memory stores of UI tests and screenshots are written without
    /// asking.
    public var asksBeforeAddingSampleDocuments: Bool { choice.isOnDisk }

    /// Whether anything outside the window may act on the launch's store: the backup import, the share queue, the
    /// App Intents, the Sync lab and the sample documents. `false` on a refused launch, whose throwaway store is
    /// not the archive, so none of them may run on it. The one flag for what `choice.isOnDisk` does not cover.
    public var allowsExternalWork: Bool { refusal == nil }
}
