import DokumentumCore
import Foundation

/// The words of the refused-store screen (pklnx/dokumentum-legacy#54, item 1, PR B), from the catalog, in English and German. The texts are
/// the maintainer's to approve (the PR lists them).
enum StoreRefusedText {
    static func title(_ reason: StoreRefused.Reason) -> LocalizedStringResource {
        switch reason {
        case .tooNew:
            LocalizedStringResource(
                "Dokumentum needs an update",
                comment: "Refused archive screen, title: the archive was saved by a newer version of the app.")
        case .incompatible:
            LocalizedStringResource(
                "Your archive can't be opened",
                comment: "Refused archive screen, title: the archive does not match any model this version knows.")
        case .unreadable:
            LocalizedStringResource(
                "Your archive can't be read",
                comment: "Refused archive screen, title: the archive file exists but cannot be read.")
        }
    }

    static func body(_ reason: StoreRefused.Reason) -> LocalizedStringResource {
        switch reason {
        case .tooNew:
            LocalizedStringResource(
                "Your archive was saved by a newer version of Dokumentum. This version cannot open it without losing data, so it leaves the archive untouched. Update Dokumentum to continue.",
                comment: "Refused archive screen: what to do when the archive is from a newer version.")
        case .incompatible:
            LocalizedStringResource(
                "Dokumentum could not safely read your archive, so it did not open it and changed nothing. If this keeps happening, update Dokumentum.",
                comment: "Refused archive screen: the archive does not match any model this version knows.")
        case .unreadable:
            LocalizedStringResource(
                "Dokumentum could not read your archive, so it did not open it and changed nothing.",
                comment: "Refused archive screen: the archive file exists but cannot be read.")
        }
    }

    static let tryAgain = LocalizedStringResource(
        "Try Again", comment: "Refused archive screen, button: checks the archive again.")

    static let stillUnreadable = LocalizedStringResource(
        "Your archive still can't be read.",
        comment: "Refused archive screen: shown after Try Again when the archive is still unreadable.")

    static let readyTitle = LocalizedStringResource(
        "Your archive can be opened now",
        comment: "Refused archive screen, title: Try Again found the archive readable.")

    #if os(macOS)
        static let readyBody = LocalizedStringResource(
            "Quit Dokumentum and open it again.",
            comment: "Refused archive screen on the Mac: what to do after the archive can be read again.")
        static let close = LocalizedStringResource(
            "Quit Dokumentum", comment: "Refused archive screen on the Mac, button: ends the app.")
    #else
        static let readyBody = LocalizedStringResource(
            "Close Dokumentum and open it again.",
            comment: "Refused archive screen on the iPhone: what to do after the archive can be read again.")
        static let close = LocalizedStringResource(
            "Close Dokumentum", comment: "Refused archive screen on the iPhone, button: ends the app.")
    #endif
}
