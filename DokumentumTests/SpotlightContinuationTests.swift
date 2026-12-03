import Foundation
import Testing

@testable import Dokumentum

/// Reading a tapped Spotlight result (pklnx/dokumentum-legacy#13, part 2; plan §4): the `instanceID` of a valid activity, `nil` for anything
/// else. The constants are checked against CoreSpotlight's in `SystemSpotlightIndexMappingTests`.
struct SpotlightContinuationTests {
    private static let id = UUID(uuidString: "5EED0000-0000-4000-8000-000000000008")!

    @Test func aValidActivityGivesTheInstanceID() {
        #expect(SpotlightContinuation.instanceID(from: SpotlightContinuation.activity(for: Self.id)) == Self.id)
        let lowercased = NSUserActivity(activityType: "com.apple.corespotlightitem")
        lowercased.userInfo = ["kCSSearchableItemActivityIdentifier": Self.id.uuidString.lowercased()]
        #expect(SpotlightContinuation.instanceID(from: lowercased) == Self.id)
    }

    @Test func anotherTypeOrABadIdentifierGivesNothing() {
        let otherType = NSUserActivity(activityType: "com.apple.corespotlightquery")
        otherType.userInfo = [SpotlightContinuation.identifierKey: Self.id.uuidString]
        #expect(SpotlightContinuation.instanceID(from: otherType) == nil)

        let missing = NSUserActivity(activityType: SpotlightContinuation.activityType)
        #expect(SpotlightContinuation.instanceID(from: missing) == nil)

        let malformed = NSUserActivity(activityType: SpotlightContinuation.activityType)
        malformed.userInfo = [SpotlightContinuation.identifierKey: "not-a-uuid"]
        #expect(SpotlightContinuation.instanceID(from: malformed) == nil)

        let notAString = NSUserActivity(activityType: SpotlightContinuation.activityType)
        notAString.userInfo = [SpotlightContinuation.identifierKey: 8]
        #expect(SpotlightContinuation.instanceID(from: notAString) == nil)

        let otherKey = NSUserActivity(activityType: SpotlightContinuation.activityType)
        otherKey.userInfo = ["identifier": Self.id.uuidString]
        #expect(SpotlightContinuation.instanceID(from: otherKey) == nil)
    }

    /// `-UITestOpenDocument <reason>:<instanceID>`: one value, parsed; anything else is no request.
    @Test func theUITestArgumentIsParsed() {
        let request = UITestOpenDocument.request(arguments: ["-UITestOpenDocument", "spotlight:\(Self.id.uuidString)"])
        #expect(request?.reason == .spotlight)
        #expect(request?.instanceID == Self.id)
        #expect(
            UITestOpenDocument.request(arguments: ["-UITestOpenDocument", "reminder:\(Self.id)"])?.reason == .reminder)
        #expect(UITestOpenDocument.request(arguments: ["-UITestOpenDocument", "nonsense:\(Self.id)"]) == nil)
        #expect(UITestOpenDocument.request(arguments: ["-UITestOpenDocument", "spotlight"]) == nil)
        #expect(UITestOpenDocument.request(arguments: ["-UITestOpenDocument"]) == nil)
        #expect(UITestOpenDocument.request(arguments: []) == nil)
    }

    /// The argument's Spotlight request goes through the same continuation as the system's activity.
    @Test @MainActor func theUITestArgumentMakesASpotlightRequest() {
        let router = DocumentRouter()
        UITestOpenDocument.open(arguments: ["-UITestOpenDocument", "spotlight:\(Self.id.uuidString)"], router: router)
        #expect(router.request?.instanceID == Self.id)
        #expect(router.request?.reason == .spotlight)
    }
}
