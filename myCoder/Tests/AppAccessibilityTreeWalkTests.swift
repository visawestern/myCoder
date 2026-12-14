import Foundation
import Testing
import AppKit
import ApplicationServices
@testable import myCoder

/// Обход AX-дерева через DI-швы `isTrusted`/`keyWindowProvider`/`attributeReader`
/// без системного Accessibility-разрешения. Реальные AXUIElement使用一个 как
/// токены, атрибуты подменяются по pointer element'а.
@Suite("AX-мост — обход дерева (DI)", .serialized)
struct AppAccessibilityTreeWalkTests {

    private static func key(_ element: AXUIElement) -> Int {
        Int(bitPattern: Unmanaged.passUnretained(element).toOpaque())
    }
    private func token() -> AXUIElement { AXUIElementCreateApplication(getpid()) }

    private func install(attributes: [Int: [String: Any]], root: AXUIElement) {
        let oldReader = AppAccessibilityBridge.attributeReader
        let oldTrusted = AppAccessibilityBridge.isTrusted
        let oldWindow = AppAccessibilityBridge.keyWindowProvider
        AppAccessibilityBridge.attributeReader = { element, name in
            attributes[Self.key(element)]?[name]
        }
        AppAccessibilityBridge.isTrusted = { true }
        AppAccessibilityBridge.keyWindowProvider = { root }
        // Восстановление в tearDown теста через defer в каждом @Test.
        _ = (oldReader, oldTrusted, oldWindow)
    }

    private func restore(_ reader: @escaping @Sendable (AXUIElement, String) -> Any?,
                         trusted: @escaping @Sendable () -> Bool,
                         window: @escaping @Sendable () -> AXUIElement?) {
        AppAccessibilityBridge.attributeReader = reader
        AppAccessibilityBridge.isTrusted = trusted
        AppAccessibilityBridge.keyWindowProvider = window
    }

    @Test("tree: фейковое дерево с детьми даёт nodes с путями")
    func treeWithFakeChildren() {
        AppAccessibilityBridgeTestLock.lock()
        defer { AppAccessibilityBridgeTestLock.unlock() }
        let oldR = AppAccessibilityBridge.attributeReader
        let oldT = AppAccessibilityBridge.isTrusted
        let oldW = AppAccessibilityBridge.keyWindowProvider
        defer { restore(oldR, trusted: oldT, window: oldW) }

        let root = token(), c1 = token(), c2 = token()
        let attrs: [Int: [String: Any]] = [
            Self.key(root): [kAXRoleAttribute: "AXWindow", kAXTitleAttribute: "Chat",
                        kAXChildrenAttribute: [c1, c2], kAXEnabledAttribute: true],
            Self.key(c1): [kAXRoleAttribute: "AXButton", kAXTitleAttribute: "Send",
                      kAXIdentifierAttribute: "send", kAXValueAttribute: "ok", kAXEnabledAttribute: true],
            Self.key(c2): [kAXRoleAttribute: "AXTextField", kAXTitleAttribute: "Input",
                      kAXEnabledAttribute: false]
        ]
        install(attributes: attrs, root: root)

        let tree = AppAccessibilityBridge.tree(maxDepth: 3, limit: 20)
        #expect(tree["trusted"] as? Bool == true)
        #expect(tree["count"] as? Int == 3)
        let nodes = tree["nodes"] as? [[String: Any]] ?? []
        #expect(nodes.count == 3)
        #expect(nodes[0]["path"] as? String == "0")
        #expect(nodes[1]["path"] as? String == "0.0")
        #expect(nodes[2]["path"] as? String == "0.1")
        #expect(nodes[1]["identifier"] as? String == "send")
        #expect(nodes[2]["enabled"] as? Bool == false)
    }

