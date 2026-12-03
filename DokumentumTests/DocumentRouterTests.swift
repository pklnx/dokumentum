import Foundation
import Testing

@testable import Dokumentum

/// The router of documents opened from outside the library (pklnx/dokumentum-legacy#13, part 2; pklnx/dokumentum-legacy#12's reminder router, generalised, plan §4,
/// T9): pklnx/dokumentum-legacy#12's cases, now with the reason, and a Spotlight result's.
@MainActor
struct DocumentRouterTests {
    private static let waterBill = FixtureCatalog.documentID(3)
    private static let carInsurance = FixtureCatalog.documentID(7)
    private static let golfInspection = FixtureCatalog.documentID(8)

    /// A request goes to the window that was active last; with none open, a window opens and takes it (pklnx/dokumentum-legacy#12's test).
    @Test func aRequestGoesToTheLastActiveWindow() {
        let router = DocumentRouter()
        var opened = 0
        router.openWindow = { opened += 1 }
        let first = UUID()
        let second = UUID()
        router.register(first)
        router.register(second)
        router.windowBecameActive(first)
        router.open(Self.waterBill, for: .reminder)
        #expect(router.take(for: second) == nil)
        #expect(router.take(for: first)?.instanceID == Self.waterBill)
        #expect(router.take(for: first) == nil, "taken once")
        #expect(opened == 0)

        router.unregister(first)
        router.unregister(second)
        router.open(Self.carInsurance, for: .reminder)
        #expect(opened == 1)
        let new = UUID()
        router.register(new)
        #expect(router.take(for: new)?.instanceID == Self.carInsurance)
    }

    /// The request carries its reason, so the window selects the list by it.
    @Test func aRequestCarriesItsReason() {
        let router = DocumentRouter()
        let window = UUID()
        router.register(window)
        for reason in [DocumentRouter.Reason.reminder, .spotlight, .shortcut] {
            router.open(Self.golfInspection, for: reason)
            let request = router.take(for: window)
            #expect(request?.reason == reason)
            #expect(request?.instanceID == Self.golfInspection)
        }
    }

    /// A Spotlight result on a cold start (no window yet, and none to open): the request waits until the first window
    /// registers, which takes it.
    @Test func aSpotlightResultOnAColdStartWaitsForTheFirstWindow() {
        let router = DocumentRouter()
        SpotlightContinuation.continueActivity(SpotlightContinuation.activity(for: Self.golfInspection), router: router)
        #expect(router.request?.reason == .spotlight)
        let window = UUID()
        router.register(window)
        let request = router.take(for: window)
        #expect(request?.instanceID == Self.golfInspection)
        #expect(request?.reason == .spotlight)
    }

    /// With windows open, the active one takes a Spotlight result and no window opens; with none open, the Mac opens
    /// one.
    @Test func theActiveWindowTakesASpotlightResultAndNoneOpens() {
        let router = DocumentRouter()
        var opened = 0
        router.openWindow = { opened += 1 }
        let back = UUID()
        let front = UUID()
        router.register(back)
        router.register(front)
        router.open(Self.golfInspection, for: .spotlight)
        #expect(opened == 0)
        #expect(router.take(for: back) == nil)
        #expect(router.take(for: front)?.reason == .spotlight)
        router.unregister(back)
        router.unregister(front)
        router.open(Self.golfInspection, for: .spotlight)
        #expect(opened == 1)
    }
}
