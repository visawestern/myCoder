import Foundation

import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension MyCoderAPIServer {
    /// Only an unbound diagnostic fixture may use the process scanner.
    @MainActor private var selectedScrollBridge: ChatScrollBridge? {
        if let state = currentAppState() { return state.environment.chatScrollBridge }
        return appStateProvider == nil ? .shared : nil
    }

    // MARK: - Scroll API

    /// GET /api/scroll — report the live chat scroll state: offset, content
    /// range, whether the bottom is visible, the last command, and (with
    /// `?samples=1`) recent offset samples. This is the read side of the
    /// scroll diagnostics.
    /// - Input: `query` — String
    /// - Output: String
    /// - What: GET /api/scroll — report the live chat scroll state: offset, content range, whether the bottom is visible, the last command, and (with `?samples=1`) recent offset samples. This is the read side of the scroll diagnostics.
    /// - Dependencies: `ChatScrollBridge.shared`
    package func handleScroll(query: String = "") async -> String {
        let sampleLimit = query.components(separatedBy: "&")
            .first(where: { $0.hasPrefix("samples=") })
            .flatMap { Int($0.dropFirst("samples=".count)) } ?? 0
        let state = await Self.mainRead { () -> [String: Any] in
            guard let bridge = self.selectedScrollBridge else { return ["ok": false, "error": "No active window"] }
            return bridge.state(
                includeSamples: sampleLimit > 0,
                sampleLimit: sampleLimit > 0 ? min(sampleLimit, 200) : 0
            )
        }
        return jsonResponse(state)
    }

    /// POST /api/scroll — drive the chat scroll. Body:
    ///   { "action": "scrollBy" | "toTop" | "toBottom" | "toAnchor" | "wheel",
    ///     "pixels": 240,            // scrollBy: px (positive down)
    ///     "direction": "up"|"down", // wheel only
    ///     "times": 40,              // wheel only
    ///     "intervalMs": 16,         // wheel only
    ///     "anchor": "<messageId>" } // toAnchor only
    /// Движок мыши (owner directive 2026-12-06): действия
    /// `mouseMove`/`mouseClick` с `"x"`, `"y"` — экранная точка в
    /// AX-координатах (верхний левый угол, кадры из `ui.tree`); курсор
    /// ставится внутрь окна приложения настоящим warp + HID-событиями.
    /// - Input: `body` — String, `query` — String
    /// - Output: String
    /// - What: POST /api/scroll — drive the chat scroll. Body: { "action": "scrollBy" | "toTop" | "toBottom" | "toAnchor" | "wheel", "pixels": 240,            // scrollBy: px (positive down) "direction": "up"|"down", // wheel only "times": 40,              // wheel only "intervalMs": 16,         // wheel only "anchor": "<messageId>" } // toAnchor only Движок мыши (owner directive 2026-12-06): действия `mouseMove`/`mouseClick` с `"x"`, `"y"` — экранная точка в AX-координатах (верхний левый угол, кадры из `ui.tree`); курсор ставится внутрь окна приложения настоящим warp + HID-событиями.
    /// - Dependencies: `JSONSerialization.jsonObject`, `ChatScrollBridge.shared`, `NSNumber`, `Numbers`
    package func handleScroll(body: String, query: String = "") async -> String {
        let data = body.data(using: .utf8)
        let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let action = json?["action"] as? String ?? ""
        let receivedAt = Date()
        let result = await Self.mainRead { () -> [String: Any] in
            guard let bridge = self.selectedScrollBridge else { return ["ok": false, "error": "No active window"] }
            let taskStartedAt = Date()
            // diag дописывается к КАЖДОМУ ответу явно: прежний defer мутировал
            // локальную копию после вычисления `return result`, поэтому diag
            // никогда не попадал в тело ответа (баг, найденный тестом
            // 2026-11-18 — workMs/waitMs были мёртвыми полями).
            /// - Input: `body` — ответ без диагностики.
            /// - Output: тот же ответ с `diag.waitMs` и `diag.workMs`.
            /// - What: досчитывает тайминги ожидания и работы.
            /// - Dependencies: `taskStartedAt`, `receivedAt`.
            func finish(_ body: [String: Any]) -> [String: Any] {
                var body = body
                var diag = body["diag"] as? [String: Any] ?? [:]
                diag["waitMs"] = (taskStartedAt.timeIntervalSince(receivedAt) * 1000).rounded()
                diag["workMs"] = ((Date().timeIntervalSince(taskStartedAt)) * 1000).rounded()
                body["diag"] = diag
                return body
            }
            guard !action.isEmpty else {
                return finish(["ok": false,
                               "error": "action is required (scrollBy|toTop|toBottom|toAnchor|wheel)"])
            }
            switch action {
            case "scrollBy":
                guard let pixels = json?["pixels"] as? Double else {
                    return finish(["ok": false, "error": "pixels required (Double)"])
                }
                return finish(bridge.scrollBy(
                    pixels: CGFloat(pixels),
                    source: "api"
                ))
            case "toTop":
                return finish(bridge.scrollToTop(source: "api"))
            case "toBottom":
                return finish(bridge.scrollToBottom(source: "api"))
            case "toAnchor":
                guard let anchor = json?["anchor"] as? String, !anchor.isEmpty else {
                    return finish(["ok": false, "error": "anchor required (messageId)"])
                }
                return finish(bridge.scroll(toAnchor: anchor))
            case "wheel":
                guard let pixels = json?["pixels"] as? NSNumber else {
                    return finish(["ok": false, "error": "pixels required (Int)"])
                }
                let direction = json?["direction"] as? String ?? "down"
                let times = (json?["times"] as? Int) ?? 20
                let intervalMs = (json?["intervalMs"] as? Int) ?? 16
                return finish(bridge.postWheel(
                    pixels: pixels.int32Value,
                    times: times,
                    intervalMilliseconds: intervalMs,
                    direction: direction
                ))
            case "mouseMove", "mouseClick":
                guard let x = json?["x"] as? NSNumber,
                      let y = json?["y"] as? NSNumber else {
                    return finish(["ok": false, "error": "x and y required (Numbers)"])
                }
                if action == "mouseMove" {
                    return finish(bridge.moveMouse(
                        axX: x.doubleValue, axY: y.doubleValue))
                }
                return finish(bridge.clickMouse(
                    axX: x.doubleValue, axY: y.doubleValue))
            case "debugHit":
                return finish(bridge.hitChain())
            default:
                return finish(["ok": false, "error": "unknown action \(action)"])
            }
        }
        return jsonResponse(result)
    }
}
