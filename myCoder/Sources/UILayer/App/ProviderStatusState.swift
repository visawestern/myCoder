import Foundation
import Observation

/// Состояние связи с провайдерами (книга, п. 3.2): свой владелец вместо
/// полей `AppState`. Опрос провайдеров меняет его часто; лента чата и
/// остальные подписчики `AppState` от этого не перерисовываются, а
/// представление, прочитавшее поле, следит именно за ним (`@Observable`).
@MainActor
@Observable
package final class ProviderStatusState {
    /// id провайдера → последний известный результат проверки связи.
    package var connectivity: [String: Bool] = [:]
    /// Per-provider result of the last model refresh. Exposed in Settings so a
    /// bad URL, authentication failure, or unsupported response is actionable
    /// instead of looking like a mysterious empty model list.
    package var modelLoadMessages: [String: String] = [:]
    private struct CachedConnection {
        let providerID: String
        let remembered: Bool?
        let value: Bool
        let at: Date
    }

    @ObservationIgnored private var connectedCache: CachedConnection?
    private static let cacheTTL: TimeInterval = 5

    /// - Input: нет.
    /// - Output: пустое состояние.
    /// - What: заполняется проверками связи и загрузкой моделей.
    /// - Dependencies: нет.
    package init() {}

    /// - Input: selected provider, time, and how to resolve its status.
    /// - Output: current connection status.
    /// - What: avoids repeated configuration reads only while the observed result is unchanged.
    /// - Dependencies: `connectivity`, `CachedConnection`.
    package func connectionStatus(for providerID: String, now: Date = Date(),
                                  resolve: (Bool?) -> Bool) -> Bool {
        // Always read the observed field, including on a warm cache hit.
        let remembered = connectivity[providerID]
        if let cache = connectedCache, cache.providerID == providerID,
           cache.remembered == remembered, now.timeIntervalSince(cache.at) < Self.cacheTTL {
            return cache.value
        }
        let value = resolve(remembered)
        connectedCache = CachedConnection(providerID: providerID, remembered: remembered, value: value, at: now)
        return value
    }

    /// - Input: none.
    /// - Output: none; the next status lookup re-reads its inputs.
    /// - What: invalidates after configuration changes not represented by the probe result.
    /// - Dependencies: `connectedCache`.
    package func invalidateConnectionCache() {
        connectedCache = nil
    }
}
