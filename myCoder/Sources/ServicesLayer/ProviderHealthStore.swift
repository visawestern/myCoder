import Foundation
import Observation

import MyCoderCore
import MyCoderStorage
/// Живое состояние провайдеров по последним ответам (книга, п. 7.3):
/// точка в статус-баре и подсказка читают его, а стрим пишет сюда ok/лимит/
/// ключ/недоступность. Ключ — id провайдера. Одно хранилище на
/// `AppEnvironment` (книга, п. 3.4); `@Observable`: точка перерисуется при
/// смене состояния.
@MainActor
@Observable
package final class ProviderHealthStore {
    package private(set) var states: [String: ProviderHealthState] = [:]
    /// Последний принятый отчёт по каждому провайдеру: момент отправки
    /// нужен, чтобы запоздалый ответ на старый запрос не затёр свежий.
    @ObservationIgnored private var reports: [String: ProviderHealthReport] = [:]

    /// - Input: нет.
    /// - Output: пустое хранилище.
    /// - What: одно на `AppEnvironment`; в тестах — своё.
    /// - Dependencies: нет.
    package init() {}

    /// - Input: отчёт транспорта: провайдер, захваченный при отправке,
    ///   состояние по его ответу и момент отправки запроса.
    /// - Output: нет.
    /// - What: применяет `ProviderHealthRecordLogic`: пишет только под
    ///   провайдером отчёта и не даёт ответу на более старый запрос затереть
    ///   ответ на более новый.
    /// - Dependencies: `ProviderHealthRecordLogic.accepts`, `.apply`.
    package func record(_ report: ProviderHealthReport) {
        guard ProviderHealthRecordLogic.accepts(report, over: reports[report.providerID]) else { return }
        reports = ProviderHealthRecordLogic.apply(report, to: reports)
        states[report.providerID] = report.state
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
        reports.removeAll()
    }
}
