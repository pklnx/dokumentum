import DokumentumKit
import Foundation
import Testing

/// `NoteLinks` (pklnx/dokumentum-legacy#14, Q3): only http, https and mailto links in notes open; schemes compare case-insensitively.
struct NoteLinksTests {
    @Test func webAndMailLinksAreAllowed() throws {
        for link in [
            "http://a.example", "https://a.example/path?q=1", "mailto:someone@a.example", "HTTPS://A.EXAMPLE",
            "Mailto:someone@a.example",
        ] {
            #expect(NoteLinks.isAllowed(try #require(URL(string: link), "\(link)")), "\(link)")
        }
        #expect(NoteLinks.isAllowed(scheme: "HtTp"))
    }

    @Test func everyOtherSchemeIsRefused() throws {
        for link in [
            "file:///etc/hosts", "javascript:alert(1)", "JAVASCRIPT:alert(1)", "data:text/html,hi",
            "dokumentum://document/1", "ftp://a.example", "tel:+491234", "x-custom:open", "a.example/path",
            "//a.example/path",
        ] {
            #expect(!NoteLinks.isAllowed(try #require(URL(string: link), "\(link)")), "\(link)")
        }
        #expect(!NoteLinks.isAllowed(scheme: ""))
        #expect(!NoteLinks.isAllowed(scheme: "https "))
    }
}
