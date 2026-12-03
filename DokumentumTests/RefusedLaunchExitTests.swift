#if os(iOS)
    import DokumentumCore
    import Foundation
    import Testing
    import UIKit

    @testable import Dokumentum

    /// A refused launch that nobody can see ends at once, decided at `UIApplication.didFinishLaunchingNotification`
    /// (pklnx/dokumentum-legacy#54, PR B, C1). A private `NotificationCenter` and spies: no process ends, no real notification is used. Delivery
    /// to an observer on the main queue is synchronous when the notification is posted on the main thread, so the checks
    /// follow the post directly. That `init` calls `install`, and `install`'s defaults, are read in review.
    @MainActor
    struct RefusedLaunchExitTests {
        private final class Counter {
            var exits = 0
            var reads = 0
        }

        private static let reasons: [StoreRefused.Reason] = [.tooNew, .incompatible, .unreadable]

        /// T16. Nothing is read or ended by `install`; the notification reads protected data once and ends the process
        /// for an unreadable archive while it is unavailable, and for nothing else. Counter-proofs: exit inside
        /// `install` → the first check fails; observe `didBecomeActiveNotification` → the post does nothing; read
        /// protected data in `install` → `reads` is 1 before the post.
        @Test func theRefusedLaunchExitWaitsForDidFinishLaunching() {
            for reason in Self.reasons {
                for protectedDataAvailable in [false, true] {
                    let label = "\(reason), protected data \(protectedDataAvailable)"
                    let center = NotificationCenter()
                    let counter = Counter()
                    RefusedLaunchExit.install(
                        reason: reason, center: center,
                        protectedDataAvailable: {
                            counter.reads += 1
                            return protectedDataAvailable
                        }, exit: { counter.exits += 1 })
                    #expect(counter.exits == 0 && counter.reads == 0, "\(label): acted in install")

                    center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
                    #expect(counter.exits == 0 && counter.reads == 0, "\(label): acted on another notification")

                    center.post(name: UIApplication.didFinishLaunchingNotification, object: nil)
                    #expect(counter.reads == 1, "\(label): protected data was not read at the notification")
                    #expect(
                        counter.exits == (reason == .unreadable && !protectedDataAvailable ? 1 : 0),
                        "\(label): exits \(counter.exits)")
                }
            }
        }
    }
#endif
