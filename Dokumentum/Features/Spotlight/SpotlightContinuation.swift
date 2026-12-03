import Foundation

/// A tapped Spotlight result (pklnx/dokumentum-legacy#13, part 2; plan §4): the system hands the app an `NSUserActivity` of type
/// `CSSearchableItemActionType` whose `userInfo` holds the item's identifier (the document's `instanceID`) under
/// `CSSearchableItemActivityIdentifier`. The two values are written out here, so this file does not import CoreSpotlight
/// (`SystemSpotlightIndex` is the only file that does); `SystemSpotlightIndexMappingTests` checks them against the
/// framework's constants. The app's Info.plists list the type in `NSUserActivityTypes` (`check-project.py`).
enum SpotlightContinuation {
    /// `CSSearchableItemActionType`.
    static let activityType = "com.apple.corespotlightitem"
    /// `CSSearchableItemActivityIdentifier`.
    static let identifierKey = "kCSSearchableItemActivityIdentifier"

    /// The `instanceID` of a Spotlight result; `nil` for another activity type, or a missing or malformed identifier.
    static func instanceID(from activity: NSUserActivity) -> UUID? {
        guard activity.activityType == activityType,
            let identifier = activity.userInfo?[identifierKey] as? String
        else { return nil }
        return UUID(uuidString: identifier)
    }

    /// Hands the result's document to the router; anything else is ignored.
    @MainActor
    static func continueActivity(_ activity: NSUserActivity, router: DocumentRouter) {
        guard let instanceID = instanceID(from: activity) else { return }
        router.open(instanceID, for: .spotlight)
    }

    /// The activity the system builds for the result of `instanceID` (`-UITestOpenDocument` and tests).
    static func activity(for instanceID: UUID) -> NSUserActivity {
        let activity = NSUserActivity(activityType: activityType)
        activity.userInfo = [identifierKey: instanceID.uuidString]
        return activity
    }
}
