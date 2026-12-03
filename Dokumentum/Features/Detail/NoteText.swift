import DokumentumKit
import Foundation
import SwiftUI

/// How a document's notes render in the info panel (pklnx/dokumentum-legacy#14, part 2; maintainer answers Q3): inline Markdown only, parsed by
/// Foundation (`.inlineOnlyPreservingWhitespace`), so bold, italic, `code`, strikethrough and `[text](url)` links
/// format, line breaks stay as typed, and headings, lists and tables show as typed. Bare URLs and mail addresses become
/// links: the parser links them itself (measured on macOS 27), and `NSDataDetector` (links only) does so for any it
/// leaves and for the plain-text fallback.
///
/// **Only `http`, `https` and `mailto` links are links** (Kit `NoteLinks`): a link with any other scheme (`file:`,
/// `javascript:`, a custom one, `dokumentum:`) loses its link and renders as its plain text, and `openURL` refuses such a
/// URL too. The system opens an allowed link in the user's browser or mail app; the app itself sends nothing.
///
/// In the app, not in Kit: Foundation's Markdown parser is not guaranteed on Linux, where Kit's tests run too.
enum NoteText {
    /// The parser: inline Markdown, whitespace kept, failing on an error instead of returning part of the text.
    static func markdown(_ note: String) throws -> AttributedString {
        try AttributedString(
            markdown: note,
            options: AttributedString.MarkdownParsingOptions(
                allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
                failurePolicy: .throwError))
    }

    /// The note as the info panel shows it. When `parse` fails, the note shows as plain text (with its bare links), never
    /// as an empty section.
    static func attributed(
        _ note: String, parse: (String) throws -> AttributedString = markdown
    ) -> AttributedString {
        var text = (try? parse(note)) ?? AttributedString(note)
        removeRefusedLinks(from: &text)
        addDetectedLinks(to: &text)
        return text
    }

    /// Whether `openURL` opens `url`: the same rule as the rendering.
    nonisolated static func opens(_ url: URL) -> Bool {
        NoteLinks.isAllowed(url)
    }

    /// The `openURL` action of the rendered note: the system opens an allowed link, anything else is dropped.
    static var openAction: OpenURLAction {
        OpenURLAction { url in opens(url) ? .systemAction : .discarded }
    }

    /// The links of `text` in order, with the text they cover: what `NotesEditingTests` reads.
    static func links(in text: AttributedString) -> [(text: String, url: URL)] {
        text.runs.compactMap { run in
            run.link.map { (String(text[run.range].characters), $0) }
        }
    }

    // MARK: Links

    /// Every link whose scheme `NoteLinks` refuses becomes plain text.
    private static func removeRefusedLinks(from text: inout AttributedString) {
        let refused = text.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let link = run.link, !NoteLinks.isAllowed(link) else { return nil }
            return run.range
        }
        for range in refused { text[range].link = nil }
    }

    /// Bare URLs and mail addresses that are not inside a link already, as links when `NoteLinks` allows their scheme.
    private static func addDetectedLinks(to text: inout AttributedString) {
        let plain = String(text.characters)
        guard !plain.isEmpty,
            let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return }
        let matches = detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain))
        for match in matches {
            guard let url = match.url, NoteLinks.isAllowed(url), let range = Range(match.range, in: plain) else {
                continue
            }
            let start = plain.unicodeScalars.distance(from: plain.startIndex, to: range.lowerBound)
            let length = plain.unicodeScalars.distance(from: range.lowerBound, to: range.upperBound)
            let lower = text.unicodeScalars.index(text.startIndex, offsetBy: start)
            let upper = text.unicodeScalars.index(lower, offsetBy: length)
            let target = lower..<upper
            guard !text[target].runs.contains(where: { $0.link != nil }) else { continue }
            text[target].link = url
        }
    }
}
