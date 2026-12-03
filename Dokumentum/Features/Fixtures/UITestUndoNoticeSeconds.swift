#if DEBUG
    import Foundation

    /// `-UITestUndoNoticeSeconds <n>` (Debug builds only; pklnx/dokumentum-legacy#16, part 2): the undo notice's time in seconds for this
    /// launch. Without it, a `-UITest*` launch keeps the notice until it is closed (`TrashUndoNoticeTiming.launch`), so
    /// a UI test never races the 8 seconds. A value that is not a whole number from 1 to 600 is ignored.
    enum UITestUndoNoticeSeconds {
        static let argument = "-UITestUndoNoticeSeconds"

        static func seconds(arguments: [String]) -> Int? {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1),
                let seconds = Int(arguments[index + 1]), (1...600).contains(seconds)
            else { return nil }
            return seconds
        }

        /// Whether any argument is a UI-test argument (`-UITest…`), `-UITestLocalStore` included.
        static func isUITestLaunch(arguments: [String]) -> Bool {
            arguments.contains { $0.hasPrefix("-UITest") }
        }
    }
#endif
