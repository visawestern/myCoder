import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Минимальный скриптованный bridge для модулей, которые читают DOM через
/// evaluateJS (SmartElementFinder, WebModelDiscovery+Parameters).
private final class ScriptedBridge: BrowserAutomationBridge {
    var jsResults: [Any] = []
    var jsIndex = 0
    var textValues: [String: String] = [:]
    var existsValue = true
    var clicked: [String] = []
    var waitedForSelector = false

    func evaluateJS(_ script: String) async throws -> Any? {
        defer { jsIndex += 1 }
        return jsIndex < jsResults.count ? jsResults[jsIndex] : nil
    }
    func readText(selector: String) async throws -> String { textValues[selector] ?? "" }
    func exists(selector: String) async throws -> Bool { existsValue }
    func click(selector: String) async throws { clicked.append(selector) }
    func navigate(to url: String) async throws {}
    func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
    func pageText() async throws -> String { "" }
    func currentURL() async throws -> String { "https://example.com/chat" }
    func cookies() async throws -> [BrowserCookie] { [] }
    func setCookies(_ cookies: [BrowserCookie]) async throws {}
    func screenshot(selector: String?) async throws -> Data { Data() }
    func wait(ms: Int) async {}
}


@MainActor
@Suite("SmartElementFinder — анализ DOM и поиск через скриптованный bridge")
struct SmartElementFinderDOMTests {

    private let domJSON = """
    [
      {"selector":"#send","tagName":"button","text":"Send","ariaLabel":"","classes":["send-btn"],"isVisible":true,"isEnabled":true,"position":{"x":10,"y":500,"width":50,"height":40},"role":"","ariaHasPopup":"","inputType":"","placeholder":"","contentEditable":"","svgName":"SendIcon","dataTestId":"send-button","dataTest":"","href":"","ariaExpanded":""},
      {"selector":".msg-input","tagName":"textarea","text":"","ariaLabel":"Message","classes":["editor"],"isVisible":true,"isEnabled":true,"position":{"x":0,"y":0,"width":400,"height":100},"role":"textbox","ariaHasPopup":"","inputType":"","placeholder":"Type a message","contentEditable":"","svgName":"","dataTestId":"","dataTest":"","href":"","ariaExpanded":""},
      {"selector":".model-picker","tagName":"div","text":"GPT-4o","ariaLabel":"Select model","classes":["model-selector"],"isVisible":true,"isEnabled":true,"position":{"x":0,"y":10,"width":200,"height":30},"role":"combobox","ariaHasPopup":"listbox","inputType":"","placeholder":"","contentEditable":"","svgName":"","dataTestId":"","dataTest":"","href":"","ariaExpanded":"false"},
      {"selector":"a.new-chat","tagName":"a","text":"New chat","ariaLabel":"","classes":["new-chat-btn"],"isVisible":true,"isEnabled":true,"position":{"x":0,"y":0,"width":100,"height":30},"role":"","ariaHasPopup":"","inputType":"","placeholder":"","contentEditable":"","svgName":"Plus","dataTestId":"","dataTest":"","href":"/new","ariaExpanded":""}
    ]
    """

    @Test("analyzeDOM: парсит элементы и классифицирует")
    func analyzeDOMClassifies() async {
        let bridge = ScriptedBridge()
        bridge.jsResults = [domJSON]
        let analysis = await SmartElementFinder.analyzeDOM(bridge: bridge)
        #expect(analysis.allInteractive.count == 4)
        #expect(analysis.buttons.count == 1)
        #expect(analysis.buttons.first?.elementType == .sendButton)
        #expect(analysis.inputs.count == 1)
        #expect(analysis.inputs.first?.tagName == "textarea")
        #expect(analysis.dropdowns.count == 1)
        #expect(analysis.dropdowns.first?.elementType == .modelDropdown)
        #expect(analysis.links.count == 1)
        #expect(analysis.links.first?.tagName == "a")
        #expect(analysis.allInteractive.first?.position != nil)
    }

    @Test("analyzeDOM: невалидный JSON → пустой анализ")
    func analyzeDOMBadJSON() async {
        let bridge = ScriptedBridge()
        bridge.jsResults = ["not json"]
        let analysis = await SmartElementFinder.analyzeDOM(bridge: bridge)
        #expect(analysis.allInteractive.isEmpty)
        #expect(analysis.buttons.isEmpty)
        #expect(analysis.inputs.isEmpty)
        #expect(analysis.dropdowns.isEmpty)
        #expect(analysis.links.isEmpty)
    }

    @Test("analyzeDOM: nil от evaluateJS → пустой анализ")
    func analyzeDOMNil() async {
        let bridge = ScriptedBridge()
        bridge.jsResults = []
        let analysis = await SmartElementFinder.analyzeDOM(bridge: bridge)
        #expect(analysis.allInteractive.isEmpty)
    }

    @Test("findElement: находит отправить по описанию")
    func findElementFindsSend() async {
        let bridge = ScriptedBridge()
        bridge.jsResults = [domJSON]
        let result = await SmartElementFinder.findElement(
            bridge: bridge,
            description: "send button",
            context: "https://example.com")
        #expect(result != nil)
        #expect(result?.selector == "#send")
        #expect(result?.elementType == .sendButton)
        #expect((result?.confidence ?? 0) > SmartElementFinder.confidenceThreshold)
        #expect(result?.method == "smart-classify")
    }

    @Test("findElement: ничего не проходит порог → nil")
    func findElementMiss() async {
        let bridge = ScriptedBridge()
        bridge.jsResults = [domJSON]
        let result = await SmartElementFinder.findElement(
            bridge: bridge,
            description: "banana",
            context: "")
        #expect(result == nil)
    }
}
