import Foundation

/// Один ответ провайдера для индикатора здоровья (книга, п. 7.3).
///
/// `providerID` — провайдер, которому физически ушёл запрос (цель ротации,
/// захваченная при отправке), а не провайдер, выбранный в UI на момент
/// ответа. `dispatchedAt` — монотонная отметка отправки запроса. Перевод системных
/// часов не меняет порядок ответов и их привязку к провайдеру.
package struct ProviderHealthReport: Equatable, Sendable {
    package let providerID: String
    package let state: ProviderHealthState
    package let dispatchedAt: ContinuousClock.Instant

    /// - Input: id провайдера, получившего запрос; состояние по его ответу;
    ///   момент отправки этого запроса.
    /// - Output: отчёт.
    /// - What: значение, которое транспорт передаёт в хранилище здоровья.
    /// - Dependencies: нет.
    package init(providerID: String, state: ProviderHealthState, dispatchedAt: ContinuousClock.Instant) {
        self.providerID = providerID
        self.state = state
        self.dispatchedAt = dispatchedAt
    }
}

/// Правило записи ответа в хранилище здоровья провайдеров (книга, п. 7.3).
///
/// Контракт:
/// - ответ пишется только под своим `providerID`: отчёт A никогда не меняет
///   запись B (переключение модели в UI на запись не влияет);
/// - отчёт с пустым `providerID` отбрасывается;
/// - из двух ответов одного провайдера побеждает ответ на запрос, ушедший
///   позже; при равном времени отправки — пришедший последним. Поэтому
///   запоздалый 429 на запрос A показывается у A, пока у A нет ответа на
///   более новый запрос, а следующий успешный запрос A снимает предупреждение.
package enum ProviderHealthRecordLogic {
    /// - Input: записи по id провайдера и новый отчёт.
    /// - Output: записи после применения отчёта.
    /// - What: заменяет запись провайдера отчёта, если отчёт не старее
    ///   уже записанного; записи других провайдеров не трогает.
    /// - Dependencies: нет.
    package static func apply(_ report: ProviderHealthReport,
                              to entries: [String: ProviderHealthReport]) -> [String: ProviderHealthReport] {
        guard accepts(report, over: entries[report.providerID]) else { return entries }
        var updated = entries
        updated[report.providerID] = report
        return updated
    }

    /// - Input: новый отчёт и текущая запись того же провайдера (или nil).
    /// - Output: true, если отчёт должен заменить запись.
    /// - What: пустой id — нет; запрос ушёл раньше записанного — нет.
    /// - Dependencies: нет.
    package static func accepts(_ report: ProviderHealthReport, over current: ProviderHealthReport?) -> Bool {
        guard !report.providerID.isEmpty else { return false }
        guard let current else { return true }
        return report.dispatchedAt >= current.dispatchedAt
    }
}
