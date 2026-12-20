import SwiftUI
import AppKit

/// Панель «второго окна»: живое состояние удалённого myCoder, произвольные
/// действия и внутренний скриншот удалённого приложения.
package struct RemoteMyCoderPanel: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var host = "127.0.0.1"
    @State private var port = String(RemoteMyCoderSession.tlsPort)
    @State private var token = ""
    @State private var sessionKey = ""
    @State private var actionName = "app.state"
    @State private var actionParams = "{}"
    @State private var status = L.t("Not connected")
    @State private var stateText = "{}"
    @State private var remoteImage: NSImage?

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("Remote myCoder")).interfaceFont(size: 18, weight: .semibold)
                .foregroundColor(Color.mimo.textPrimary)

            HStack(spacing: 8) {
                TextField(L.t("Host"), text: $host).zcodeTextFieldStyle()
                TextField(L.t("Port"), text: $port).zcodeTextFieldStyle().frame(width: 80)
                SecureField(L.t("Token"), text: $token).zcodeTextFieldStyle()
                SecureField(L.t("Session key"), text: $sessionKey).zcodeTextFieldStyle()
                Button(L.t("Connect")) { runConnect() }
                    .buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand)
                Button(L.t("Disconnect")) { runDisconnect() }
                    .buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.textSecondary)
            }

            HStack(spacing: 8) {
                TextField(L.t("Action (e.g. app.sidebar.toggle)"), text: $actionName)
                    .zcodeTextFieldStyle()
                TextField(L.t("Parameters JSON"), text: $actionParams).zcodeTextFieldStyle()
                Button(L.t("Run")) { runAction() }
                    .buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand)
                Button(L.t("Screenshot")) { runScreenshot() }
                    .buttonStyle(HandCursorButtonStyle())
                Button(L.t("Refresh")) { runState() }
                    .buttonStyle(HandCursorButtonStyle())
            }

            Text(status).interfaceFont(size: 12).foregroundColor(Color.mimo.textSecondary)

            HSplitView {
                ScrollView {
                    Text(stateText)
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(minWidth: 360)

                Group {
                    if let image = remoteImage {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Text(L.t("The remote window screenshot will appear here"))
                            .foregroundColor(Color.mimo.textMuted)
                    }
                }
                .frame(minWidth: 320)
            }
            .frame(minHeight: 420)

            HStack {
                Spacer()
                Button(L.t("Close")) { dismiss() }
                    .buttonStyle(HandCursorButtonStyle())
            }
        }
        .padding(20)
        .frame(width: 900, height: 640)
        .background(Color.mimo.background)
    }

    // MARK: - Actions

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отправляет remote.connect с host/port/token и обновляет статус.
    /// - Dependencies: `AppActionRouter.shared.perform`, `host`, `port`, `token`, `sessionKey`.
    private func runConnect() {
        Task {
            let portNumber = Int(port) ?? Int(RemoteMyCoderSession.tlsPort)
            let params: [String: Any] = ["host": host, "port": portNumber,
                                         "token": token, "sessionKey": sessionKey]
            do {
                let result = try await AppActionRouter.shared.perform(
                    action: "remote.connect", params: params, appState: appState)
                status = L.t("Connected: %@", result["sessionId"] as? String ?? "ok")
                await refreshState()
            } catch { status = L.t("Error: %@", error.localizedDescription) }
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отправляет remote.disconnect и ставит статус.
    /// - Dependencies: `AppActionRouter.shared.perform`.
    private func runDisconnect() {
        Task {
            _ = try? await AppActionRouter.shared.perform(
                action: "remote.disconnect", params: [:], appState: appState)
            status = L.t("Disconnected")
            stateText = "{}"
            remoteImage = nil
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: запускает обновление состояния в фоне.
    /// - Dependencies: `refreshState`.
    private func runState() {
        Task { await refreshState() }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: запрашивает remote.state и показывает pretty-результат/ошибку.
    /// - Dependencies: `AppActionRouter.shared.perform`, `pretty`.
    private func refreshState() async {
        do {
            let result = try await AppActionRouter.shared.perform(
                action: "remote.state", params: ["refresh": true], appState: appState)
            stateText = Self.pretty(result)
            status = L.t("State refreshed")
        } catch { status = L.t("Error: %@", error.localizedDescription) }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: парсит actionParams как JSON-объект и выполняет действие.
    /// - Dependencies: `AppActionRouter.shared.perform`, `JSONSerialization`.
    private func runAction() {
        Task {
            guard let data = actionParams.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                status = L.t("Parameters must be a JSON object")
                return
            }
            do {
                let result = try await AppActionRouter.shared.perform(
                    action: "remote.invoke",
                    params: ["action": actionName, "params": object],
                    appState: appState)
                status = L.t("Done: %@", Self.pretty(result))
                await refreshState()
            } catch { status = L.t("Error: %@", error.localizedDescription) }
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: вызывает remote.screenshot и обновляет статус.
    /// - Dependencies: `AppActionRouter.shared.perform`.
    private func runScreenshot() {
        Task {
            do {
                _ = try await AppActionRouter.shared.perform(
                    action: "remote.screenshot", params: [:], appState: appState)
                if let data = appState.uiServices.remoteDisplay.screenshot {
                    remoteImage = NSImage(data: data)
                    status = L.t("Remote window screenshot received (%d bytes)", data.count)
                }
            } catch { status = L.t("Error: %@", error.localizedDescription) }
        }
    }

    /// - Input: словарь.
    /// - Output: pretty JSON с сортировкой ключей или `{}`.
    /// - What: сериализует объект для отображения.
    /// - Dependencies: `JSONSerialization`.
    private static func pretty(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
