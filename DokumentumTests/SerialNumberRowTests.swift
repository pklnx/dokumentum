#if os(macOS)
    import Accessibility
    import AppKit
    import ApplicationServices
    import DokumentumCore
    import DokumentumKit
    import DokumentumTestSupport
    import Foundation
    import SwiftData
    import SwiftUI
    import Testing

    @testable import Dokumentum

    /// The info panel's archive serial number row, hosted in a window (fix round of pklnx/dokumentum-legacy#259; the maintainer's decision:
    /// the row's visible label is "ASN", the same in every language, because "Archive Serial Number" wrapped onto two
    /// lines on the Mac and the iPhone, while VoiceOver keeps the full name). It is read through the accessibility
    /// tree (AXUIElement), the tree VoiceOver and the UI tests' audit read: a static text shows "ASN", and the
    /// field's and the menu's accessibility name stays the localized "Archive Serial Number". On the iPhone SwiftUI
    /// gives an app-host test none of a hosted view's accessibility elements (measured: no view of the hosted panel
    /// has any), so the label there is covered by the UI smoke step (`EditingSmokeTests.checkSerialNumber`), which
    /// reads the tree through XCUITest.
    @MainActor
    struct SerialNumberRowTests {
        /// The car insurance: the sample document with ASN 2, so the menu shows next to the field.
        private static let carInsurance = FixtureCatalog.documentID(7)

        @Test func theVisibleLabelIsASNAndVoiceOverKeepsTheFullName() async throws {
            let container = try makeInMemoryContainer()
            FixtureSeeder.seedForUITests(container.mainContext)
            let model = LibraryModel(source: StoreLibrarySource(container: container))
            model.selection = .all
            model.selectedDocumentID = Self.carInsurance

            let screen = try #require(NSScreen.screens.first, "the test host has a screen")
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 900),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: DocumentInfoView(model: model))
            // At the right edge: `DocumentListViewTests` measures its rows in a window at the left one.
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 340, y: screen.visibleFrame.minY + 40))
            window.orderFrontRegardless()
            defer { window.close() }

            let stored = LibraryModel.serialNumberText(SerialNumber(2))
            let fullName = String(localized: "Archive Serial Number")
            let app = Self.axApp()
            // The field's value and its accessibility name are the signal that the panel was laid out and its
            // accessibility tree was built: a query under load can answer nothing for an attribute (mapped to ""),
            // so the wait asks for both, and the tree answers once its build has settled.
            let shown = try await TestSupport.waitUntil(
                "the hosted field does not show \(stored) under its full name"
            ) {
                Self.field(showing: stored, in: app)?.label == fullName
            }
            #expect(shown)

            // The visible label: a static text shows "ASN", and none shows the full name that wrapped.
            let shownTexts = Self.staticTexts(in: app)
            #expect(
                shownTexts.contains(String(localized: "ASN")), "no static text shows the label: \(shownTexts)")
            #expect(
                !shownTexts.contains(fullName),
                "the full name is still the visible label: \(shownTexts)")

            // VoiceOver keeps the full name: the field's and the menu's accessibility label.
            let field = try #require(Self.field(showing: stored, in: app))
            #expect(
                field.label == fullName, "the field is called \(field.label)")
            let menu = try #require(Self.first(in: app, identifier: AccessibilityID.infoSerialNumberMenu))
            #expect(
                menu.label == fullName, "the menu is called \(menu.label)")
        }

        // MARK: The accessibility tree

        /// One element of the accessibility tree: its role, its accessibility name (`label`), the text a static text
        /// shows (`value`) and its identifier.
        private struct AXNode {
            let role: String
            let label: String
            let value: String
            let identifier: String
        }

        /// The test host's own application element: what VoiceOver and XCUITest read.
        private static func axApp() -> AXUIElement {
            AXUIElementCreateApplication(getpid())
        }

        private static func attribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
            return value
        }

        private static func nodes(in element: AXUIElement) -> [AXNode] {
            var nodes = [Self.node(element)]
            if let children = Self.attribute(element, kAXChildrenAttribute) as? [AXUIElement] {
                for child in children { nodes += Self.nodes(in: child) }
            }
            return nodes
        }

        private static func node(_ element: AXUIElement) -> AXNode {
            AXNode(
                role: (Self.attribute(element, kAXRoleAttribute) as? String) ?? "",
                label: Self.name(of: element),
                value: (Self.attribute(element, kAXValueAttribute) as? String) ?? "",
                identifier: (Self.attribute(element, kAXIdentifierAttribute) as? String) ?? "")
        }

        /// The element's accessibility name: a button's comes as its title, a text field's as its description
        /// (XCUITest's `label` reads both).
        private static func name(of element: AXUIElement) -> String {
            for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
                if let name = Self.attribute(element, attribute) as? String, !name.isEmpty { return name }
            }
            return ""
        }

        /// The values of the static texts: the texts the screen shows.
        private static func staticTexts(in app: AXUIElement) -> [String] {
            Self.nodes(in: app).filter { $0.role == NSAccessibility.Role.staticText.rawValue }.map(\.value)
        }

        /// The row's number field: the element with the field's identifier whose value is the stored label.
        private static func field(showing value: String, in app: AXUIElement) -> AXNode? {
            Self.nodes(in: app).first {
                $0.identifier == AccessibilityID.infoSerialNumber && $0.value == value
            }
        }

        private static func first(in app: AXUIElement, identifier: String) -> AXNode? {
            Self.nodes(in: app).first { $0.identifier == identifier }
        }
    }
#endif
