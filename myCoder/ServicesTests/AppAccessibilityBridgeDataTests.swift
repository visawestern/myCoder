import Testing
import AppKit
import ApplicationServices
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Чистые data-функции моста доступности: сборка словарей ответов и разбор
/// path. Вынесены из `AppAccessibilityBridge`, чтобы покрываться без живого
/// AX-дерева (аналог уже существующего `AppAccessibilityMatcher`).
@Suite("Accessibility bridge — чистые data-функции")
struct AppAccessibilityBridgeDataTests {

    private func entry(path: String, title: String = "", value: String = "",
                       frame: AppAccessibilityMatcher.Entry.Frame? = nil) -> AppAccessibilityMatcher.Entry {
        AppAccessibilityMatcher.Entry(
            element: AXUIElementCreateSystemWide(),
            path: path, index: 1, role: "AXButton", title: title,
            description: "desc", identifier: "ax.id", value: value,
            enabled: true, children: 2, frame: frame
        )
    }

    @Test("treeUntrustedPayload: честный отказ с подсказкой")
    func treeUntrustedPayload() {
        let payload = AppAccessibilityBridgeData.treeUntrustedPayload()
        #expect(payload["trusted"] as? Bool == false)
        #expect((payload["error"] as? String)?.contains("Accessibility") == true)
        #expect((payload["hint"] as? String)?.contains("System Settings") == true)
        #expect((payload["nodes"] as? [Any])?.isEmpty == true)
    }

    @Test("treeNoWindowPayload: trusted:true, без окна")
    func treeNoWindowPayload() {
        let payload = AppAccessibilityBridgeData.treeNoWindowPayload()
        #expect(payload["trusted"] as? Bool == true)
        #expect(payload["error"] as? String == "No key window")
        #expect((payload["nodes"] as? [Any])?.isEmpty == true)
        #expect(payload["app"] == nil)
    }

    @Test("treePayload: nodes со всеми полями; value только если не пустой")
    func treePayloadFull() {
        let withValue = entry(path: "0.0", title: "Send", value: "hello")
        let emptyValue = entry(path: "0.1", title: "Clear")
        let payload = AppAccessibilityBridgeData.treePayload(
            appName: "myCoder", windowTitle: "Chat", entries: [withValue, emptyValue])

        #expect(payload["trusted"] as? Bool == true)
        #expect(payload["app"] as? String == "myCoder")
        #expect(payload["window"] as? String == "Chat")
        #expect(payload["count"] as? Int == 2)
        guard let nodes = payload["nodes"] as? [[String: Any]], nodes.count == 2 else {
            Issue.record("nodes не разобраны")
            return
        }
        let first = nodes[0]
        #expect(first["path"] as? String == "0.0")
        #expect(first["index"] as? Int == 1)
        #expect(first["role"] as? String == "AXButton")
        #expect(first["title"] as? String == "Send")
        #expect(first["description"] as? String == "desc")
        #expect(first["identifier"] as? String == "ax.id")
        #expect(first["enabled"] as? Bool == true)
        #expect(first["children"] as? Int == 2)
        #expect(first["value"] as? String == "hello")
        #expect(nodes[1]["value"] == nil)
    }

    @Test("treePayload: frame узла включается когда есть, отсутствует когда nil")
    func treePayloadFrame() {
        let framed = entry(path: "0.0", title: "Row",
                           frame: AppAccessibilityMatcher.Entry.Frame(x: 10, y: 20, width: 200, height: 28))
        let plain = entry(path: "0.1", title: "Plain")
        let payload = AppAccessibilityBridgeData.treePayload(
            appName: "myCoder", windowTitle: "Chat", entries: [framed, plain])
        guard let nodes = payload["nodes"] as? [[String: Any]], nodes.count == 2 else {
            Issue.record("nodes не разобраны")
            return
        }
        let frame = nodes[0]["frame"] as? [String: Double]
        #expect(frame?["x"] == 10)
        #expect(frame?["y"] == 20)
        #expect(frame?["width"] == 200)
        #expect(frame?["height"] == 28)
        #expect(nodes[1]["frame"] == nil)
    }

    @Test("click/setValue payload: status и поля целевого элемента")
    func actionPayloads() {
        let target = entry(path: "0.1", title: "Send", value: "old")
        let clicked = AppAccessibilityBridgeData.clickPayload(target)
        #expect(clicked["status"] as? String == "pressed")
        #expect(clicked["path"] as? String == "0.1")
        #expect(clicked["role"] as? String == "AXButton")
        #expect(clicked["title"] as? String == "Send")
        #expect(clicked["identifier"] as? String == "ax.id")
        #expect(clicked["value"] == nil)

        let set = AppAccessibilityBridgeData.setValuePayload(target, value: "new")
        #expect(set["status"] as? String == "set")
        #expect(set["value"] as? String == "new")
        #expect(set["path"] as? String == "0.1")
    }

    @Test("pathComponents: разбор path в индексы")
    func pathComponents() {
        #expect(AppAccessibilityBridgeData.pathComponents("") == nil)
        #expect(AppAccessibilityBridgeData.pathComponents("abc") == nil)
        #expect(AppAccessibilityBridgeData.pathComponents("0") == [0])
        #expect(AppAccessibilityBridgeData.pathComponents("0.1.2") == [0, 1, 2])
        #expect(AppAccessibilityBridgeData.pathComponents("1.2") == nil) // первый индекс ≠ 0
        #expect(AppAccessibilityBridgeData.pathComponents("0.-1") == nil)
        #expect(AppAccessibilityBridgeData.pathComponents("0.x.2") == [0, 2]) // не-int отбрасывается
    }
}
