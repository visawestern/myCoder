import Foundation
import AppKit
import Testing
import MyCoderServices
import MyCoderTestSupport
@testable import myCoder
@testable import MyCoderUI

/// Покрытие `MyCoderAPIServer+Scroll`: чтение состояния скролла
/// (`?samples=` — отсутствие, валидное, переполнение и мусор) и POST-действия
/// (scrollBy/toTop/toBottom/toAnchor/wheel/debugHit/неизвестное) с guard'ами
/// полей и diag-полями. Без окна все пути `ChatScrollBridge` детерминированно
/// отвечают «no chat scroll view found».
///
/// Часть общего suite браузерного API: `ChatScrollBridge.shared` — синглтон,
/// и общая сериализация убирает гонки между suite'ами.
@MainActor
extension MyCoderAPIServerBrowserAPITests {

    private var scrollAPIServer: MyCoderAPIServer { MyCoderAPIServer.shared }

    // MARK: - GET /api/scroll

    @Test("scroll GET: без samples — состояние без ключа samples")
    func scrollStateWithoutSamples() async throws {
        let payload = BrowserAPIHarness.json(await scrollAPIServer.handleScroll())
        #expect(payload["ok"] as? Bool == false)
        #expect((payload["error"] as? String ?? "").contains("no chat scroll view"))
        #expect(payload["samples"] == nil)
        #expect(payload["scroll"] != nil)
        #expect(payload["windowCandidates"] is [Any])
    }

