import DokumentumKit
import Testing

/// `SerialNumber` (pklnx/dokumentum-legacy#14, part 1): the range 1…999,999, the read rule of the stored `Int` (`0` and out of range read as
/// none), the label "ASN 42", the search forms and the parsing of what a user types.
struct SerialNumberTests {
    @Test func theRangeIsOneToNineHundredNinetyNineThousandNineHundredNinetyNine() throws {
        #expect(SerialNumber.range == 1...999_999)
        #expect(SerialNumber.noneStoredValue == 0)
        #expect(try #require(SerialNumber(1)).value == 1)
        #expect(try #require(SerialNumber(999_999)).value == 999_999)
        #expect(SerialNumber(0) == nil)
        #expect(SerialNumber(1_000_000) == nil)
    }

    /// The read rule: `0` is none, and a value outside the range reads as none too, never as a nearby number. The
    /// stored value is only read: a number round-trips unchanged, and none has no stored value to write back.
    @Test func theReadRuleReadsOutOfRangeValuesAsNone() throws {
        for stored in [0, -1, -42, 1_000_000, 5_000_000, Int.max, Int.min] {
            #expect(SerialNumber(storedValue: stored) == nil, "\(stored)")
        }
        for stored in [1, 42, 999_999] {
            let number = try #require(SerialNumber(storedValue: stored), "\(stored)")
            #expect(number.storedValue == stored)
        }
    }

    @Test func theLabelAndTheSearchForms() throws {
        let number = try #require(SerialNumber(42))
        #expect(number.label == "ASN 42")
        #expect(number.searchForms == ["ASN 42", "ASN42"])
        #expect(number.description == "42")
        #expect(try #require(SerialNumber(999_999)).label == "ASN 999999")
        #expect(try #require(SerialNumber(7)) < number)
    }

    @Test func aTypedNumberReadsWithOrWithoutItsPrefix() {
        for query in [
            "42", "0042", "000042", "ASN 42", "asn42", "ASN42", "Asn 0042", " 42 ", "ASN  42", "\t42\n", "ASN 42 ",
        ] {
            #expect(SerialNumber(query: query)?.value == 42, "\(query)")
        }
        #expect(SerialNumber(query: "999999")?.value == 999_999)
        #expect(SerialNumber(query: "1")?.value == 1)
    }

    @Test func whatIsNotANumberReadsAsNone() {
        for query in [
            "", " ", "4 2", "42a", "a42", "-42", "+42", "4.2", "4,2", "ASN", "ASN ", "ASN-42", "0", "000",
            "1000000", "99999999999999999999999", "４２", "٤٢", "ASNASN 42", "AS 42", "SN 42",
        ] {
            #expect(SerialNumber(query: query) == nil, "\(query)")
        }
    }
}
