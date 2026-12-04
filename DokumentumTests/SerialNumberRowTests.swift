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
    /// tree (`NSAccessibility`, from the hosting view down), the tree VoiceOver and the UI tests' audit read: a static text shows "ASN", and the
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
            Self.activateAccessibility()
            let hostingView = try #require(window.contentView)
            // The field's value and its accessibility name are the signal that the panel was laid out and its
            // accessibility tree was built: a query under load can answer nothing for an attribute (mapped to ""),
            // so the wait asks for both, and the tree answers once its build has settled.
            let shown = try await TestSupport.waitUntil(
                "the hosted field does not show \(stored) under its full name"
            ) {
                Self.field(showing: stored, in: Self.nodes(below: hostingView))?.label == fullName
            }
            #expect(shown)

            // The visible label: a static text shows "ASN", and none shows the full name that wrapped.
            let shownTexts = Self.staticTexts(in: Self.nodes(below: hostingView))
            #expect(
                shownTexts.contains(String(localized: "ASN")), "no static text shows the label: \(shownTexts)")
            #expect(
                !shownTexts.contains(fullName),
                "the full name is still the visible label: \(shownTexts)")

            // VoiceOver keeps the full name: the field's and the menu's accessibility label.
            let field = try #require(Self.field(showing: stored, in: Self.nodes(below: hostingView)))
            #expect(
                field.label == fullName, "the field is called \(field.label)")
            let menu = try #require(
                Self.first(in: Self.nodes(below: hostingView), identifier: AccessibilityID.infoSerialNumberMenu))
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

        /// How deep the walk goes below the hosting view and how many elements it reads at most. The row sits a few
        /// levels down; the bounds keep a tree that loops back on itself from running the walk away.
        private static let maxDepth = 30
        private static let maxNodes = 2000

        /// Switches the host's accessibility on. SwiftUI builds the tree of a hosted view only once an accessibility
        /// client has asked the process (measured, pklnx/dokumentum#72: before that the hosting view has no
        /// children). One read of the application element's role does it; nothing is walked from there.
        private static func activateAccessibility() {
            var role: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(
                AXUIElementCreateApplication(getpid()), kAXRoleAttribute as CFString, &role)
        }

        /// The elements below `root`, read through the objects' own `NSAccessibility` answers, depth-bound and
        /// iterative: the tree VoiceOver reads, from the hosting view down. Never from the application element: that
        /// walk (`AXUIElementCreateApplication(getpid())` and its children, recursively) came back to the application
        /// at every level, because the host's windows answer as the application itself, and recursed 23586 levels
        /// deep on the main thread until the stack ran out (pklnx/dokumentum#72, crash reports of 2026-12-04).
        private static func nodes(below root: NSObject) -> [AXNode] {
            var nodes: [AXNode] = []
            var pending: [(element: NSObject, depth: Int)] = [(root, 0)]
            while let (element, depth) = pending.popLast(), nodes.count < Self.maxNodes {
                nodes.append(Self.node(element))
                guard depth < Self.maxDepth else { continue }
                let children = Self.answer(element, "accessibilityChildren") as? [NSObject] ?? []
                for child in children.reversed() { pending.append((child, depth + 1)) }
            }
            return nodes
        }

        /// What the object answers to an `NSAccessibility` getter such as `accessibilityLabel`. The private
        /// SwiftUI accessibility elements answer these selectors but do not conform to `NSAccessibilityProtocol`
        /// for Swift (measured, pklnx/dokumentum#72), so the getter is called by its name.
        private static func answer(_ element: NSObject, _ getter: String) -> Any? {
            let selector = Selector(getter)
            guard element.responds(to: selector) else { return nil }
            return element.perform(selector)?.takeUnretainedValue()
        }

        private static func node(_ element: NSObject) -> AXNode {
            AXNode(
                role: (Self.answer(element, "accessibilityRole") as? String) ?? "",
                label: Self.name(of: element),
                value: (Self.answer(element, "accessibilityValue") as? String) ?? "",
                identifier: (Self.answer(element, "accessibilityIdentifier") as? String) ?? "")
        }

        /// The element's accessibility name: a text field's comes as its label, a menu's as its title (XCUITest's
        /// `label` reads both).
        private static func name(of element: NSObject) -> String {
            for getter in ["accessibilityLabel", "accessibilityTitle"] {
                if let name = Self.answer(element, getter) as? String, !name.isEmpty { return name }
            }
            return ""
        }

        /// The values of the static texts: the texts the screen shows.
        private static func staticTexts(in nodes: [AXNode]) -> [String] {
            nodes.filter { $0.role == NSAccessibility.Role.staticText.rawValue }.map(\.value)
        }

        /// The row's number field: the element with the field's identifier whose value is the stored label.
        private static func field(showing value: String, in nodes: [AXNode]) -> AXNode? {
            nodes.first { $0.identifier == AccessibilityID.infoSerialNumber && $0.value == value }
        }

        private static func first(in nodes: [AXNode], identifier: String) -> AXNode? {
            nodes.first { $0.identifier == identifier }
        }
    }
#endif
