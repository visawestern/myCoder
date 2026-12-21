import AppKit
import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage
extension ChatScrollBridge {
    /// JSON state for `/api/scroll` (GET) and the `chat.scrollState` action.
    /// - Input: `includeSamples` — Bool, `sampleLimit` — Int
    /// - Output: [String: Any]
    /// - What: JSON state for `/api/scroll` (GET) and the `chat.scrollState` action.
    /// - Dependencies: `Snapshot`
    package func state(includeSamples: Bool = false, sampleLimit: Int = 60) -> [String: Any] {
        if includeSamples || scrollView == nil {
            ensureMonitoring()
        }
        let resolved = resolvedScrollView()
        let snap: Snapshot = resolved.map { snapshot(for: $0) } ?? .empty
        var result: [String: Any] = [
            "ok": resolved != nil,
            "attached": scrollView != nil,
            "monitoring": scrollView != nil ? (monitoringSource ?? "probe") : "none",
            "resolvedBy": resolved != nil ? (scrollView != nil ? (monitoringSource ?? "probe") : "window-scan") : "none",
            "window": resolved?.window?.title ?? "",
            "scroll": snap.json,
            "samplesRecorded": samples.count,
            "wheelEventsObserved": wheelEventsObserved,
            "scrollMonitorInstalled": scrollMonitorInstalled,
            "attachAttempts": attachAttempts,
            "lastCommand": lastCommand ?? [:]
        ]
        if resolved == nil {
            result["error"] = "no chat scroll view found (is a chat visible with messages?)"
        }
        result["windowCandidates"] = windowScrollViews().prefix(8).map { candidate in
            [
                "class": String(describing: type(of: candidate.view)),
                "area": Double(candidate.area),
                "documentHeight": Double(candidate.documentHeight),
                "frame": [
                    "x": Double(candidate.frame.minX),
                    "y": Double(candidate.frame.minY),
                    "width": Double(candidate.frame.width),
                    "height": Double(candidate.frame.height)
                ]
            ]
        }
        if includeSamples {
            let tail = samples.suffix(max(1, sampleLimit))
            result["samples"] = tail.map { sample in
                [
                    "t": sample.at.timeIntervalSince1970,
                    "y": Double(sample.offsetY),
                    "maxY": Double(sample.maxOffsetY)
                ]
            }
        }
        return result
    }

    // MARK: - Scrolling

