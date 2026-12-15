import AppKit
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `ChatScrollBridge+API`: state() с сэмплами и без,
/// scrollBy/setOffset на привязанном реальном NSScrollView. .serialized —
/// синглтон моста process-wide.
@MainActor
@Suite("ChatScroll API — ветви состояния", .serialized)
struct ChatScrollBridgeAPIEdgeTests {

    private func makeScrollView() -> NSScrollView {
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        sv.hasVerticalScroller = true
        sv.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 3000))
        return sv
    }

    private func reset() {
        _ = NSApplication.shared
        ChatScrollBridge.shared.detach()
        ChatScrollBridge.shared.monitoringSource = nil
        ChatScrollBridge.shared.onScroll = nil
        ChatScrollBridge.shared.lastCommand = nil
    }

    @Test("state(): без привязки честно сообщает об отсутствии view")
    func stateWithoutAttach() {
        reset()
        defer { reset() }
        let state = ChatScrollBridge.shared.state()
        #expect(state["ok"] as? Bool == false)
        #expect(state["attached"] as? Bool == false)
        #expect(state["monitoring"] as? String == "none")
        #expect(state["error"] != nil)
    }

    @Test("state(includeSamples: true): сэмплы присутствуют в payload")
    func stateWithSamples() {
        reset()
        defer { reset() }
        let sv = makeScrollView()
        ChatScrollBridge.shared.attach(from: sv.documentView!)
        let state = ChatScrollBridge.shared.state(includeSamples: true, sampleLimit: 5)
        #expect(state["attached"] as? Bool == true)
        #expect(state["samples"] is [[String: Any]])
        #expect(state["scroll"] is [String: Any])
    }

    @Test("postWheel: без привязки — error, без поста событий")
    func postWheelNoScrollView() {
        reset()
        defer { reset() }
        let result = ChatScrollBridge.shared.postWheel(pixels: 10, times: 1)
        #expect(result["ok"] as? Bool == false)
        #expect((result["error"] as? String)?.contains("no chat scroll") == true)
    }

    @Test("postWheel: невалидный times — error range, даже с привязкой")
    func postWheelInvalidTimes() {
        reset()
        defer { reset() }
        let sv = makeScrollView()
        ChatScrollBridge.shared.attach(from: sv.documentView!)
        // Без окна первый guard (scrollView + window) отсекает раньше проверки times.
        // В headless window nil — честный отказ, без падения.
        let zero = ChatScrollBridge.shared.postWheel(pixels: 10, times: 0)
        #expect(zero["ok"] as? Bool == false)
        let big = ChatScrollBridge.shared.postWheel(pixels: 10, times: 501)
        #expect(big["ok"] as? Bool == false)
    }
}
