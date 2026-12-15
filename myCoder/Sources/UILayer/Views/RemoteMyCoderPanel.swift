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
    @State private var status = "Не подключено"
    @State private var stateText = "{}"
    @State private var remoteImage: NSImage?

    package var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("Удалённый myCoder")).interfaceFont(size: 18, weight: .semibold)
                .foregroundColor(Color.mimo.textPrimary)

            HStack(spacing: 8) {
                TextField(L.t("Хост"), text: $host).zcodeTextFieldStyle()
                TextField(L.t("Порт"), text: $port).zcodeTextFieldStyle().frame(width: 80)
                SecureField(L.t("Токен"), text: $token).zcodeTextFieldStyle()
                SecureField(L.t("Ключ сессии"), text: $sessionKey).zcodeTextFieldStyle()
                Button(L.t("Подключиться")) { runConnect() }
                    .buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand)
                Button(L.t("Отключиться")) { runDisconnect() }
                    .buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.textSecondary)
            }

            HStack(spacing: 8) {
                TextField(L.t("Действие (например app.sidebar.toggle)"), text: $actionName)
                    .zcodeTextFieldStyle()
                TextField(L.t("Параметры JSON"), text: $actionParams).zcodeTextFieldStyle()
                Button(L.t("Выполнить")) { runAction() }
                    .buttonStyle(HandCursorButtonStyle()).foregroundColor(Color.mimo.brand)
                Button(L.t("Скриншот")) { runScreenshot() }
                    .buttonStyle(HandCursorButtonStyle())
                Button(L.t("Обновить")) { runState() }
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
                        Text(L.t("Скриншот удалённого окна появится здесь"))
                            .foregroundColor(Color.mimo.textMuted)
                    }
                }
                .frame(minWidth: 320)
            }
            .frame(minHeight: 420)

            HStack {
                Spacer()
                Button(L.t("Закрыть")) { dismiss() }
                    .buttonStyle(HandCursorButtonStyle())
            }
        }
        .padding(20)
        .frame(width: 900, height: 640)
        .background(Color.mimo.background)
    }

    // MARK: - Actions

    private func runConnect() {
        Task {
            let portNumber = Int(port) ?? Int(RemoteMyCoderSession.tlsPort)
            let params: [String: Any] = ["host": host, "port": portNumber,
                                         "token": token, "sessionKey": sessionKey]
            do {
                let result = try await AppActionRouter.shared.perform(
                    action: "remote.connect", params: params, appState: appState)
                status = "Подключено: \(result["sessionId"] as? String ?? "ok")"
                await refreshState()
            } catch { status = "Ошибка: \(error.localizedDescription)" }
        }
    }

    private func runDisconnect() {
        Task {
            _ = try? await AppActionRouter.shared.perform(
                action: "remote.disconnect", params: [:], appState: appState)
            status = "Отключено"
            stateText = "{}"
            remoteImage = nil
        }
    }

    private func runState() {
        Task { await refreshState() }
    }

    private func refreshState() async {
        do {
            let result = try await AppActionRouter.shared.perform(
                action: "remote.state", params: ["refresh": true], appState: appState)
            stateText = Self.pretty(result)
            status = "Состояние обновлено"
        } catch { status = "Ошибка: \(error.localizedDescription)" }
    }

    private func runAction() {
        Task {
            guard let data = actionParams.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                status = "Параметры должны быть JSON-объектом"
                return
            }
            do {
                let result = try await AppActionRouter.shared.perform(
                    action: "remote.invoke",
                    params: ["action": actionName, "params": object],
                    appState: appState)
                status = "Выполнено: \(Self.pretty(result))"
                await refreshState()
            } catch { status = "Ошибка: \(error.localizedDescription)" }
        }
    }

    private func runScreenshot() {
        Task {
            do {
                _ = try await AppActionRouter.shared.perform(
                    action: "remote.screenshot", params: [:], appState: appState)
                if let data = RemoteActionDisplay.screenshot {
                    remoteImage = NSImage(data: data)
                    status = "Скриншот удалённого окна получен (\(data.count) байт)"
                }
            } catch { status = "Ошибка: \(error.localizedDescription)" }
        }
    }

    private static func pretty(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