    /// - Input: `offset`; `source`.
    /// - Output: отчёт: до/после, ok или ошибка.
    /// - What: находит scroll view, снимает снимок и применяет смещение.
    /// - Dependencies: `resolvedScrollView`, `snapshot(for:)`.
    private func apply(offset: CGFloat, source: String) -> [String: Any] {
        guard let scrollView = resolvedScrollView() else {
            return ["ok": false, "error": "no chat scroll view found (is a chat visible with messages?)"]
        }
        let before = snapshot(for: scrollView)
        // Команда API — намеренная прокрутка, как жест пользователя: сдвиг
        // вверх выключает следование за низом (C1).
        noteUserScrollIntent(towardTail: offset > before.offsetY)
        let inputVersion = userScrollInputVersion
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: offset))
        scrollView.reflectScrolledClipView(clip)
        let after = snapshot(for: scrollView)
        confirmBottomCommand(inputVersion, requestedOffset: offset, before: before, after: after, in: scrollView)
        let report: [String: Any] = [
            "ok": true,
            "source": source,
            "resolvedBy": self.scrollView != nil ? "probe" : "window-scan",
            "requestedY": Double(offset),
            "before": before.json,
            "after": after.json,
            "moved": abs(after.offsetY - before.offsetY) > 0.01,
            "appliedDelta": Double(after.offsetY - before.offsetY)
        ]
        lastCommand = report
        Self.appendLog(report)
        return report
    }

    /// Scroll by a pixel delta (positive = down / later content).
    @discardableResult
    /// - Input: `pixels` — CGFloat, `source` — String
    /// - Output: [String: Any]
    /// - What: Scroll by a pixel delta (positive = down / later content).
    /// - Dependencies: `ChatScrollMath.targetOffset`
    package func scrollBy(pixels: CGFloat, source: String = "api") -> [String: Any] {
        guard let scrollView = resolvedScrollView() else {
            return ["ok": false, "error": "no chat scroll view found (is a chat visible with messages?)"]
        }
        let current = snapshot(for: scrollView)
        let target = ChatScrollMath.targetOffset(
            current: current.offsetY,
            delta: pixels,
            maxOffset: current.maxOffsetY
        )
        return apply(offset: target, source: source)
    }

    @discardableResult
    /// - Input: `source` — кто инициировал.
    /// - Output: отчёт применения прокрутки.
    /// - What: прокручивает в самое начало.
    /// - Dependencies: `apply(offset:source:)`.
    package func scrollToTop(source: String = "api") -> [String: Any] {
        apply(offset: 0, source: source)
    }

    @discardableResult
    /// - Input: `source`.
    /// - Output: отчёт прокрутки или ошибка, если нет scroll view.
    /// - What: прокручивает к maximum offset.
    /// - Dependencies: `resolvedScrollView`, `snapshot(for:)`, `apply`.
    package func scrollToBottom(source: String = "api") -> [String: Any] {
        guard let scrollView = resolvedScrollView() else {
            return ["ok": false, "error": "no chat scroll view found (is a chat visible with messages?)"]
        }
        return apply(offset: snapshot(for: scrollView).maxOffsetY, source: source)
    }

    /// Jump to a SwiftUI row id (message anchor). Uses the ScrollViewReader
    /// registered by ChatPanelView; the offset itself is not addressable by id.
    @discardableResult
    /// - Input: `id` — String, `anchor` — UnitPoint
    /// - Output: [String: Any]
    /// - What: Jump to a SwiftUI row id (message anchor). Uses the ScrollViewReader registered by ChatPanelView; the offset itself is not addressable by id.
    /// - Dependencies: `UnitPoint`, `GET`
    package func scroll(toAnchor id: String, anchor: UnitPoint = .top) -> [String: Any] {
        guard let anchorJumper else {
            return ["ok": false, "error": "anchor jumper is not registered (no chat on screen)"]
        }
        let before = snapshot()
        anchorJumper(id, anchor)
        // scrollTo applies on the next layout pass; report the request now and
        // let the caller read the resulting offset from GET /api/scroll.
        let report: [String: Any] = [
            "ok": true,
            "source": "anchor",
            "anchor": id,
            "anchorUnitPoint": "\(anchor)",
            "before": before.json,
            "note": "scrollTo is scheduled; read GET /api/scroll after one layout pass"
        ]
        lastCommand = report
        Self.appendLog(report)
        return report
    }

    /// Post real scroll-wheel events at the centre of the chat scroll view.
    /// This is the reproduction path for "the wheel stops / jumps": the events
    /// go through AppKit's normal hit-testing and NSScrollView handling, not
    /// through a direct offset write.
    ///
    /// Events are posted asynchronously; the method returns immediately. Read
    /// `GET /api/scroll` afterwards to see how far the offset actually moved.
    @discardableResult
    /// - Input: `pixels` — Int32, `times` — Int, `intervalMilliseconds` — Int, `direction` — String
    /// - Output: [String: Any]
    /// - What: Post real scroll-wheel events at the centre of the chat scroll view. This is the reproduction path for "the wheel stops / jumps": the events go through AppKit's normal hit-testing and NSScrollView handling, not through a direct offset write.
    /// - Dependencies: `Int32`, `NSScreen.main`, `CGPoint`, `ChatScrollLogic`, `WheelDirection`, `ChatScrollLogic.wheelEventDelta`
    package func postWheel(
        pixels: Int32,
        times: Int,
        intervalMilliseconds: Int = 16,
        direction: String = "down"
    ) -> [String: Any] {
        guard let scrollView = resolvedScrollView(), let window = scrollView.window else {
            return ["ok": false, "error": "no chat scroll view found (is a chat visible with messages?)"]
        }
        guard times > 0, times <= 500 else {
            return ["ok": false, "error": "times must be 1…500"]
        }
        let rectInWindow = scrollView.convert(scrollView.bounds, to: nil)
        let screenRect = window.convertToScreen(rectInWindow)
        let mainHeight = NSScreen.main?.frame.height ?? 0
        let point = CGPoint(x: screenRect.midX, y: mainHeight - screenRect.midY)
        let directionValue: ChatScrollLogic.WheelDirection =
            direction == "up" ? .up : .down
        let signed = ChatScrollLogic.wheelEventDelta(
            direction: directionValue,
            pixels: pixels
        )
        let step = max(1, intervalMilliseconds)
        let count = times

        // Bring the app to the front so the posted events land in our window
        // (the harness/terminal may own the foreground), then place the cursor
        // at the wheel point so the events hit-test against the chat scroll
        // view. A short settle after the warp is required: events posted
        // immediately can still be routed to the previous cursor region.
        activateApplication()
        CGWarpMouseCursorPosition(point)

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            for _ in 0..<count {
                if let event = CGEvent(
                    scrollWheelEvent2Source: nil,
                    units: .pixel,
                    wheelCount: 1,
                    wheel1: signed,
                    wheel2: 0,
                    wheel3: 0
                ) {
                    event.location = point
                    // Post through the HID tap: this follows the same path as
                    // a real mouse wheel, so the app's wheel handling sees the
                    // exact same events as the user's trackpad/wheel.
                    event.post(tap: .cghidEventTap)
                }
                try? await Task.sleep(nanoseconds: UInt64(step) * 1_000_000)
            }
        }

        let report: [String: Any] = [
            "ok": true,
            "source": "wheel",
            "queued": count,
            "pixelsPerEvent": pixels,
            "direction": direction,
            "intervalMs": step,
            "point": ["x": Double(point.x), "y": Double(point.y)],
            "note": "events posted asynchronously; read GET /api/scroll for the result"
        ]
        lastCommand = report
        Self.appendLog(report)
        return report
    }

    // MARK: - Mouse inside the app (owner directive 2026-12-06)

    /// Конверсия AX (верхний левый угол) → Cocoa (нижний левый): нужна
    /// только для `hitChain`/AppKit-геометрии, НЕ для CGEvent.
    ///
    /// - Input: `axX`, `axY` — экранная точка в AX-координатах; `screenHeight`.
    /// - Output: точка в Cocoa-координатах.
    /// - What: x без изменений, y зеркалится от высоты экрана.
    /// - Dependencies: нет (чистая функция).
    package static func cocoaPoint(axX: Double, axY: Double, screenHeight: Double) -> CGPoint {
        CGPoint(x: axX, y: screenHeight - axY)
    }

    /// Точка для `CGEvent`/`CGWarpMouseCursorPosition`: Quartz уже использует
    /// AX-конвенцию (начало — левый верхний угол), поэтому зеркалить нельзя.
    ///
    /// - Input: `axX`, `axY` — точка AX.
    /// - Output: та же точка для CG.
    /// - What: identity-конверсия, зафиксированная отдельной функцией, чтобы
    ///   не перепутать её с `cocoaPoint` (баг зеркалирования найден 2026-12-14:
    ///   правый клик уходил в низ экрана).
    /// - Dependencies: нет (чистая функция).
    package static func eventPoint(axX: Double, axY: Double) -> CGPoint {
        CGPoint(x: axX, y: axY)
    }

    /// Вывести приложение вперёд — иначе события уходят чужому процессу.
    ///
    /// - Input: нет.
    /// - Output: нет.
    /// - What: активирует процесс по bundle id (как `postWheel`).
    /// - Dependencies: `NSRunningApplication`.
    private func activateApplication() {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.mycoder.app").first {
            app.activate(options: [.activateAllWindows])
        }
    }

    /// Есть ли пригодное окно приложения (та же логика, что у `hitChain`).
    ///
    /// - Input: нет.
    /// - Output: окно или nil в headless/без видимых окон.
    /// - What: key → main → первое видимое.
    /// - Dependencies: `NSApp`.
    private func mouseWindow() -> NSWindow? {
        guard AppWindowEffectScope.allowsLiveWindows, let app = NSApp else { return nil }
        return app.keyWindow ?? app.mainWindow ?? app.windows.first(where: { $0.isVisible })
    }

    /// Поставить курсор в экранную точку (AX-координаты) и послать
    /// настоящий `mouseMoved` через HID — hover/onHover в приложении
    /// срабатывает как от живого указателя.
    ///
    /// - Input: `axX`, `axY` — точка в AX-координатах (кадры `ui.tree`).
    /// - Output: отчёт с точкой CG и цепочкой попаданий под курсором.
    /// - What: активирует приложение, варпит курсор, постит mouseMoved,
    ///   прикладывает `hitChain` результата.
    /// - Dependencies: `CGWarpMouseCursorPosition`, `CGEvent`, `hitChain`.
    package func moveMouse(axX: Double, axY: Double) -> [String: Any] {
        guard mouseWindow() != nil else {
            return ["ok": false, "error": "no window"]
        }
        let mainHeight = NSScreen.main?.frame.height ?? 0
        let cocoa = Self.cocoaPoint(axX: axX, axY: axY, screenHeight: Double(mainHeight))
        let cg = Self.eventPoint(axX: axX, axY: axY)
        activateApplication()
        CGWarpMouseCursorPosition(cg)
        if let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                               mouseCursorPosition: cg, mouseButton: .left) {
            // Прямая доставка своему процессу: HID-tap от себя же окно
            // может не принять (фокус/блокировка), postToPid — надёжно.
            event.postToPid(getpid())
        }
        var report: [String: Any] = [
            "ok": true,
            "source": "mouseMove",
            "ax": ["x": axX, "y": axY],
            "point": ["x": Double(cg.x), "y": Double(cg.y)]
        ]
        report["hit"] = hitChain(atScreenPoint: cocoa)
        lastCommand = report
        Self.appendLog(report)
        return report
    }

    /// Кликнуть левой кнопкой в экранной точке (AX-координаты): сначала
    /// движение курсора, после паузы настоящей пары down/up через HID.
    ///
    /// - Input: `axX`, `axY` — точка в AX-координатах.
    /// - Output: отчёт `queued` (события постятся асинхронно, как wheel).
    /// - What: `moveMouse`, затем через 250 мс mouseDown+mouseUp в той же
    ///   точке — приложение видит обычный клик по хит-тесту.
    /// - Dependencies: `moveMouse`, `CGEvent`.
    package func clickMouse(axX: Double, axY: Double) -> [String: Any] {
        postMouseClick(axX: axX, axY: axY, right: false)
    }

    /// Правый клик в экранной точке: открывает контекстное меню так же, как
    /// живая мышь (owner directive 2026-12-14 — API должно давать полное
    /// управление, включая удалённое).
    ///
    /// - Input: `axX`, `axY` — точка в AX-координатах.
    /// - Output: отчёт `source: rightClick`, события асинхронные.
    /// - What: тот же путь, что у левого клика, но rightMouseDown/rightMouseUp.
    /// - Dependencies: `postMouseClick`.
    package func rightClickMouse(axX: Double, axY: Double) -> [String: Any] {
        postMouseClick(axX: axX, axY: axY, right: true)
    }

    /// Типы HID-событий клика. Чистая функция: покрыта без окна и событий.
    ///
    /// - Input: `right` — какой кнопкой кликаем.
    /// - Output: down/up типы CGEvent и кнопка события.
    /// - What: левая пара (leftMouseDown/Up) или правая (rightMouseDown/Up).
    /// - Dependencies: CoreGraphics.
    package static func clickEventTypes(right: Bool)
        -> (down: CGEventType, up: CGEventType, button: CGMouseButton) {
        right ? (.rightMouseDown, .rightMouseUp, .right)
              : (.leftMouseDown, .leftMouseUp, .left)
    }

    /// HID-события одного клика: движение уже сделано, здесь только пара down/up.
    ///
    /// - Input: `axX`/`axY` — точка AX; `right` — кнопка.
    /// - Output: отчёт `queued` с источником mouseClick/rightClick.
    /// - What: `moveMouse`, затем через 250 мс down+up выбранной кнопки.
    /// - Dependencies: `moveMouse`, `clickEventTypes`, `CGEvent`.
    private func postMouseClick(axX: Double, axY: Double, right: Bool) -> [String: Any] {
        guard mouseWindow() != nil else {
            return ["ok": false, "error": "no window"]
        }
        let cg = Self.eventPoint(axX: axX, axY: axY)
        _ = moveMouse(axX: axX, axY: axY)
        let types = Self.clickEventTypes(right: right)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            for type in [types.down, types.up] {
                if let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                       mouseCursorPosition: cg, mouseButton: types.button) {
                    event.postToPid(getpid())
                }
            }
        }
        let report: [String: Any] = [
            "ok": true,
            "source": right ? "rightClick" : "mouseClick",
            "queued": true,
            "ax": ["x": axX, "y": axY],
            "point": ["x": Double(cg.x), "y": Double(cg.y)]
        ]
        lastCommand = report
        Self.appendLog(report)
        return report
    }

    /// - Input: `report` — отчёт для лога.
    /// - Output: нет.
    /// - What: пишет JSON-строку с ISO-меткой в лог-файл.
    /// - Dependencies: `MyCoderPaths.logFile`, `JSONSerialization`, `ISO8601DateFormatter`.
    private static func appendLog(_ report: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(json)\n"
        let url = MyCoderPaths.logFile(
            name: "scroll.log",
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
        LogFile.append(line, to: url)
    }
}
