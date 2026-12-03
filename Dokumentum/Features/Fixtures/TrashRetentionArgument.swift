#if DEBUG
    import DokumentumKit
    import Foundation

    /// `-TrashRetentionMinutes <n>` (Debug builds only, pklnx/dokumentum-legacy#16 part 1b): the Trash's rule in minutes instead of days, for
    /// pklnx/dokumentum-legacy#155's case T-D on two devices. A document then expires `n` minutes after its move (the library, the restore
    /// cutoff and the importer all read it), the grace is `n` minutes, so the purge time is `2n` minutes after the later
    /// of the move and this device's first sighting, and on a CloudKit store the gate needs an import that started `n`
    /// minutes after that (`TrashRetention.minutes`). Release builds do not contain it.
    enum TrashRetentionArgument {
        static let argument = "-TrashRetentionMinutes"

        /// The minutes `arguments` ask for: a positive, finite number after the argument, otherwise `nil` (30 days).
        static func minutes(arguments: [String]) -> Double? {
            guard let index = arguments.firstIndex(of: argument), index + 1 < arguments.count,
                let minutes = Double(arguments[index + 1]), minutes.isFinite, minutes > 0
            else { return nil }
            return minutes
        }

        /// The rule of this launch: the override's interval form, or the standard 30 days.
        static func retention(arguments: [String]) -> TrashRetention {
            minutes(arguments: arguments).map(TrashRetention.minutes) ?? .standard
        }
    }
#endif
