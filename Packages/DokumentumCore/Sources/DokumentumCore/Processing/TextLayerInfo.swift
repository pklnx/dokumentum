import CoreGraphics
import Foundation

// The Info dictionary of a text layer rewrite (pklnx/dokumentum-legacy#6, part 3, fix round 1 of PR pklnx/dokumentum-legacy#134, B1): PDFKit's
// `dataRepresentation()` rewrites Info values (Keywords as an array, dates in this device's time zone, booleans as
// integers), so the rewrite carries the source's Info itself. It reads every entry as CoreGraphics does, by type
// and exact value (a string's bytes, a name's bytes), and the joiner (`PDFChunkJoiner`, #44) writes them back as
// they were into the layered file's Info dictionary; the guard compares the result the same way. The incremental
// update that did this before #44 is gone with its 32-bit `%010d` cross-reference entry.

extension TextLayer {
    /// One Info value as CoreGraphics reads it: its type and its exact value. Strings and names are their bytes, so
    /// a date keeps its original text and a PDFDocEncoding title its encoding.
    indirect enum InfoValue: Equatable, Sendable {
        case string([UInt8])
        case name([UInt8])
        case integer(Int)
        case real(CGFloat)
        case boolean(Bool)
        case null
        case array([InfoValue])
        case dictionary([[UInt8]: InfoValue])
    }

    /// The Info dictionary's entries by key bytes, read through CoreGraphics; empty when there is none. `nil` when an
    /// entry cannot be carried exactly (a stream, or nesting deeper than `resourceDepth`): then no rewrite.
    static func info(of document: CGPDFDocument) -> [[UInt8]: InfoValue]? {
        guard let info = document.info else { return [:] }
        return dictionaryValue(info, depth: 0)
    }

    static func dictionaryValue(_ dictionary: CGPDFDictionaryRef, depth: Int) -> [[UInt8]: InfoValue]? {
        guard depth < resourceDepth else { return nil }
        var entries: [[UInt8]: InfoValue] = [:]
        var readable = true
        CGPDFDictionaryApplyBlock(
            dictionary,
            { key, object, _ in
                guard let value = infoValue(object, depth: depth + 1) else {
                    readable = false
                    return false
                }
                entries[bytes(of: key)] = value
                return true
            }, nil)
        return readable ? entries : nil
    }

    static func infoValue(_ object: CGPDFObjectRef, depth: Int) -> InfoValue? {
        switch CGPDFObjectGetType(object) {
        case .null:
            return .null
        case .boolean:
            var value: CGPDFBoolean = 0
            guard CGPDFObjectGetValue(object, .boolean, &value) else { return nil }
            return .boolean(value != 0)
        case .integer:
            var value: CGPDFInteger = 0
            guard CGPDFObjectGetValue(object, .integer, &value) else { return nil }
            return .integer(value)
        case .real:
            var value: CGPDFReal = 0
            guard CGPDFObjectGetValue(object, .real, &value), value.isFinite else { return nil }
            return .real(value)
        case .name:
            var value: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(object, .name, &value), let value else { return nil }
            return .name(bytes(of: value))
        case .string:
            var value: CGPDFStringRef?
            guard CGPDFObjectGetValue(object, .string, &value), let value else { return nil }
            let count = CGPDFStringGetLength(value)
            guard count > 0, let start = CGPDFStringGetBytePtr(value) else { return .string([]) }
            return .string(Array(UnsafeBufferPointer(start: start, count: count)))
        case .array:
            var value: CGPDFArrayRef?
            guard depth < resourceDepth, CGPDFObjectGetValue(object, .array, &value), let value else { return nil }
            var elements: [InfoValue] = []
            for index in 0..<CGPDFArrayGetCount(value) {
                var element: CGPDFObjectRef?
                guard CGPDFArrayGetObject(value, index, &element), let element,
                    let read = infoValue(element, depth: depth + 1)
                else { return nil }
                elements.append(read)
            }
            return .array(elements)
        case .dictionary:
            var value: CGPDFDictionaryRef?
            guard CGPDFObjectGetValue(object, .dictionary, &value), let value,
                let entries = dictionaryValue(value, depth: depth)
            else { return nil }
            return .dictionary(entries)
        default:
            // A stream (or anything newer): not carried, so no rewrite.
            return nil
        }
    }

    static func bytes(of pointer: UnsafePointer<CChar>) -> [UInt8] {
        Array(UnsafeBufferPointer(start: pointer, count: strlen(pointer))).map { UInt8(bitPattern: $0) }
    }

    /// The source's Info with the marker added: what the rewrite writes and the guard expects.
    static func markedInfo(_ info: [[UInt8]: InfoValue]) -> [[UInt8]: InfoValue] {
        var marked = info
        marked[Array(markerKey.utf8)] = .string(Array("1".utf8))
        return marked
    }

    // MARK: - Writing

    /// `value` as PDF syntax that reads back as the same type and value: strings in hex (their exact bytes), names
    /// with `#xx` escapes. `nil` for a real that has no plain decimal form.
    static func serialized(_ value: InfoValue) -> String? {
        switch value {
        case .string(let bytes):
            return "<" + bytes.map { String(format: "%02X", $0) }.joined() + ">"
        case .name(let bytes):
            return serializedName(bytes)
        case .integer(let value):
            return String(value)
        case .real(let value):
            var text = String(format: "%.17f", Double(value))
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text += "0" }
            return text
        case .boolean(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .array(let elements):
            let parts = elements.map(serialized)
            guard !parts.contains(nil) else { return nil }
            return "[" + parts.compactMap(\.self).joined(separator: " ") + "]"
        case .dictionary(let entries):
            return serializedDictionary(entries)
        }
    }

    static func serializedDictionary(_ entries: [[UInt8]: InfoValue]) -> String? {
        var text = "<<"
        // A fixed order, so the same Info always gives the same bytes.
        for key in entries.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let value = entries[key].flatMap(serialized) else { return nil }
            text += " " + serializedName(key) + " " + value
        }
        return text + " >>"
    }

    /// A name: regular characters as they are, every other byte as `#xx` (ISO 32000-1, 7.3.5).
    static func serializedName(_ bytes: [UInt8]) -> String {
        let delimiters = Set("()<>[]{}/%#".utf8)
        return "/"
            + bytes.map { byte in
                (0x21...0x7E).contains(byte) && !delimiters.contains(byte)
                    ? String(UnicodeScalar(byte)) : String(format: "#%02X", byte)
            }.joined()
    }
}
