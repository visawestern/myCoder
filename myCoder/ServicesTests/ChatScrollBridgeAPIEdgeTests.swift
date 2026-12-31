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

    @Test("postWheel: mounted target, invalid count rejects before any dispatch")
    func postWheelInvalidTimes() {
        reset()
        defer { reset() }
        let window = ChatScrollWindowTestFixture.make(width: 400, height: 600)
        defer { ChatScrollWindowTestFixture.close(window) }
        let sv = makeScrollView()
        window.contentView = sv
        let recorder = RecordedScrollPhysicalInput()
        ChatScrollWindowEffectScope.withFixture(window: window, input: recorder.dispatch) {
            ChatScrollBridge.shared.attach(from: sv.documentView!)
            #expect(ChatScrollBridge.shared.resolvedScrollView() === sv)
            for count in [0, 501] {
                let result = ChatScrollBridge.shared.postWheel(pixels: 10, times: count)
                #expect(result["ok"] as? Bool == false)
                #expect(result["error"] as? String == "times must be 1…500")
            }
        }
        #expect(recorder.activations == 0 && recorder.warps.isEmpty && recorder.wheels.isEmpty)
    }

    @Test("Mounted fixture without an input dispatcher cannot post wheel or mouse")
    func mountedWithoutPhysicalAuthority() {
        reset()
        defer { reset() }
        let window = ChatScrollWindowTestFixture.make(width: 400, height: 600)
        defer { ChatScrollWindowTestFixture.close(window) }
        let sv = makeScrollView()
        window.contentView = sv
        ChatScrollWindowEffectScope.withFixture(window: window) {
            ChatScrollBridge.shared.attach(from: sv.documentView!)
            #expect(ChatScrollBridge.shared.resolvedScrollView() === sv)
            let wheel = ChatScrollBridge.shared.postWheel(pixels: 120, times: 4)
            #expect(wheel["ok"] as? Bool == false)
            #expect(wheel["error"] as? String == "physical input unavailable")
            let mouse = ChatScrollBridge.shared.moveMouse(axX: 140, axY: 200)
            #expect(mouse["ok"] as? Bool == false)
            #expect(mouse["error"] as? String == "physical input unavailable")
            let click = ChatScrollBridge.shared.clickMouse(axX: 140, axY: 200)
            #expect(click["ok"] as? Bool == false)
            #expect(click["error"] as? String == "physical input unavailable")
        }
        ChatScrollWindowTestFixture.expectUnordered(window)

        // Even a supplied recorder cannot operate on a different mounted owner.
        let otherWindow = ChatScrollWindowTestFixture.make()
        defer { ChatScrollWindowTestFixture.close(otherWindow) }
        let recorder = RecordedScrollPhysicalInput()
        let owned = ChatScrollBridge.workspace()
        owned.attach(from: sv.documentView!)
        defer { owned.detach() }
        ChatScrollWindowEffectScope.withFixture(window: otherWindow, input: recorder.dispatch) {
            #expect(owned.resolvedScrollView() === sv)
            let result = owned.postWheel(pixels: 120, times: 3, direction: "up")
            #expect(result["ok"] as? Bool == false)
            #expect(result["error"] as? String == "physical input unavailable")
        }
        #expect(recorder.activations == 0 && recorder.warps.isEmpty && recorder.wheels.isEmpty)
    }

    @Test("Mounted wheel schedules the exact point, signed pixels, count and delays, never global HID")
    func wheelRecordsExactDispatch() async throws {
        try #require(TestRunDetector.isRunningTests)
        reset()
        defer { reset() }
        let window = ChatScrollWindowTestFixture.make(width: 400, height: 600)
        defer { ChatScrollWindowTestFixture.close(window) }
        let sv = makeScrollView()
        window.contentView = sv
        let recorder = RecordedScrollPhysicalInput()
        let rect = window.convertToScreen(sv.convert(sv.bounds, to: nil))
        let expectedPoint = CGPoint(x: rect.midX, y: (NSScreen.main?.frame.height ?? 0) - rect.midY)
        await ChatScrollWindowEffectScope.withFixtureAsync(window: window, input: recorder.dispatch) {
            await AppWindowEffectScope.withoutLiveWindows {
                #expect(ChatScrollBridge.shared.resolvedScrollView() == nil)
                let excluded = ChatScrollBridge.shared.postWheel(pixels: 120, times: 3)
                #expect(excluded["ok"] as? Bool == false)
            }
        }
        #expect(recorder.activations == 0 && recorder.warps.isEmpty && recorder.wheels.isEmpty)
        let report = ChatScrollWindowEffectScope.withFixture(window: window, input: recorder.dispatch) {
            ChatScrollBridge.shared.attach(from: sv.documentView!)
            #expect(ChatScrollBridge.shared.resolvedScrollView() === sv)
            return ChatScrollBridge.shared.postWheel(pixels: 120, times: 3, intervalMilliseconds: 33, direction: "up")
        }
        #expect(report["ok"] as? Bool == true)
        #expect(report["source"] as? String == "wheel")
        #expect(report["queued"] as? Int == 3)
        #expect(report["pixelsPerEvent"] as? Int32 == 120)
        #expect(report["direction"] as? String == "up")
        #expect(report["intervalMs"] as? Int == 33)
        #expect(report["point"] as? [String: Double] == ["x": Double(expectedPoint.x), "y": Double(expectedPoint.y)])
        // The Task escaped the fixture's lexical scope but retains the
        // already selected recorder; it cannot switch to the live dispatcher.
        try await recorder.waitForPauses(4)
        #expect(recorder.activations == 1)
        #expect(recorder.warps == [expectedPoint])
        #expect(recorder.wheels == Array(repeating: .init(point: expectedPoint, signed: -120), count: 3))
        #expect(recorder.pauses == [250, 33, 33, 33])
        #expect(recorder.mouse.isEmpty)
        #expect(sv.contentView.bounds.origin.y == 0, "Recording is not a claim of OS wheel delivery")
        ChatScrollWindowTestFixture.expectUnordered(window)
    }
}
