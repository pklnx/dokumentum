#if DEBUG
    import Foundation

    /// `-UITestOpenDocument <reason>:<instanceID>` (Debug builds only; pklnx/dokumentum-legacy#13, part 2, plan §4): at launch, the request a
    /// tapped Spotlight result (`spotlight`) or reminder (`reminder`) makes. For `spotlight` it builds the same
    /// `NSUserActivity` the system hands the app and gives it to the same continuation (`SpotlightContinuation`), so
    /// `SearchSmokeTests` opens a document "from Spotlight" without the system index. One value, not two: a second bare
    /// value would be left over, and macOS opens a left-over argument as a document (`UITestApp.launchArguments`).
    enum UITestOpenDocument {
        static let argument = "-UITestOpenDocument"

        /// The reason and the document of the argument; `nil` without it, or with a value that is not
        /// `<reason>:<UUID>`.
        static func request(arguments: [String]) -> (reason: DocumentRouter.Reason, instanceID: UUID)? {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return nil
            }
            let parts = arguments[index + 1].split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let reason = DocumentRouter.Reason(rawValue: parts[0]),
                let instanceID = UUID(uuidString: parts[1])
            else { return nil }
            return (reason, instanceID)
        }

        /// Makes the argument's request, if there is one.
        @MainActor
        static func open(arguments: [String], router: DocumentRouter) {
            guard let (reason, instanceID) = request(arguments: arguments) else { return }
            switch reason {
            case .spotlight:
                SpotlightContinuation.continueActivity(SpotlightContinuation.activity(for: instanceID), router: router)
            case .reminder, .shortcut:
                router.open(instanceID, for: reason)
            }
        }
    }
#endif
