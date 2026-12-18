import Foundation

/// Pure startup readiness rules shared by the AppState connection bridge and
/// Foundation-only regression tests. A connection is never inferred from a
/// stale AppState value: only the completed health result may establish it.
package enum ServerConnectionReadinessLogic {
    /// - Input: флаг соединения и здоровье health.
    /// - Output: true, если health явно здоров.
    /// - What: без ответа health считает соединение неготовым.
    /// - Dependencies: нет.
    package static func appStateConnectionState(isConnected: Bool, healthHealthy: Bool?) -> Bool {
        guard let healthHealthy else { return false }
        return healthHealthy
    }

    /// - Input: соединение и health.
    /// - Output: true, если health истинно здоров и соединение есть.
    /// - What: грузить модели только при здоровом сервере.
    /// - Dependencies: нет.
    package static func shouldLoadServerModels(isConnected: Bool, healthHealthy: Bool?) -> Bool {
        guard healthHealthy == true else { return false }
        return isConnected
    }
}
