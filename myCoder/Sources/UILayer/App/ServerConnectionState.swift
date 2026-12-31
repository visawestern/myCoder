import Foundation
import Observation

import MyCoderCore
import MyCoderServices

/// Подключение к серверу MiMo Serve: адрес, связь, каталог провайдеров
/// сервера и менеджер подключения.
///
/// Свой владелец вместо полей `AppState` (книга, п. 3.2): изменение не будит
/// подписчиков `AppState`, а представление, прочитавшее поле, следит именно
/// за ним (`@Observable`).
@MainActor
@Observable
package final class ServerConnectionState {
    /// Exact read receipt; not a second readiness or permission flag.
    @ObservationIgnored var accessConfigReadID: UUID?
    /// App-local routed reader authority; a disconnect or reconnection retires old receipts.
    @ObservationIgnored var routedRoleConnectionEpoch = UUID()
    package var serverConnected = false
    package var serverHost = "127.0.0.1"
    package var serverPort = 4096
    package var serverProviders: [MimoProviderResponse] = []
    /// MiMo Serve connection manager (optional: no server configured).
    package var serverConnectionManager: MimoServeConnectionManager? = nil

    /// - Input: нет.
    /// - Output: состояние по умолчанию.
    /// - What: адрес и менеджер задаёт инициализатор `AppState`.
    /// - Dependencies: нет.
    package init() {}
}

/// Прежние имена полей для кода и привязок `$appState.…` (книга, п. 3.2).
extension AppState {
    package var serverConnected: Bool {
        get { server.serverConnected }
        set {
            if !newValue {
                server.accessConfigReadID = nil
                server.routedRoleConnectionEpoch = UUID()
            }
            server.serverConnected = newValue
        }
    }
    package var serverHost: String {
        get { server.serverHost }
        set {
            if !server.serverHost.utf8.elementsEqual(newValue.utf8) { server.routedRoleConnectionEpoch = UUID() }
            server.serverHost = newValue
        }
    }
    package var serverPort: Int {
        get { server.serverPort }
        set {
            if server.serverPort != newValue { server.routedRoleConnectionEpoch = UUID() }
            server.serverPort = newValue
        }
    }
    package var serverProviders: [MimoProviderResponse] {
        get { server.serverProviders }
        set { server.serverProviders = newValue }
    }
    package var serverConnectionManager: MimoServeConnectionManager? {
        get { server.serverConnectionManager }
        set {
            if server.serverConnectionManager !== newValue {
                server.accessConfigReadID = nil
                server.routedRoleConnectionEpoch = UUID()
            }
            server.serverConnectionManager = newValue
        }
    }
}
