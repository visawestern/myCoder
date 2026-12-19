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
    /// Кэш статуса выбранного провайдера: служебный, представления за ним
    /// не следят (они читают `connectivity`).
    @ObservationIgnored package var connectedCache: (key: String, value: Bool, at: Date)?

    /// - Input: нет.
    /// - Output: пустое состояние.
    /// - What: заполняется проверками связи и загрузкой моделей.
    /// - Dependencies: нет.
    package init() {}
}
