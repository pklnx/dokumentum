import Foundation

/// Which links in a document's notes open (pklnx/dokumentum-legacy#14, Q3): only web and mail links, through the user's browser or mail
/// app. Any other scheme (`file:`, `javascript:`, `data:`, a custom one, `dokumentum:`) renders as plain text, not as
/// a link. Schemes compare case-insensitively (RFC 3986, 3.1), so `JAVASCRIPT:` is refused as `javascript:` is.
public enum NoteLinks {
    /// The schemes that open, lower-case.
    public static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    /// `true` for an `http`, `https` or `mailto` link; `false` for any other scheme and for a link with none.
    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme else { return false }
        return isAllowed(scheme: scheme)
    }

    /// `true` for `http`, `https` and `mailto`, in any case.
    public static func isAllowed(scheme: String) -> Bool {
        allowedSchemes.contains(scheme.lowercased())
    }
}
