import Foundation
import Testing
import AppKit
import ApplicationServices
@testable import myCoder

/// Обход AX-дерева через DI-швы `isTrusted`/`keyWindowProvider`/`attributeReader`
/// без системного Accessibility-разрешения. AXUIElement используются как
/// токены, атрибуты подменяются по pointer element'а.
@MainActor
@Suite("AX-мост — обход дерева (DI)")
struct AppAccessibilityTreeWalkTests {

    private static func key(_ element: AXUIElement) -> Int {
        Int(bitPattern: Unmanaged.passUnretained(element).toOpaque())
    }
    private func token() -> AXUIElement { AXUIElementCreateApplication(getpid()) }

    private func fixture(
        attributes: [Int: [String: Any]], root: AXUIElement?,
        trusted: Bool = true, appRoot: AXUIElement? = nil,
        press: @escaping (AXUIElement, String) -> AXError = { _, _ in .failure },
        set: @escaping (AXUIElement, String, Any) -> AXError = { _, _, _ in .failure }
    ) -> AppAccessibilityBridge {
        AppAccessibilityBridge(
            activateApplication: {}, isTrusted: { trusted }, keyWindowProvider: { root },
            applicationElementProvider: { appRoot }, performAction: press, setAttributeValue: set,
            attributeReader: { element, name in attributes[Self.key(element)]?[name] }
        )
    }

    @Test("tree: фейковое дерево с детьми даёт nodes с путями")
    func treeWithFakeChildren() {
        let root = token(), c1 = token(), c2 = token()
        let attrs: [Int: [String: Any]] = [
            Self.key(root): [kAXRoleAttribute: "AXWindow", kAXTitleAttribute: "Chat",
                        kAXChildrenAttribute: [c1, c2], kAXEnabledAttribute: true],
            Self.key(c1): [kAXRoleAttribute: "AXButton", kAXTitleAttribute: "Send",
                      kAXIdentifierAttribute: "send", kAXValueAttribute: "ok", kAXEnabledAttribute: true],
            Self.key(c2): [kAXRoleAttribute: "AXTextField", kAXTitleAttribute: "Input",
                      kAXEnabledAttribute: false]
        ]
        let bridge = fixture(attributes: attrs, root: root)

        let tree = bridge.tree(maxDepth: 3, limit: 20)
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
        let root = token(), child = token()
        let attrs: [Int: [String: Any]] = [
            Self.key(root): [kAXRoleAttribute: "AXWindow", kAXChildrenAttribute: [child]],
            Self.key(child): [kAXRoleAttribute: "AXButton", kAXTitleAttribute: "Send",
                              kAXIdentifierAttribute: "send", kAXEnabledAttribute: true]
        ]
        let bridge = fixture(attributes: attrs, root: root)

        let untrusted = fixture(attributes: attrs, root: root, trusted: false, press: { _, _ in
            Issue.record("AXPress не должен вызываться без разрешения")
            return .success
        })
        #expect(throws: AppActionError.self) {
            try untrusted.click(params: ["path": "0.0"])
        }
        let noWindow = fixture(attributes: attrs, root: nil)
        #expect(throws: AppActionError.self) {
            try noWindow.click(params: ["path": "0.0"])
        }

        // Неизвестный путь → notFound.
        #expect(throws: AppActionError.self) {
            try bridge.click(params: ["path": "9.9"])
        }
        // setValue без value → missingParameter.
        #expect(throws: AppActionError.self) {
            try bridge.setValue(params: ["path": "0.0"])
        }
        // resolve по path → найден, но тестовый адаптер возвращает отказ.
        #expect(throws: AppActionError.self) {
            try bridge.click(params: ["path": "0.0"])
        }
    }

    @Test("click/setValue: успешное AX-действие возвращает payload")
    func successfulActions() throws {
        let root = token(), child = token()
        let attrs: [Int: [String: Any]] = [
            Self.key(root): [kAXRoleAttribute: "AXWindow", kAXChildrenAttribute: [child]],
            Self.key(child): [kAXRoleAttribute: "AXButton", kAXTitleAttribute: "Send",
                              kAXIdentifierAttribute: "send", kAXEnabledAttribute: true]
        ]
        let bridge = fixture(
            attributes: attrs, root: root,
            press: { element, action in
                #expect(Self.key(element) == Self.key(child))
                #expect(action == kAXPressAction)
                return .success
            },
            set: { element, attribute, value in
                #expect(Self.key(element) == Self.key(child))
                #expect(attribute == kAXValueAttribute)
                #expect(value as? String == "hello")
                return .success
            }
        )

        let clicked = try bridge.click(params: ["path": "0.0"])
        #expect(clicked["status"] as? String == "pressed")
        #expect(clicked["title"] as? String == "Send")

        let set = try bridge.setValue(params: ["path": "0.0", "value": "hello"])
        #expect(set["status"] as? String == "set")
        #expect(set["value"] as? String == "hello")
    }

    @Test("tree: maxDepth=0 и limit=1 ограничивают обход")
    func treeBounds() {
        let root = token(), child = token()
        let attrs: [Int: [String: Any]] = [
            Self.key(root): [kAXRoleAttribute: "AXWindow", kAXChildrenAttribute: [child]],
            Self.key(child): [kAXRoleAttribute: "AXButton", kAXTitleAttribute: "Deep"]
        ]
        let bridge = fixture(attributes: attrs, root: root)

        let shallow = bridge.tree(maxDepth: 0, limit: 20)
        #expect(shallow["count"] as? Int == 1)
        let limited = bridge.tree(maxDepth: 3, limit: 1)
        #expect(limited["count"] as? Int == 1)
    }

    @Test("menu/menuClick: открытое меню приложения читается и нажимается через DI")
    func menuItemsAndClick() throws {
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
        let bridge = fixture(
            attributes: attrs, root: nil, appRoot: appRoot, press: { _, _ in .success }
        )

        let payload = try bridge.menu()
        #expect(payload["count"] as? Int == 2)
        let items = payload["items"] as? [[String: Any]] ?? []
        #expect(items.map { $0["title"] as? String } == ["Copy", "Paste"])
        #expect(items.first?["index"] as? Int == 0)

        let pressed = try bridge.menuClick(params: ["title": "Copy"])
        #expect(pressed["status"] as? String == "pressed")
        #expect(pressed["title"] as? String == "Copy")

        #expect(throws: AppActionError.self) {
            try bridge.menuClick(params: ["title": "Nope"])
        }

        let untrusted = fixture(attributes: attrs, root: nil, trusted: false, appRoot: appRoot)
        #expect(throws: AppActionError.self) {
            try untrusted.menu()
        }
    }
}
