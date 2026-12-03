#if DEBUG
    import Foundation

    /// `-UITestSpotlightUnavailable YES` (Debug builds only; pklnx/dokumentum-legacy#13, part 2, review B N5 of pklnx/dokumentum-legacy#231): the launch's in-memory
    /// Spotlight index reports a device that cannot index, so `LibrarySmokeTests` sees the settings' disabled switch and
    /// its note. Without it the in-memory index can index.
    enum UITestSpotlightUnavailable {
        static let argument = "-UITestSpotlightUnavailable"

        static func isOn(arguments: [String]) -> Bool {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return false
            }
            return arguments[index + 1] == "YES"
        }
    }
#endif
