import Foundation

// A saved view's criteria (pklnx/dokumentum-legacy#15): the search's chips and text, stored as versioned JSON in `SavedView.filter`
// (schema V4). The frozen-enum rule applied to a structure: what this build cannot read is kept as it is, never
// rewritten, and shown for what it is.

/// The criteria of a saved view: the search's text and its chips. A view always looks in the documents that are not
/// trashed; the Trash is never part of it (pklnx/dokumentum-legacy#15, Q6).
///
/// **The stored format, version 1:** a JSON object with exactly the keys `v` (the format version, `1`), `text` (a
/// string) and `tokens` (an array of chips). A chip is an object with exactly the keys `kind` and, for a tag, a
/// correspondent or a document type, `id` (that record's `instanceID`). Kinds: `tag`, `correspondent`,
/// `documentType`, `inbox` and `favorites`. Key order and whitespace do not matter on read; `storedValue` writes the
/// keys sorted and no whitespace, so equal criteria give equal strings:
/// `{"text":"rechnung","tokens":[{"id":"…","kind":"tag"},{"kind":"favorites"}],"v":1}`.
///
/// A newer build should keep writing `v: 1` while it uses only version-1 criteria, so older builds can still read its
/// views (docs/development/data-model.md, "Data model and sync").
public struct SavedViewCriteria: Hashable, Sendable {
    /// One chip of the search field.
    public enum Token: Hashable, Sendable {
        /// The tag and every tag below it, by `instanceID`.
        case tag(UUID)
        case correspondent(UUID)
        case documentType(UUID)
        case inbox
        case favorites
    }

    /// The format version this build writes and reads.
    public static let version = 1
    /// At most this many chips are saved.
    public static let maxTokens = 20
    /// At most this many characters of text are saved.
    public static let maxTextCharacters = 500
    /// At most this many UTF-8 bytes of text are saved (pklnx/dokumentum-legacy#15, part 4; review B6 of pklnx/dokumentum-legacy#249). One grapheme cluster can hold
    /// any number of combining marks, so the character cap alone bounds no bytes: 500 clusters of 200 marks each would
    /// give a filter of about 200 KB, in every `SavedView` record and every sidebar read. German and English text stays
    /// near 1 to 1.2 bytes per character and reaches the character cap first; CJK (3 bytes) reaches this one at about
    /// 666 characters.
    public static let maxTextUTF8Bytes = 2_000

    public let text: String
    public let tokens: [Token]

    /// `nil` over a cap (`maxTokens`, `maxTextCharacters`, `maxTextUTF8Bytes`): a view is saved only within them.
    public init?(text: String, tokens: [Token]) {
        guard text.count <= Self.maxTextCharacters, text.utf8.count <= Self.maxTextUTF8Bytes,
            tokens.count <= Self.maxTokens
        else { return nil }
        self.init(reading: text, tokens: tokens)
    }

    /// What the stored string holds, caps unchecked: a stored value over a cap (from another build) narrows the view
    /// further and is read as it is.
    init(reading text: String, tokens: [Token]) {
        self.text = text
        self.tokens = tokens
    }

    /// The string to store, version 1: keys sorted, no whitespace, UUIDs upper-case.
    public var storedValue: String {
        let stored = Stored(
            v: Self.version, text: text,
            tokens: tokens.map { token in
                switch token {
                case .tag(let id): Stored.Token(id: id.uuidString, kind: Kind.tag)
                case .correspondent(let id): Stored.Token(id: id.uuidString, kind: Kind.correspondent)
                case .documentType(let id): Stored.Token(id: id.uuidString, kind: Kind.documentType)
                case .inbox: Stored.Token(id: nil, kind: Kind.inbox)
                case .favorites: Stored.Token(id: nil, kind: Kind.favorites)
                }
            })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Strings, an integer and arrays of them always encode.
        guard let data = try? encoder.encode(stored), let string = String(data: data, encoding: .utf8) else {
            preconditionFailure("the criteria could not be encoded")
        }
        return string
    }

    enum Kind {
        static let tag = "tag"
        static let correspondent = "correspondent"
        static let documentType = "documentType"
        static let inbox = "inbox"
        static let favorites = "favorites"
    }

