import DokumentumKit
import Foundation
import Testing

/// `SavedViewFilter` and `SavedViewCriteria` (pklnx/dokumentum-legacy#15, part 1 of pklnx/dokumentum-legacy#14/pklnx/dokumentum-legacy#15): the stored format version 1 and its read rule.
/// What this build cannot read is `.newer` (a higher version, an unknown key or chip kind) or `.unreadable`, and is
/// never turned back into a string: only `SavedViewCriteria` writes one.
struct SavedViewFilterTests {
    static let tag = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    static let correspondent = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    static let type = UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF")!

    static func criteria(_ text: String, _ tokens: [SavedViewCriteria.Token]) throws -> SavedViewCriteria {
        try #require(SavedViewCriteria(text: text, tokens: tokens))
    }

    @Test func criteriaRoundTripThroughTheirStoredValue() throws {
        let cases = [
            try Self.criteria("rechnung 2024", [.tag(Self.tag), .favorites]),
            try Self.criteria("", [.correspondent(Self.correspondent), .documentType(Self.type), .inbox]),
            try Self.criteria("„Müller“ \\ \"quoted\" / tab\tnew\nline", []),
            try Self.criteria("", []),
        ]
        for criteria in cases {
            #expect(SavedViewFilter(storedValue: criteria.storedValue) == .filter(criteria), "\(criteria.storedValue)")
        }
    }

    /// The writer's output is stable: keys sorted, no whitespace, upper-case UUIDs, so equal criteria give equal
    /// strings on every device and build.
    @Test func theWritersOutputIsStable() throws {
        let criteria = try Self.criteria("rechnung", [.tag(Self.tag), .inbox, .favorites])
        #expect(
            criteria.storedValue
                == #"{"text":"rechnung","tokens":[{"id":"11111111-2222-3333-4444-555555555555","kind":"tag"},"#
                + #"{"kind":"inbox"},{"kind":"favorites"}],"v":1}"#)
        #expect(try Self.criteria("", []).storedValue == #"{"text":"","tokens":[],"v":1}"#)
        #expect(
            try Self.criteria("a/b", [.correspondent(Self.correspondent), .documentType(Self.type)]).storedValue
                == #"{"text":"a/b","tokens":[{"id":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE","kind":"correspondent"},"#
                + #"{"id":"01234567-89AB-CDEF-0123-456789ABCDEF","kind":"documentType"}],"v":1}"#)
    }

    /// Key order and whitespace do not matter on read, and a lower-case UUID reads as the same record.
    @Test func keyOrderAndWhitespaceDoNotMatterOnRead() throws {
        let expected = SavedViewFilter.filter(try Self.criteria("strom", [.tag(Self.tag), .inbox]))
        for stored in [
            #"{"v":1,"tokens":[{"kind":"tag","id":"11111111-2222-3333-4444-555555555555"},{"kind":"inbox"}],"text":"strom"}"#,
            "{\n  \"text\" : \"strom\",\n  \"v\" : 1,\n  \"tokens\" : [\n    { \"id\" : \"11111111-2222-3333-4444-555555555555\", \"kind\" : \"tag\" },\n    { \"kind\" : \"inbox\" }\n  ]\n}",
        ] {
            #expect(SavedViewFilter(storedValue: stored) == expected, "\(stored)")
        }
        #expect(
            SavedViewFilter(
                storedValue:
                    #"{"v":1,"text":"","tokens":[{"kind":"correspondent","id":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"}]}"#
            )
                == .filter(try Self.criteria("", [.correspondent(Self.correspondent)])))
    }

    /// A higher version reads as `.newer`, whatever else it holds: a newer build may change the whole format.
    @Test func aHigherVersionReadsAsNewer() {
        for stored in [
            #"{"v":2,"text":"","tokens":[]}"#, #"{"v":2}"#, #"{"v":3,"criteria":{"all":[]}}"#,
            #"{"v":2,"text":5,"tokens":"x"}"#,
        ] {
            #expect(SavedViewFilter(storedValue: stored) == .newer, "\(stored)")
        }
    }

    /// An unknown chip kind, an unknown top-level key and an unknown key in a chip read as `.newer` (Revision 1, N4):
    /// ignoring them could make the view show more than it asked for.
    @Test func anUnknownKindOrKeyReadsAsNewer() {
        for stored in [
            #"{"v":1,"text":"","tokens":[{"kind":"starred"}]}"#,
            #"{"v":1,"text":"","tokens":[{"kind":"tag","id":"11111111-2222-3333-4444-555555555555"},{"kind":"dateRange","from":"2024"}]}"#,
            #"{"v":1,"text":"","tokens":[],"until":"2025-01-01"}"#,
            #"{"v":1,"text":"","tokens":[{"kind":"tag","id":"11111111-2222-3333-4444-555555555555","exclude":true}]}"#,
            #"{"v":1,"tokens":[{"kind":"inbox","negated":true}]}"#,
        ] {
            #expect(SavedViewFilter(storedValue: stored) == .newer, "\(stored)")
        }
    }

    @Test func whatCannotBeReadIsUnreadable() {
        for stored in [
            "", "garbage", "{", "[]", "1", "null", #""text""#, #"{}"#, #"{"v":0,"text":"","tokens":[]}"#,
            #"{"v":-1,"text":"","tokens":[]}"#, #"{"v":"1","text":"","tokens":[]}"#,
            #"{"v":true,"text":"","tokens":[]}"#,
            #"{"v":1.5,"text":"","tokens":[]}"#, #"{"v":1,"text":""}"#, #"{"v":1,"tokens":[]}"#,
            #"{"v":1,"text":null,"tokens":[]}"#, #"{"v":1,"text":"","tokens":{}}"#, #"{"v":1,"text":"","tokens":[1]}"#,
            #"{"v":1,"text":"","tokens":[{"id":"11111111-2222-3333-4444-555555555555"}]}"#,
            #"{"v":1,"text":"","tokens":[{"kind":"tag"}]}"#,
            #"{"v":1,"text":"","tokens":[{"kind":"tag","id":"nope"}]}"#,
            #"{"v":1,"text":"","tokens":[{"kind":"correspondent","id":7}]}"#,
            #"{"v":1,"text":"","tokens":[{"kind":"inbox","id":"11111111-2222-3333-4444-555555555555"}]}"#,
            #"{"v":1,"text":"","tokens":[{"kind":5}]}"#,
        ] {
            #expect(SavedViewFilter(storedValue: stored) == .unreadable, "\(stored)")
        }
    }

    /// At most 20 chips and 500 characters are saved; a stored value over a cap (another build) still reads, as it is.
    @Test func theCapsBoundWhatIsSavedNotWhatIsRead() throws {
        let twenty = Array(repeating: SavedViewCriteria.Token.inbox, count: 20)
        let text = String(repeating: "ü", count: 500)
        let atCaps = try Self.criteria(text, twenty)
        #expect(SavedViewFilter(storedValue: atCaps.storedValue) == .filter(atCaps))
        #expect(SavedViewCriteria(text: text + "ü", tokens: []) == nil)
        #expect(SavedViewCriteria(text: "", tokens: twenty + [.favorites]) == nil)

        let chips = Array(repeating: #"{"kind":"favorites"}"#, count: 21).joined(separator: ",")
        let stored = #"{"v":1,"text":"\#(String(repeating: "a", count: 501))","tokens":[\#(chips)]}"#
        guard case .filter(let read) = SavedViewFilter(storedValue: stored) else {
            Issue.record("a value over the caps did not read")
            return
        }
        #expect(read.tokens.count == 21 && read.text.count == 501)
    }
}
