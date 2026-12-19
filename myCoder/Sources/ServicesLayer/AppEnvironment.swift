import Foundation

import MyCoderCore
import MyCoderStorage

/// Контейнер сервисов приложения (книга улучшений, п. 3.4).
///
/// Раньше каждый сервис был общим статическим экземпляром: тесты делили одно
/// состояние, а два движка в одном процессе не могли иметь разные
/// журналы, очереди подтверждений и квоты. Теперь сервисы создаются здесь
/// один раз, контейнер создаёт `AppState` (точка сборки — `MyCoderApp`) и
/// передаёт его вниз: вью получают его из окружения SwiftUI
/// (`@Environment(AppEnvironment.self)`), движок, исполнитель инструментов
/// и транспорты — параметрами. Тест создаёт свой `AppEnvironment()` и ничего
/// не делит с соседними тестами.
///
/// Сервисы, безопасные для любых потоков (акторы, `Sendable`-классы и
/// классы главного актора), объявлены `nonisolated`: их можно взять из
/// фоновой задачи. Кэши отрисовки не `Sendable` и берутся на главном потоке.
///
/// `Observable` без наблюдаемых свойств: нужен только для
/// `.environment(_:)` — смена контейнера не перерисовывает вью.
@MainActor
package final class AppEnvironment: Observable {

    // MARK: Отрисовка ленты

    /// Кэш готовых строк ленты по чату, паре и сообщению.
    package let renderedRows: RenderedMessageStore
    /// Кэш путей к картинкам в тексте сообщений.
    package let imagePaths: ChatImagePathExtractionCache
    /// Кэш раскодированных вложений-картинок.
    package let base64Images: ChatBase64ImageCache
    /// Кэш миниатюр картинок по путям.
    package let thumbnails: ChatThumbnailCache

    // MARK: Ход и инструменты

    /// Шина событий для внешнего API (long-poll).
    nonisolated package let events: AppEventBus
    /// Очередь подтверждений вызовов инструментов.
    nonisolated package let approvals: ToolApprovalCenter
    /// Фаза хода по чату для индикатора «Генерация…».
    nonisolated package let turnPhases: TurnPhaseCenter

    /// Квоты запросов к провайдерам: общие для всех чатов приложения.
    nonisolated package let quotaGate: QuotaGate
    /// Паузы моделей после лимита или сбоя: переживают ход.
    nonisolated package let modelCooldowns: ModelCooldownStore
    /// Счётчик ходов, которым понадобился ремонт вызова инструмента.
    nonisolated package let toolCallRepairStats: ToolCallRepairStats
    /// Задачи в отдельных рабочих копиях git.
    package let worktreeWorkers: WorktreeWorkerCoordinator
    /// Звук завершения хода.
    package let completionSound: CompletionSoundPlayer

    /// - Input: сервисы, которые тест хочет подменить; остальные создаются
    ///   новыми.
    /// - Output: контейнер со своими экземплярами всех сервисов.
    /// - What: каждый вызов — отдельный набор состояния: два контейнера ни
    ///   в чём не пересекаются.
    /// - Dependencies: конструкторы сервисов.
    package init(completionSound: CompletionSoundPlayer? = nil) {
        let events = AppEventBus()
        self.events = events
        approvals = ToolApprovalCenter(events: events)
        turnPhases = TurnPhaseCenter()
        renderedRows = RenderedMessageStore()
        imagePaths = ChatImagePathExtractionCache()
        base64Images = ChatBase64ImageCache()
        thumbnails = ChatThumbnailCache()
        quotaGate = QuotaGate()
        modelCooldowns = ModelCooldownStore()
        toolCallRepairStats = ToolCallRepairStats()
        worktreeWorkers = WorktreeWorkerCoordinator()
        self.completionSound = completionSound ?? CompletionSoundPlayer()
    }
}
