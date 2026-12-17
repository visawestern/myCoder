import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
/// Живое состояние провайдеров по последним ответам (книга, п. 7.3):
/// точка в статус-баре и подсказка читают его, а стрим пишет сюда ok/лимит/
/// ключ/недоступность. Ключ — id провайдера.
@MainActor
package final class ProviderHealthStore: ObservableObject {
    package static let shared = ProviderHealthStore()

    @Published package private(set) var states: [String: ProviderHealthState] = [:]

    package init() {}

    /// - Input: состояние и id провайдера.
    /// - Output: нет.
    /// - What: заменяет состояние провайдера последним ответом.
    /// - Dependencies: нет.
    package func record(_ state: ProviderHealthState, providerID: String) {
        guard !providerID.isEmpty else { return }
        states[providerID] = state
    }

    /// - Input: id провайдера.
    /// - Output: последнее состояние или nil.
    /// - What: чтение для UI.
    /// - Dependencies: нет.
    package func state(for providerID: String) -> ProviderHealthState? {
        states[providerID]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: сброс (тесты или выход).
    /// - Dependencies: нет.
    package func clear() {
        states.removeAll()
    }
}