    @Test("scroll GET: samples=5 — сэмплы запрошены (ключ есть, пусто без окна)")
    func scrollStateWithSamples() async throws {
        let payload = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(query: "samples=5"))
        #expect(payload["samples"] is [Any])
        #expect((payload["samples"] as? [Any])?.isEmpty == true)
    }

    @Test("scroll GET: samples=300 переполнение и samples=abc — оба пути валидны")
    func scrollStateSampleEdgeCases() async throws {
        // 300 → мин(300, 200): регион cap'а исполняется (сэмплов всё равно нет).
        let capped = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(query: "samples=300"))
        #expect(capped["samples"] is [Any])
        // Мусор → Int() == nil → 0 → includeSamples == false → ключа samples нет.
        let garbage = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(query: "samples=abc"))
        #expect(garbage["samples"] == nil)
        // Лишние параметры не мешают разбору samples.
        let multi = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(query: "foo=1&samples=3&bar=2"))
        #expect(multi["samples"] is [Any])
    }

    // MARK: - POST /api/scroll — guards

    @Test("scroll POST: пустое действие — action is required (+diag)")
    func scrollPostActionRequired() async throws {
        let payload = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(body: "{}"))
        #expect(payload["ok"] as? Bool == false)
        #expect((payload["error"] as? String ?? "").hasPrefix("action is required"))
        // Каждый ответ несёт diag с обеими метриками (регресс-тест на баг
        // «return вычисляет значение до defer» — diag был мёртвым полем).
        let diag = payload["diag"] as? [String: Any]
        #expect(diag?["waitMs"] is Double)
        #expect(diag?["workMs"] is Double)
    }

    @Test("scroll POST: битое тело — действие тоже обязательно")
    func scrollPostInvalidBody() async throws {
        let payload = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(body: "not-json"))
        #expect((payload["error"] as? String ?? "").hasPrefix("action is required"))
    }

    // MARK: - POST /api/scroll — действия

    @Test("scroll POST: scrollBy — pixels и без pixels")
    func scrollPostScrollBy() async throws {
        let payload = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"scrollBy","pixels":240.5}"#))
        // Без окна apply отвечает ошибкой — но действие РАСПОЗНАНО.
        #expect(payload["ok"] as? Bool == false)
        #expect((payload["error"] as? String ?? "").contains("no chat scroll view"))

        let missing = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"scrollBy"}"#))
        #expect(missing["error"] as? String == "pixels required (Double)")
    }

    @Test("scroll POST: toTop и toBottom — распознаны, без окна ошибка")
    func scrollPostTopBottom() async throws {
        let top = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"toTop"}"#))
        #expect(top["ok"] as? Bool == false)
        #expect((top["error"] as? String ?? "").contains("no chat scroll view"))
        let bottom = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"toBottom"}"#))
        #expect(bottom["ok"] as? Bool == false)
    }

    @Test("scroll POST: toAnchor — anchor required и распознанный anchor")
    func scrollPostToAnchor() async throws {
        let missing = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"toAnchor"}"#))
        #expect(missing["error"] as? String == "anchor required (messageId)")
        let empty = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"toAnchor","anchor":""}"#))
        #expect(empty["error"] as? String == "anchor required (messageId)")
        let ok = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"toAnchor","anchor":"m-42"}"#))
        #expect(ok["ok"] as? Bool == false)
        #expect((ok["error"] as? String ?? "").contains("anchor jumper"))
    }

    @Test("scroll POST: wheel — pixels required и все параметры")
    func scrollPostWheel() async throws {
        let missing = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"wheel"}"#))
        #expect(missing["error"] as? String == "pixels required (Int)")
        let full = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"wheel","pixels":120,"direction":"up","times":7,"intervalMs":33}"#))
        #expect(full["ok"] as? Bool == false)
        #expect((full["error"] as? String ?? "").contains("no chat scroll view"))
        // Дефолты направления/повторов внутри postWheel не роняют путь.
        let bare = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"wheel","pixels":120}"#))
        #expect(bare["ok"] as? Bool == false)
    }

    @Test("scroll POST: debugHit — диагностика без окна отвечает ошибкой")
    func scrollPostDebugHit() async throws {
        let payload = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"debugHit"}"#))
        #expect(payload["error"] as? String == "no window")
    }

    // MARK: - прикреплённый настоящий scroll view

    private final class UnorderedScrollWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private func makeScrollFixture() throws -> (window: NSWindow, scrollView: NSScrollView,
                                                  server: MyCoderAPIServer, bridge: ChatScrollBridge,
                                                  defaults: TestDefaults) {
        _ = NSApplication.shared
        let frame = NSRect(x: -20_000, y: -20_000, width: 500, height: 700)
        let window = UnorderedScrollWindow(contentRect: frame,
                                            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 3000))
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 700))
        scrollView.documentView = document
        window.contentView = scrollView
        window.setFrameOrigin(frame.origin)
        // Use the real workspace composition so this native owner has its own
        // bridge, not the old process-global diagnostic fallback.
        let defaults = TestDefaults("api-scroll-window")
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let state = process.makeWorkspaceState()
        let server = MyCoderAPIServer()
        server.appStateProvider = { state }
        let bridge = state.environment.chatScrollBridge
        bridge.attach(from: document)
        do {
            try #require(bridge !== ChatScrollBridge.shared && bridge.resolvedScrollView() === scrollView)
            try #require(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
            try #require(!NSScreen.screens.contains { $0.frame.intersects(window.frame) })
            return (window, scrollView, server, bridge, defaults)
        } catch {
            closeFixture(window, server: server, bridge: bridge, defaults: defaults)
            throw error
        }
    }

    private func closeFixture(_ window: NSWindow, server: MyCoderAPIServer, bridge: ChatScrollBridge,
                              defaults: TestDefaults) {
        #expect(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
        bridge.detach()
        bridge.anchorJumper = nil
        server.appStateProvider = nil
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        defaults.removeDomain()
    }

    @Test("scroll GET: прикреплённое окно — ok=true и живая геометрия")
    func scrollStateAttached() async throws {
        let fixture = try makeScrollFixture()
        defer { closeFixture(fixture.window, server: fixture.server, bridge: fixture.bridge, defaults: fixture.defaults) }

        let payload = BrowserAPIHarness.json(await fixture.server.handleScroll())
        #expect(payload["ok"] as? Bool == true)
        #expect(payload["attached"] as? Bool == true)
        #expect(payload["error"] == nil)
        let scroll = payload["scroll"] as? [String: Any]
        #expect(scroll?["offsetY"] is Double)
        #expect(scroll?["maxOffsetY"] is Double)
        #expect(payload["samples"] == nil)
    }

    @Test("scroll POST: прикреплённое окно — scrollBy/toTop/toBottom реально едут")
    func scrollPostAttachedActions() async throws {
        let fixture = try makeScrollFixture()
        defer { closeFixture(fixture.window, server: fixture.server, bridge: fixture.bridge, defaults: fixture.defaults) }

        var payload = BrowserAPIHarness.json(await fixture.server.handleScroll(
            body: #"{"action":"scrollBy","pixels":120}"#))
        #expect(payload["ok"] as? Bool == true)
        #expect(payload["moved"] is Bool)
        #expect(payload["appliedDelta"] is Double)

        payload = BrowserAPIHarness.json(await fixture.server.handleScroll(
            body: #"{"action":"toBottom"}"#))
        #expect(payload["ok"] as? Bool == true)
        // После toBottom смещение ушло в максимально нижнюю точку.
        let after = (payload["after"] as? [String: Any])
        #expect(after?["offsetY"] is Double)
        #expect((after?["offsetY"] as? Double ?? 0) > 0)

        payload = BrowserAPIHarness.json(await fixture.server.handleScroll(
            body: #"{"action":"toTop"}"#))
        #expect(payload["ok"] as? Bool == true)
        let top = (payload["after"] as? [String: Any])
        #expect((top?["offsetY"] as? Double ?? 1) == 0)
    }

    @Test("scroll POST: прикреплённое окно + jumper — toAnchor real ok")
    func scrollPostToAnchorAttached() async throws {
        let fixture = try makeScrollFixture()
        defer { closeFixture(fixture.window, server: fixture.server, bridge: fixture.bridge, defaults: fixture.defaults) }
        // Прыжок якоря — из SwiftUI-слоя; в тесте достаточно записи вызова.
        var jumped: [String] = []
        fixture.bridge.registerAnchorJumper { id, _ in jumped.append(id) }

        let payload = BrowserAPIHarness.json(await fixture.server.handleScroll(
            body: #"{"action":"toAnchor","anchor":"m-7"}"#))
        #expect(payload["ok"] as? Bool == true)
        #expect(payload["anchor"] as? String == "m-7")
        #expect(jumped == ["m-7"])
    }

    @MainActor
    private final class WheelRecorder {
        var activations = 0
        var warps: [CGPoint] = []
        var deltas: [Int32] = []
        var points: [CGPoint] = []
        var pauses: [Int] = []
        var mouseCalls = 0

        var dispatch: ChatScrollPhysicalInputDispatch {
            ChatScrollPhysicalInputDispatch(
                activate: { self.activations += 1 },
                warp: { self.warps.append($0) },
                postWheel: { self.points.append($0); self.deltas.append($1) },
                postMouse: { _, _, _ in self.mouseCalls += 1 },
                pause: { self.pauses.append($0) }
            )
        }
    }

    @Test("scroll POST: real owned mounted scroll forwards wheel parameters to the scoped recorder")
    func scrollPostWheelAttachedRecording() async throws {
        let fixture = try makeScrollFixture()
        defer { closeFixture(fixture.window, server: fixture.server, bridge: fixture.bridge, defaults: fixture.defaults) }
        let recorder = WheelRecorder()
        let rect = fixture.window.convertToScreen(fixture.scrollView.convert(fixture.scrollView.bounds, to: nil))
        let point = CGPoint(x: rect.midX, y: (NSScreen.main?.frame.height ?? 0) - rect.midY)
        let response = await ChatScrollWindowEffectScope.withFixtureAsync(window: fixture.window, input: recorder.dispatch) {
            await fixture.server.handleScroll(body: #"{"action":"wheel","pixels":120,"direction":"up","times":3,"intervalMs":33}"#)
        }
        let payload = BrowserAPIHarness.json(response)
        #expect(payload["ok"] as? Bool == true)
        #expect(payload["queued"] as? Int == 3)
        #expect(payload["pixelsPerEvent"] as? Int == 120)
        #expect(payload["direction"] as? String == "up")
        #expect(payload["intervalMs"] as? Int == 33)
        #expect(payload["point"] as? [String: Double] == ["x": Double(point.x), "y": Double(point.y)])
        let deadline = ContinuousClock.now + .seconds(1)
        while recorder.pauses.count < 4 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(recorder.activations == 1)
        #expect(recorder.warps == [point])
        #expect(recorder.deltas == [-120, -120, -120])
        #expect(recorder.points == [point, point, point])
        #expect(recorder.pauses == [250, 33, 33, 33])
        #expect(recorder.mouseCalls == 0)
        #expect(fixture.scrollView.contentView.bounds.origin.y == 0)
    }

    @Test("scroll POST: неизвестное действие — unknown action")
    func scrollPostUnknownAction() async throws {
        let payload = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"teleport"}"#))
        #expect(payload["error"] as? String == "unknown action teleport")
    }

    // MARK: - POST /api/scroll — мышь внутри приложения (owner directive 2026-12-06)

    @Test("mouseMove: без x/y — x and y required; с координатами без окна — no window")
    func scrollPostMouseMove() async throws {
        let missing = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"mouseMove"}"#))
        #expect(missing["error"] as? String == "x and y required (Numbers)")

        let partial = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"mouseMove","x":100}"#))
        #expect(partial["error"] as? String == "x and y required (Numbers)")

        let full = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"mouseMove","x":100,"y":200}"#))
        #expect(full["ok"] as? Bool == false)
        #expect(full["error"] as? String == "no window")
    }

    @Test("mouseClick: без x/y — x and y required; с координатами без окна — no window")
    func scrollPostMouseClick() async throws {
        let missing = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"mouseClick"}"#))
        #expect(missing["error"] as? String == "x and y required (Numbers)")

        let full = BrowserAPIHarness.json(await scrollAPIServer.handleScroll(
            body: #"{"action":"mouseClick","x":100.5,"y":200.25}"#))
        #expect(full["ok"] as? Bool == false)
        #expect(full["error"] as? String == "no window")
    }

    @Test("cocoaPoint: AX-координаты (верх-слева) конвертируются в Cocoa (низ-слева) для hit-теста")
    func mouseCocoaPointConversion() {
        let point = ChatScrollBridge.cocoaPoint(axX: 100, axY: 200, screenHeight: 1080)
        #expect(point.x == 100)
        #expect(point.y == 880)
        let origin = ChatScrollBridge.cocoaPoint(axX: 0, axY: 0, screenHeight: 1080)
        #expect(origin.y == 1080)
    }

    @Test("eventPoint: CGEvent ждёт top-left координаты AX без зеркалирования")
    func mouseEventPointIsAXIdentity() {
        let point = ChatScrollBridge.eventPoint(axX: 143.6, axY: 270.4)
        #expect(point.x == 143.6)
        #expect(point.y == 270.4)
    }

    @Test("right click: правая пара событий, левый клик не изменился")
    func rightClickEventTypes() {
        let left = ChatScrollBridge.clickEventTypes(right: false)
        #expect(left.down.rawValue == CGEventType.leftMouseDown.rawValue)
        #expect(left.up.rawValue == CGEventType.leftMouseUp.rawValue)
        #expect(left.button.rawValue == CGMouseButton.left.rawValue)

        let right = ChatScrollBridge.clickEventTypes(right: true)
        #expect(right.down.rawValue == CGEventType.rightMouseDown.rawValue)
        #expect(right.up.rawValue == CGEventType.rightMouseUp.rawValue)
        #expect(right.button.rawValue == CGMouseButton.right.rawValue)
    }
}