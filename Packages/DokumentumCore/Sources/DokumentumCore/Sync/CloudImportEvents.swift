import CoreData
import Foundation

/// The end of a CloudKit import, as the repair and the trash purge need it.
public struct CloudImportEvent: Sendable, Equatable {
    /// Whether the import completed without an error.
    public var succeeded: Bool
    /// When the import started (the event's `startDate`): the trash purge's gate compares it with a document's purge
    /// time (pklnx/dokumentum-legacy#16, part 1b, N2). The repair does not read it.
    public var started: Date
    /// The store the import belongs to (`CloudSyncEvent.storeIdentifier`): the purge counts only its own store's
    /// imports, and the repair counts only its own store's too, so another container in the process (the Debug
    /// `DebugSchemaInitializer`) opens no gate and sets no flag.
    public var storeIdentifier: String

    public init(succeeded: Bool, started: Date = .distantPast, storeIdentifier: String = "") {
        self.succeeded = succeeded
        self.started = started
        self.storeIdentifier = storeIdentifier
    }
}

/// The ended imports of the CloudKit mirroring, from `NSPersistentCloudKitContainer.eventChangedNotification`
/// (as the predecessor's `TagCycleRepair` observed them). A thin mapping: an `NSPersistentCloudKitContainer.Event`
/// cannot be constructed in a test, so `RepairScheduler` takes the mapped stream and its tests inject their own.
/// Whether SwiftData on 27 posts the notification is unverified until pklnx/dokumentum-legacy#2's part 4 (pklnx/dokumentum-legacy#31, run 1, step 0).
public enum CloudImportEvents {
    public static func stream(center: NotificationCenter = .default) -> AsyncStream<CloudImportEvent> {
        NotificationStream.make(name: NSPersistentCloudKitContainer.eventChangedNotification, center: center) {
            importEnd(of: $0)
        }
    }

    /// The import end a notification reports; `nil` for setup and export events, a running import, or a
    /// notification without an event. Through the plain-value mapping the sync status shares (`CloudSyncEvents`).
    public static func importEnd(of notification: Notification) -> CloudImportEvent? {
        CloudSyncEvents.event(of: notification).flatMap(importEnd(of:))
    }

    /// The filter over a mapped event.
    public static func importEnd(of event: CloudSyncEvent) -> CloudImportEvent? {
        guard event.kind == .importing, event.ended != nil else { return nil }
        return CloudImportEvent(
            succeeded: event.succeeded, started: event.started, storeIdentifier: event.storeIdentifier)
    }

    /// The filter itself, over the event's plain values: only an import that has ended counts. A setup or an
    /// export never does, or a successful export would set `hasCompletedImport` and let pass 5 revive tombstones
    /// whose end is still downloading.
    public static func importEnd(
        type: NSPersistentCloudKitContainer.EventType, startDate: Date = .distantPast, endDate: Date?,
        succeeded: Bool, storeIdentifier: String = ""
    ) -> CloudImportEvent? {
        importEnd(
            of: CloudSyncEvent(
                kind: CloudSyncEvents.kind(of: type), started: startDate, ended: endDate, succeeded: succeeded,
                storeIdentifier: storeIdentifier))
    }
}
