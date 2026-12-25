import Foundation

/// Сервисы окна из слоя интерфейса (книга улучшений, п. 3.4).
///
/// Пара к `AppEnvironment`: там сервисы движка и хода, здесь — то, что
/// живёт только в UI-слое и раньше было общими статическими экземплярами.
/// Контейнер создаёт `AppState` и отдаёт вниз: вью — через окружение
/// SwiftUI (`@Environment(AppUIServices.self)`) или `appState.uiServices`,
/// роутер действий — параметрами обработчиков. У каждого окна (и у каждого
/// теста) свой пул текстовых view, своя сессия мастера ТЗ, свой режим CEO
/// и свой клиент удалённого доступа.
///
/// `Observable` без наблюдаемых свойств: нужен только для
/// `.environment(_:)` — смена контейнера не перерисовывает вью.
@MainActor
package final class AppUIServices: Observable {
    /// Готовые текстовые view ленты с выполненной раскладкой.
    package let textViewPool: RenderedTextViewPool
    package let visibleProseOpeningTiming = PassiveVisibleProseOpeningTiming(
        enabled: ProcessInfo.processInfo.environment["MYCODER_QA_VISIBLE_PROSE_OPENING"] == "1")
    /// Кэш проверок здоровья MCP-серверов и лимит параллельных проверок.
    package let mcpHealth: MCPHealthSession
    /// Сессии мастера ТЗ по проектам окна.
    package let specWizard: SpecWizardSessionStore
    /// Вставка из буфера в композер активного чата.
    package let paste: ChatPasteCoordinator
    /// Автономный режим CEO для REST-действий `ceo.*`.
    package let ceo: CEOModeController
    /// Клиент удалённого myCoder для действий `remote.*`.
    package let remote: any RemoteControlling
    /// Последний снимок и скриншот удалённого окна для панели.
    package let remoteDisplay: RemoteActionDisplay

    /// - Input: необязательные режим CEO и клиент удалённого доступа
    ///   (тест подставляет свои; nil — рабочие экземпляры).
    /// - Output: контейнер со своими экземплярами UI-сервисов.
    /// - What: каждый сервис создаётся здесь один раз на окно.
    /// - Dependencies: конструкторы сервисов.
    package init(ceo: CEOModeController? = nil, remote: (any RemoteControlling)? = nil) {
        textViewPool = RenderedTextViewPool()
        mcpHealth = MCPHealthSession()
        specWizard = SpecWizardSessionStore()
        paste = ChatPasteCoordinator()
        self.ceo = ceo ?? CEOModeController()
        self.remote = remote ?? RemoteMyCoderClient()
        remoteDisplay = RemoteActionDisplay()
    }
}
