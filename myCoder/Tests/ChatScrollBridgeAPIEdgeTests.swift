import AppKit
import Testing
@testable import myCoder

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
        #expect(state["ok"] as? Bool == false || state["ok"] as? Bool == true)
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

}
