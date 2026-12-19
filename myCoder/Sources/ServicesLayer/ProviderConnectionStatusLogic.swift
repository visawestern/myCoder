import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProviderConnectionStatusLogic {
    /// - Input: выбранный id, серверные провайдеры, флаг подключения, host, port.
    /// - Output: подпись endpoint-а для статуса провайдера.
    /// - What: для серверного провайдера показывает адрес, иначе имя провайдера.
    /// - Dependencies: нет.
    package static func endpointLabel(
        selectedID: String,
        serverProviderIDs: [String],
        serverConnected: Bool,
        serverHost: String,
        serverPort: Int
    ) -> String {
        guard !selectedID.isEmpty else { return "" }
        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedID.hasPrefix("web:"), serverConnected,
              serverProviderIDs.contains(selectedID),
              !host.isEmpty,
              (1...65535).contains(serverPort) else {
            return selectedID
        }
        return "\(host):\(serverPort)"
    }

    /// - Input: выбранный id, серверные провайдеры, флаги сервера/web/локального.
    /// - Output: true, если выбранный провайдер доступен.
    /// - What: комбинирует серверное подключение, web-статус и локальную доступность.
    /// - Dependencies: нет.
    package static func isConnected(
        selectedID: String,
        serverProviderIDs: [String],
        serverConnected: Bool,
        webConnected _: Bool?,
        localEnabled: Bool,
        customReady: Bool,
        remembered: Bool?
    ) -> Bool {
        guard !selectedID.isEmpty, !selectedID.hasPrefix("web:") else { return false }
        if serverProviderIDs.contains(selectedID) {
            return serverConnected
        }
        if let remembered {
            return remembered
        }
        if localEnabled || customReady {
            return true
        }
        return false
    }
}
