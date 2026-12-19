import Foundation

import MyCoderCore
import MyCoderStorage
extension MyCoderAPIServer {
    // MARK: - Screenshot API

    /// GET /api/screenshot — capture the app's own window (no Screen Recording
    /// permission needed) and return it as PNG. Supports `?path=/abs/out.png`
    /// to write to a file instead of returning base64.
    /// - Input: `query` — String
    /// - Output: String
    /// - What: GET /api/screenshot — capture the app's own window (no Screen Recording permission needed) and return it as PNG. Supports `?path=/abs/out.png` to write to a file instead of returning base64.
    /// - Dependencies: `AppWindowCapture.capture`, `AppWindowCapture.defaultURL`, `AppWindowCapture.write`
    package func handleScreenshot(query: String = "") async -> String {
        let requestedPath = query.components(separatedBy: "&")
            .first(where: { $0.hasPrefix("path=") })
            .flatMap { String($0.dropFirst("path=".count)) }
            .map { ($0 as NSString).expandingTildeInPath }
        let result = await Self.mainRead { () -> [String: Any] in
            guard let shot = AppWindowCapture.capture() else {
                return ["ok": false, "error": "no visible window content to capture"]
            }
            let target: URL
            if let requestedPath {
                target = URL(fileURLWithPath: requestedPath)
            } else {
                target = AppWindowCapture.defaultURL()
            }
            do {
                try AppWindowCapture.write(shot, to: target)
                return [
                    "ok": true,
                    "method": shot.method,
                    "width": shot.width,
                    "height": shot.height,
                    "windowTitle": shot.windowTitle,
                    "path": target.path,
                    "base64": shot.pngData.base64EncodedString()
                ]
            } catch {
                return ["ok": false, "error": "capture failed: \(error.localizedDescription)"]
            }
        }
        return jsonResponse(result)
    }


    /// Возвращает мост вкладки провайдера (provider-default) или nil,
    /// если движок не готов.
    @MainActor
    /// - Input: `id` — String?, `fallbackVendor` — String?
    /// - Output: AntiBrowserAutomationBridge?
    /// - What: Возвращает мост вкладки провайдера (provider-default) или nil, если движок не готов.
    /// - Dependencies: `AntiBrowserAutomationBridge`, `EngineStatusCenter.shared`, `WebProviderStore.load`, `AntiBrowserTabManager.makeKey`, `AntiBrowserTabManager.shared`
    package func engineBridge(forProviderID id: String?) -> AntiBrowserAutomationBridge? {
        let engineReady = isEngineReadyForBridge
            ?? { (try? EngineStatusCenter.shared.requireEngine()) != nil }
        guard engineReady() else { return nil }
        var providerID = id ?? ""
        if providerID.hasPrefix("web:") {
            providerID = String(providerID.dropFirst(4))
        }
        guard !providerID.isEmpty else { return nil }
        let key = AntiBrowserTabManager.makeKey(providerID: providerID,
                                               projectID: "global",
                                               chatID: "provider-default")
        return AntiBrowserTabManager.shared.bridge(tabKey: key)
    }

    /// - Input: `body` — JSON со script.
    /// - Output: JSON-ответ с результатом JS.
    /// - What: валидирует script и выполняет его в браузере.
    /// - Dependencies: `JSONSerialization`, `jsonResponse`, `BrowserAutomationBridge`.
    package func handleEvaluate(body: String) async -> String {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let script = json["script"] as? String else {
            return jsonResponse(["error": "script is required"])
        }
        let targetKey = json["webview"] as? String
        var result: Any?
        if let bridge = await engineBridge(forProviderID: targetKey) {
            result = try? await bridge.evaluateJS(script)
        }
        if let result = result {
            if let dict = result as? [String: Any] {
                return jsonResponse(dict)
            } else if let arr = result as? [Any] {
                return jsonResponse(["result": arr])
            } else if let str = result as? String {
                return jsonResponse(["result": str])
            } else {
                return jsonResponse(["result": "\(result)"])
            }
        }
        return jsonResponse(["result": NSNull()])
    }

    /// - Input: нет.
    /// - Output: JSON-ответ со списком webview.
    /// - What: проверяет готовность приложения и собирает webview-и.
    /// - Dependencies: `mainRead`, `jsonResponse`.
    package func handleWebviews() async -> String {
        guard await Self.mainRead({ currentAppState() != nil }) else {
            return jsonResponse(["error": "app not ready"])
        }
        var result: [String: String] = [:]
        for (key, bridge) in await AntiBrowserTabManager.shared.allBridges() {
            result[key] = (try? await bridge.currentURL()) ?? ""
        }
        return jsonResponse(result)
    }

}
