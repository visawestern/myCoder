import Foundation
import Testing
import AppKit
import ApplicationServices
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Открытые меню (например, контекстное после правого клика) живут в
/// AX-дереве приложения, а не окна. Логика выбора пункта — чистая, чтобы
/// правила покрывались без системного Accessibility-разрешения.
@Suite("AX-меню — пункты и выбор")
struct AppAccessibilityMenuLogicTests {

    private func entry(role: String, title: String, identifier: String = "",
                       frame: AppAccessibilityMatcher.Entry.Frame? = nil) -> AppAccessibilityMatcher.Entry {
        AppAccessibilityMatcher.Entry(
            element: AXUIElementCreateApplication(getpid()),
            path: "0.0", index: 0, role: role, title: title,
            description: "", identifier: identifier, value: "",
            enabled: true, children: 0, frame: frame
        )
    }

    @Test("items: только AXMenuItem, остальные роли отфильтрованы")
    func filtersOnlyMenuItems() {
        let entries = [
            entry(role: "AXMenu", title: "Context"),
            entry(role: "AXMenuItem", title: "Copy"),
            entry(role: "AXMenuItem", title: "Delete"),
            entry(role: "AXButton", title: "Copy"),
        ]
        let items = AppAccessibilityMenuLogic.items(in: entries)
        #expect(items.map(\.title) == ["Copy", "Delete"])
    }

    @Test("match: title без учёта регистра и index в отфильтрованном списке")
    func matchesTitleAndIndex() {
        let items = [
            entry(role: "AXMenuItem", title: "Copy"),
            entry(role: "AXMenuItem", title: "Delete"),
        ]
        #expect(AppAccessibilityMenuLogic.match(params: ["title": "delete"], items: items)?.title == "Delete")
        #expect(AppAccessibilityMenuLogic.match(params: ["index": 0], items: items)?.title == "Copy")
        #expect(AppAccessibilityMenuLogic.match(params: ["title": "Paste"], items: items) == nil)
    }

    @Test("visibleItems: закрытые меню с нулевым кадром не попадают в список")
    func filtersInvisibleMenus() {
        let open = entry(role: "AXMenuItem", title: "Rename",
                         frame: .init(x: 10, y: 10, width: 120, height: 20))
        let closed = entry(role: "AXMenuItem", title: "About This Mac",
                           frame: .init(x: 0, y: 960, width: 0, height: 0))
        let noFrame = entry(role: "AXMenuItem", title: "Hidden")
        let visible = AppAccessibilityMenuLogic.visibleItems(in: [open, closed, noFrame])
        #expect(visible.map(\.title) == ["Rename"])
    }
}
