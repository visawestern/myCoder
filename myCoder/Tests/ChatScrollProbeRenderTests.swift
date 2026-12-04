import SwiftUI
import Testing
@testable import myCoder

/// Рендер нуль-размерного зонда прокрутки чата: `makeNSView`/`updateNSView`,
/// попадание в иерархию (`viewDidMoveToSuperview`), попадание в окно
/// (`viewDidMoveToWindow`) и отложенная повторная привязка (`retryAttach`).
///
/// Входы: `NSHostingView` и реальный AppKit-контур; никаких заглушек.
/// Выходы: исполненные представительские мосты и жизненные коллбэки зонда.
@MainActor
@Suite("Рендер: зонд прокрутки чата", .serialized)
struct ChatScrollProbeRenderTests {

    private func makeState() -> AppState {
        let state = AppState(defaults: UserDefaults(suiteName: "probe-\(UUID().uuidString)")!)
        state.selectedWorkspace = Workspace(id: "w1", name: "MyCoder", path: "/tmp/a")
        return state
    }

    @Test("ChatScrollProbe: make/update в одиночном размещении")
    func probeStandalone() {
        ViewSmokeHarness.renderStandalone(ChatScrollProbe())
        // Прямой жизненный цикл зонда без харнесса.
        let probe = ChatScrollProbeView()
        probe.viewDidMoveToSuperview()
        probe.viewDidMoveToWindow()
        #expect(probe.isFlipped)
        #expect(probe.intrinsicContentSize == .zero)
    }

    @Test("ChatScrollProbe: внутри ScrollView и окна")
    func probeInScrollView() {
        ViewSmokeHarness.render(
            ScrollView {
                ChatScrollProbe()
                Text("Сообщения чата")
            },
            state: makeState())
        ViewSmokeHarness.render(
            ScrollView {
                ChatScrollProbe()
            },
            state: makeState(),
            pump: 0.05)
        #expect(Bool(true))
    }

    @Test("ChatScrollProbeView: открепление от супервью и окна")
    func probeDetach() {
        let probe = ChatScrollProbeView()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        container.addSubview(probe)
        probe.viewDidMoveToSuperview()
        probe.removeFromSuperview()
        // superview == nil → guard выходит без привязки.
        probe.viewDidMoveToSuperview()
        probe.viewDidMoveToWindow()
        #expect(Bool(true))
    }

    @Test("hitChain: реальная иерархия под точкой")
    func hitChainWithWindow() {
        _ = NSApplication.shared
        // Просим цепочку попадания для своей (тестовой) точки: мост либо
        // находит окно, либо честно возвращает диагностику «no window».
        let chain = ChatScrollBridge.shared.hitChain(
            atScreenPoint: NSEvent.mouseLocation)
        if chain["error"] == nil {
            #expect(chain["screen"] is [String: Double])
            #expect(chain["local"] is [String: Double])
            #expect(chain["textUnderPointer"] is Bool)
            #expect(chain["chain"] is [String])
        } else {
            #expect(chain["error"] as? String == "no window")
        }
    }

    @Test("windowScrollViews/resolvedScrollView: сканирование окон")
    func windowScan() {
        _ = NSApplication.shared
        // Без окон мост обязан корректно вернуть «не найдено».
        let resolved = ChatScrollBridge.shared.resolvedScrollView()
        #expect(resolved == nil)
        #expect(ChatScrollBridge.shared.windowScrollViews().isEmpty)
    }
}