    struct Stored: Encodable {
        struct Token: Encodable {
            // `nil` is left out (`encodeIfPresent`), so `inbox` and `favorites` have `kind` only.
            var id: String?
            var kind: String
        }

        var v: Int
        var text: String
        var tokens: [Token]
    }
}

/// A saved view's `filter` as this build reads it (pklnx/dokumentum-legacy#15). **The read rule:**
/// - `.filter`: version 1 with only the keys and kinds this build knows;
/// - `.newer`: a higher version, or a key or a chip kind this build does not know, at the top level or in a chip.
///   Otherwise a newer build's narrowing key would be ignored, and the view would show more than it asked for. Swift's
///   `Codable` ignores unknown keys, so the reader checks the key sets itself (Revision 1, N4);
/// - `.unreadable`: not JSON, not an object, a version below 1, or a required key missing or of the wrong type. `""`
///   (a record that arrived with only its other fields) is unreadable too.
///
/// When a string has both a newer part and an unreadable part, it reads as `.newer`. Reading never writes: a rename or
/// a move writes only `name` and `sortOrder`, so the stored string stays byte for byte.
public enum SavedViewFilter: Hashable, Sendable {
    case filter(SavedViewCriteria)
    case newer
    case unreadable

    static let topLevelKeys: Set<String> = ["v", "text", "tokens"]
    static let tokenKeys: Set<String> = ["kind", "id"]

    public init(storedValue: String) {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: Data(storedValue.utf8)),
            case .object(let top) = root, case .integer(let version)? = top["v"]
        else {
            self = .unreadable
            return
        }
        if version > SavedViewCriteria.version {
            self = .newer
            return
        }
        guard version == SavedViewCriteria.version else {
            self = .unreadable
            return
        }
        var isNewer = !Set(top.keys).isSubset(of: Self.topLevelKeys)
        var isUnreadable = false
        var tokens: [SavedViewCriteria.Token] = []
        if case .array(let chips)? = top["tokens"] {
            for chip in chips {
                switch Self.token(chip) {
                case .token(let token): tokens.append(token)
                case .newer: isNewer = true
                case .unreadable: isUnreadable = true
                }
            }
        } else {
            isUnreadable = true
        }
        guard case .string(let text)? = top["text"], !isNewer, !isUnreadable else {
            self = isNewer ? .newer : .unreadable
            return
        }
        self = .filter(SavedViewCriteria(reading: text, tokens: tokens))
    }

    private enum TokenReading {
        case token(SavedViewCriteria.Token)
        case newer
        case unreadable
    }

    /// One chip by the read rule: an unknown key or kind is newer, a missing or malformed field unreadable.
    private static func token(_ chip: JSONValue) -> TokenReading {
        guard case .object(let fields) = chip else { return .unreadable }
        if !Set(fields.keys).isSubset(of: tokenKeys) { return .newer }
        guard case .string(let kind)? = fields["kind"] else { return .unreadable }
        var id: UUID? {
            guard case .string(let value)? = fields["id"] else { return nil }
            return UUID(uuidString: value)
        }
        switch kind {
        case SavedViewCriteria.Kind.tag, SavedViewCriteria.Kind.correspondent, SavedViewCriteria.Kind.documentType:
            guard let id else { return .unreadable }
            switch kind {
            case SavedViewCriteria.Kind.tag: return .token(.tag(id))
            case SavedViewCriteria.Kind.correspondent: return .token(.correspondent(id))
            default: return .token(.documentType(id))
            }
        case SavedViewCriteria.Kind.inbox, SavedViewCriteria.Kind.favorites:
            // No build writes an `id` for these.
            guard fields["id"] == nil else { return .unreadable }
            return .token(kind == SavedViewCriteria.Kind.inbox ? .inbox : .favorites)
        default:
            return .newer
        }
    }
}

/// Any JSON value, so the reader sees every key (`Codable` with fixed keys would drop unknown ones). Numbers keep
/// only whether they are integers; booleans never read as numbers.
enum JSONValue: Decodable, Equatable {
    case null
    case bool(Bool)
    case integer(Int)
    case fraction
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else if (try? container.decode(Double.self)) != nil {
            self = .fraction
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }
}
