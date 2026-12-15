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
@Suite("AX-атрибуты — ветви чтения", .serialized)
struct AXAttributeReaderEdgeTests {

    private let reader = AppAccessibilityBridge.attributeReader

    private func withReader(_ value: Any?, _ test: () -> Void) {
        let element = AXUIElementCreateApplication(getpid())
        AppAccessibilityBridge.attributeReader = { _, _ in value }
        defer { AppAccessibilityBridge.attributeReader = reader }
        test()
        _ = element
    }

    @Test("stringAttribute: String / NSNumber /不支持 тип / nil")
    func stringAttributeBranches() {
        withReader("title") {
            #expect(AppAccessibilityBridge.stringAttribute(
                AXUIElementCreateApplication(getpid()), kAXTitleAttribute) == "title")
        }
        withReader(NSNumber(value: 42)) {
            #expect(AppAccessibilityBridge.stringAttribute(
                AXUIElementCreateApplication(getpid()), kAXTitleAttribute) == "42")
        }
        withReader(Data()) {
            #expect(AppAccessibilityBridge.stringAttribute(
                AXUIElementCreateApplication(getpid()), kAXTitleAttribute) == nil)
        }
        withReader(nil) {
            #expect(AppAccessibilityBridge.stringAttribute(
                AXUIElementCreateApplication(getpid()), kAXTitleAttribute) == nil)
        }
    }

    @Test("boolAttribute: Bool / не-Bool / nil")
    func boolAttributeBranches() {
        withReader(true) {
            #expect(AppAccessibilityBridge.boolAttribute(
                AXUIElementCreateApplication(getpid()), kAXEnabledAttribute) == true)
        }
        withReader("not bool") {
            #expect(AppAccessibilityBridge.boolAttribute(
                AXUIElementCreateApplication(getpid()), kAXEnabledAttribute) == nil)
        }
        withReader(nil) {
            #expect(AppAccessibilityBridge.boolAttribute(
                AXUIElementCreateApplication(getpid()), kAXEnabledAttribute) == nil)
        }
    }

    @Test("childElements: массив / не-массив / nil")
    func childElementsBranches() {
        let child = AXUIElementCreateApplication(getpid())
        withReader([child]) {
            #expect(AppAccessibilityBridge.childElements(
                AXUIElementCreateApplication(getpid())) == [child])
        }
        withReader("bad") {
            #expect(AppAccessibilityBridge.childElements(
                AXUIElementCreateApplication(getpid())).isEmpty)
        }
        withReader(nil) {
            #expect(AppAccessibilityBridge.childElements(
                AXUIElementCreateApplication(getpid())).isEmpty)
        }
    }
}
