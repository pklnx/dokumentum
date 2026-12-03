#if os(iOS)
    import DokumentumCore
    import Foundation
    import UIKit

    /// Ends a refused launch at once when nobody can see it (pklnx/dokumentum-legacy#54, item 1, PR B; maintainer decision 4): a launch that
    /// finds the archive `unreadable` while protected data is unavailable, which is a launch in the background before the
    /// first unlock after a restart. The process exits with status 0 (no crash report), so the next launch, after the
    /// unlock, opens the store.
    ///
    /// The decision is taken at `UIApplication.didFinishLaunchingNotification`, not in `DokumentumApp.init`: there
    /// `UIApplication.shared` is nil and the application state reads `.active`, and at the notification a foreground launch
    /// reads `.background` too, so the state cannot tell the launches apart; protected data can. What runs before the
    /// exit is `init` alone, on the throwaway store with every subsystem off (`docs/development/data-model.md`, "The
    /// downgrade guard").
    ///
    /// `.tooNew` and `.incompatible` never exit: waiting does not change them, and an idle process does no harm.
    enum RefusedLaunchExit {
        /// Adds one observer for the notification, which stays registered (the notification is posted once per process).
        /// Nothing is read or ended before it is posted.
        /// - Parameters:
        ///   - reason: why the launch was refused.
        ///   - center: where the notification is posted; a private one in tests.
        ///   - protectedDataAvailable: read at the notification, never earlier.
        ///   - exit: ends the process; a spy in tests.
        @MainActor
        static func install(
            reason: StoreRefused.Reason, center: NotificationCenter = .default,
            protectedDataAvailable: @escaping @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
            exit: @escaping @MainActor () -> Void = { Foundation.exit(0) }
        ) {
            center.addObserver(forName: UIApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let available = protectedDataAvailable()
                    let endsAtOnce = LaunchRefusalPolicy.endsAtOnce(reason: reason, protectedDataAvailable: available)
                    Log.store.notice(
                        """
                        Refused launch: \(reason.rawValue, privacy: .public), \
                        protected data \(available ? "yes" : "no", privacy: .public), \
                        \(endsAtOnce ? "exiting" : "screen", privacy: .public)
                        """)
                    if endsAtOnce { exit() }
                }
            }
        }
    }
#endif
