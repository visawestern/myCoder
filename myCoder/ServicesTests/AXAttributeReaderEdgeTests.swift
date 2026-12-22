import Foundation
import Testing
import AppKit
import ApplicationServices
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Ветви `AppAccessibilityBridge` чтения атрибутов через DI-шов
/// `attributeReader`: String/NSNumber/Bool/[AXUIElement], отказ и дефолты.
/// Атрибуты подменяются без реального Accessibility-разрешения.
@MainActor
@Suite("AX-атрибуты — ветви чтения")
struct AXAttributeReaderEdgeTests {

    private func withReader(_ value: Any?, _ test: (AppAccessibilityBridge) -> Void) {
        test(AppAccessibilityBridge(
            activateApplication: {}, isTrusted: { false }, attributeReader: { _, _ in value }
        ))
    }

    @Test("stringAttribute: String / NSNumber /不支持 тип / nil")
    func stringAttributeBranches() {
        withReader("title") { bridge in
            #expect(bridge.stringAttribute(
                AXUIElementCreateApplication(getpid()), kAXTitleAttribute) == "title")
        }
        withReader(NSNumber(value: 42)) { bridge in
            #expect(bridge.stringAttribute(
                AXUIElementCreateApplication(getpid()), kAXTitleAttribute) == "42")
        }
        withReader(Data()) { bridge in
            #expect(bridge.stringAttribute(
                AXUIElementCreateApplication(getpid()), kAXTitleAttribute) == nil)
        }
        withReader(nil) { bridge in
            #expect(bridge.stringAttribute(
                AXUIElementCreateApplication(getpid()), kAXTitleAttribute) == nil)
        }
    }

    @Test("boolAttribute: Bool / не-Bool / nil")
    func boolAttributeBranches() {
        withReader(true) { bridge in
            #expect(bridge.boolAttribute(
                AXUIElementCreateApplication(getpid()), kAXEnabledAttribute) == true)
        }
        withReader("not bool") { bridge in
            #expect(bridge.boolAttribute(
                AXUIElementCreateApplication(getpid()), kAXEnabledAttribute) == nil)
        }
        withReader(nil) { bridge in
            #expect(bridge.boolAttribute(
                AXUIElementCreateApplication(getpid()), kAXEnabledAttribute) == nil)
        }
    }

    @Test("childElements: массив / не-массив / nil")
    func childElementsBranches() {
        let child = AXUIElementCreateApplication(getpid())
        withReader([child]) { bridge in
            #expect(bridge.childElements(
                AXUIElementCreateApplication(getpid())) == [child])
        }
        withReader("bad") { bridge in
            #expect(bridge.childElements(
                AXUIElementCreateApplication(getpid())).isEmpty)
        }
        withReader(nil) { bridge in
            #expect(bridge.childElements(
                AXUIElementCreateApplication(getpid())).isEmpty)
        }
    }
}