    @Test("click/setValue: resolve по path и guard-ветви")
    func clickSetValueBranches() {
        AppAccessibilityBridgeTestLock.lock()
        defer { AppAccessibilityBridgeTestLock.unlock() }
        let oldR = AppAccessibilityBridge.attributeReader
        let oldT = AppAccessibilityBridge.isTrusted
        let oldW = AppAccessibilityBridge.keyWindowProvider
        defer { restore(oldR, trusted: oldT, window: oldW) }

        let root = token(), child = token()
        let attrs: [Int: [String: Any]] = [
            Self.key(root): [kAXRoleAttribute: "AXWindow", kAXChildrenAttribute: [child]],
            Self.key(child): [kAXRoleAttribute: "AXButton", kAXTitleAttribute: "Send",
                              kAXIdentifierAttribute: "send", kAXEnabledAttribute: true]
        ]
        install(attributes: attrs, root: root)

        // Не-доверенный → failed guard.
        AppAccessibilityBridge.isTrusted = { false }
        #expect(throws: AppActionError.self) {
            try AppAccessibilityBridge.click(params: ["path": "0.0"])
        }
        AppAccessibilityBridge.isTrusted = { true }
        // Нет окна → failed guard.
        AppAccessibilityBridge.keyWindowProvider = { nil }
        #expect(throws: AppActionError.self) {
            try AppAccessibilityBridge.click(params: ["path": "0.0"])
        }
        AppAccessibilityBridge.keyWindowProvider = { root }

        // Неизвестный путь → notFound.
        #expect(throws: AppActionError.self) {
            try AppAccessibilityBridge.click(params: ["path": "9.9"])
        }
        // setValue без value → missingParameter.
        #expect(throws: AppActionError.self) {
            try AppAccessibilityBridge.setValue(params: ["path": "0.0"])
        }
        // resolve по path → найден (реальный perform action на токене вернёт ошибку).
        #expect(throws: AppActionError.self) {
            try AppAccessibilityBridge.click(params: ["path": "0.0"])
        }
    }

    @Test("click/setValue: успешное AX-действие возвращает payload")
    func successfulActions() throws {
        AppAccessibilityBridgeTestLock.lock()
        defer { AppAccessibilityBridgeTestLock.unlock() }
        let oldR = AppAccessibilityBridge.attributeReader
        let oldT = AppAccessibilityBridge.isTrusted
        let oldW = AppAccessibilityBridge.keyWindowProvider
        let oldPress = AppAccessibilityBridge.performAction
        let oldSet = AppAccessibilityBridge.setAttributeValue
        defer {
            restore(oldR, trusted: oldT, window: oldW)
            AppAccessibilityBridge.performAction = oldPress
            AppAccessibilityBridge.setAttributeValue = oldSet
        }

        let root = token(), child = token()
        let attrs: [Int: [String: Any]] = [
            Self.key(root): [kAXRoleAttribute: "AXWindow", kAXChildrenAttribute: [child]],
            Self.key(child): [kAXRoleAttribute: "AXButton", kAXTitleAttribute: "Send",
                              kAXIdentifierAttribute: "send", kAXEnabledAttribute: true]
        ]
        install(attributes: attrs, root: root)
        AppAccessibilityBridge.performAction = { _, _ in .success }
        AppAccessibilityBridge.setAttributeValue = { _, _, _ in .success }

        let clicked = try AppAccessibilityBridge.click(params: ["path": "0.0"])
        #expect(clicked["status"] as? String == "pressed")
        #expect(clicked["title"] as? String == "Send")

        let set = try AppAccessibilityBridge.setValue(params: ["path": "0.0", "value": "hello"])
        #expect(set["status"] as? String == "set")
        #expect(set["value"] as? String == "hello")
    }

    @Test("tree: maxDepth=0 и limit=1 ограничивают обход")
    func treeBounds() {
        AppAccessibilityBridgeTestLock.lock()
        defer { AppAccessibilityBridgeTestLock.unlock() }
        let oldR = AppAccessibilityBridge.attributeReader
        let oldT = AppAccessibilityBridge.isTrusted
        let oldW = AppAccessibilityBridge.keyWindowProvider
        defer { restore(oldR, trusted: oldT, window: oldW) }

        let root = token(), child = token()
        let attrs: [Int: [String: Any]] = [
            Self.key(root): [kAXRoleAttribute: "AXWindow", kAXChildrenAttribute: [child]],
            Self.key(child): [kAXRoleAttribute: "AXButton", kAXTitleAttribute: "Deep"]
        ]
        install(attributes: attrs, root: root)

        let shallow = AppAccessibilityBridge.tree(maxDepth: 0, limit: 20)
        #expect(shallow["count"] as? Int == 1)
        let limited = AppAccessibilityBridge.tree(maxDepth: 3, limit: 1)
        #expect(limited["count"] as? Int == 1)
    }

    @Test("menu/menuClick: открытое меню приложения читается и нажимается через DI")
    func menuItemsAndClick() throws {
        AppAccessibilityBridgeTestLock.lock()
        defer { AppAccessibilityBridgeTestLock.unlock() }
        let oldR = AppAccessibilityBridge.attributeReader
        let oldT = AppAccessibilityBridge.isTrusted
        let oldW = AppAccessibilityBridge.keyWindowProvider
        let oldA = AppAccessibilityBridge.applicationElementProvider
        let oldP = AppAccessibilityBridge.performAction
        defer {
            restore(oldR, trusted: oldT, window: oldW)
            AppAccessibilityBridge.applicationElementProvider = oldA
            AppAccessibilityBridge.performAction = oldP
        }

        let appRoot = token(), menu = token(), copy = token(), paste = token()
        var copyPoint = CGPoint(x: 10, y: 100)
        var copySize = CGSize(width: 120, height: 20)
        var pastePoint = CGPoint(x: 10, y: 124)
        var pasteSize = CGSize(width: 120, height: 20)
        let attrs: [Int: [String: Any]] = [
            Self.key(appRoot): [kAXRoleAttribute: "AXApplication",
                                kAXChildrenAttribute: [menu]],
            Self.key(menu): [kAXRoleAttribute: "AXMenu",
                             kAXChildrenAttribute: [copy, paste]],
            Self.key(copy): [kAXRoleAttribute: "AXMenuItem", kAXTitleAttribute: "Copy",
                             kAXEnabledAttribute: true,
                             kAXPositionAttribute: AXValueCreate(.cgPoint, &copyPoint)!,
                             kAXSizeAttribute: AXValueCreate(.cgSize, &copySize)!],
            Self.key(paste): [kAXRoleAttribute: "AXMenuItem", kAXTitleAttribute: "Paste",
                              kAXEnabledAttribute: true,
                              kAXPositionAttribute: AXValueCreate(.cgPoint, &pastePoint)!,
                              kAXSizeAttribute: AXValueCreate(.cgSize, &pasteSize)!],
        ]
        install(attributes: attrs, root: appRoot)
        AppAccessibilityBridge.applicationElementProvider = { appRoot }
        AppAccessibilityBridge.performAction = { _, _ in .success }

        let payload = try AppAccessibilityBridge.menu()
        #expect(payload["count"] as? Int == 2)
        let items = payload["items"] as? [[String: Any]] ?? []
        #expect(items.map { $0["title"] as? String } == ["Copy", "Paste"])
        #expect(items.first?["index"] as? Int == 0)

        let pressed = try AppAccessibilityBridge.menuClick(params: ["title": "Copy"])
        #expect(pressed["status"] as? String == "pressed")
        #expect(pressed["title"] as? String == "Copy")

        #expect(throws: AppActionError.self) {
            try AppAccessibilityBridge.menuClick(params: ["title": "Nope"])
        }

        AppAccessibilityBridge.isTrusted = { false }
        #expect(throws: AppActionError.self) {
            try AppAccessibilityBridge.menu()
        }
    }
}
