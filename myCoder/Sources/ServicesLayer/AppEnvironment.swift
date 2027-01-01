import Foundation
import Observation

import MyCoderCore
import MyCoderServicesLogging
import MyCoderStorage

/// Контейнер сервисов приложения (книга улучшений, п. 3.4).
///
/// Раньше каждый сервис был общим статическим экземпляром: тесты делили одно
/// состояние, а два движка в одном процессе не могли иметь разные
/// журналы, очереди подтверждений и квоты. Теперь сервисы создаются здесь
/// один раз, контейнер создаёт `AppState` (точка сборки — `MyCoderApp`) и
/// передаёт его вниз: вью получают его из окружения SwiftUI
/// (`@Environment(AppEnvironment.self)`), движок, исполнитель инструментов
/// и транспорты — параметрами. Тест получает собственные экземпляры
/// этих сервисов; не перенесённые сюда ресурсы могут оставаться общими.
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
    /// Результаты инструментов в памяти (спойлеры, экспорт).
    package let toolResults: ToolResultStore
    /// Выборы пользователя по спойлерам на время визита в чат.
    nonisolated package let spoilers: ChatSpoilerStore

    // MARK: Ход и инструменты

    /// Черновики композера: очередь записи и кэш неудачных записей по чатам.
    nonisolated package let drafts: ChatDraftWriter
    /// Архив промптов: импорт и отбор фрагментов для ходов.
    nonisolated package let promptArchive: PromptArchiveService
    /// Reviewed local library provisioning belongs to the injected workspace services.
    nonisolated package let skillLibraryProvisioner: VersionedManualSkillSeedProvisioner
    package let workspaceActivity: WorkspaceChatActivity
    package let chatScrollBridge: ChatScrollBridge

    /// Живой журнал и история принадлежат этому окружению, а не процессу.
    nonisolated package let console: ChatConsole
    /// Request diagnostics follow this exact service owner, not the selected tab or process defaults.
    nonisolated package let requestDiagnostics: StreamDiagnostics.Sink

    /// Шина событий для внешнего API (long-poll).
    nonisolated package let events: AppEventBus
    /// Очередь подтверждений вызовов инструментов.
    nonisolated package let approvals: ToolApprovalCenter
    /// Фаза хода по чату для индикатора «Генерация…».
    package let headlessTurns = HeadlessDirectTurns()
    nonisolated package let turnPhases: TurnPhaseCenter
    /// Captured API primary for the routing panel, independent of the live chooser.
    nonisolated package let directRotationPresentation: DirectRotationPresentation

    /// Последние ответы провайдеров для точки здоровья в статус-баре.
    nonisolated package let providerHealth: ProviderHealthStore
    /// Модели для внутренних запросов (список из настроек).
    package let internalModels: InternalModelStore
    /// Квоты запросов: общие для окон одного аккаунта, не для всех окружений.
    nonisolated package let quotaGate: QuotaGate
    /// Паузы моделей после лимита или сбоя: переживают ход.
    nonisolated package let modelCooldowns: ModelCooldownStore
    /// Счётчик ходов, которым понадобился ремонт вызова инструмента.
    nonisolated package let toolCallRepairStats: ToolCallRepairStats
    /// Фоновые команды, журнал доказательств, память плана, LSP и MCP.
    nonisolated package let toolServices: ToolRuntimeServices

    /// Циклы доработки целей относятся к этому окружению, а не к процессу.
    nonisolated package let goalCompletionAttempts = GoalCompletionAttemptStore()
    /// Обновление графа кода после изменений файлов проекта.
    nonisolated package let codeGraph: CodeGraphAutoUpdater
    /// Какие вопросы модели уже отвечает оркестратор и какие провалились.
    package let orchestratorQuestions: OrchestratorQuestionTracker
    /// Волны шагов активной цели.
    package let goalDispatcher: OrchestratorGoalDispatcher
    /// Ожидаемые задачи чатов (параллельные работники оркестратора).
    package let expectedTasks: ExpectedTaskStore
    /// Очередь и лимиты запуска ожидаемых задач.
    package let expectedTaskDispatcher: ExpectedTaskDispatcher
    /// Задачи в отдельных рабочих копиях git.
    package let worktreeWorkers: WorktreeWorkerCoordinator
    /// Звук завершения хода.
    package let completionSound: CompletionSoundPlayer

    /// - Input: необязательные зависимости и настройки внутренних моделей, переданные точкой сборки;
    ///   `expectedTaskDatabase` — база хранения очереди этого окружения;
    ///   `markInterruptedTasks` — пометить задачи прошлого запуска
    ///   прерванными (только приложение: тест не трогает чужие задачи в базе);
    ///   `providerAccount` — явный общий аккаунт окон, иначе новый и изолированный;
    ///   an injected account takes precedence without resolving the default preference domain.
    ///   `workspaceHomeDirectory` is the explicit language-server registry home for a newly created workspace.
    /// - Output: контейнер со своими экземплярами сервисов.
    /// - What: без явной инъекции журнал нового окружения живёт в памяти.
    /// - Dependencies: конструкторы сервисов.
    package init(completionSound: CompletionSoundPlayer? = nil, console: ChatConsole? = nil,
                 internalModelDefaults: UserDefaults? = nil, expectedTaskDatabase: DatabaseBridge = .shared,
                 markInterruptedTasks: Bool = false, codeGraph: CodeGraphAutoUpdater? = nil,
                 providerAccount: AppProviderAccountScope? = nil,
                 workspaceServices: WorkspaceSharedServices? = nil,
                 workspaceHomeDirectory: URL? = nil,
                 requestDiagnostics: StreamDiagnostics.Sink = .live) {
        self.requestDiagnostics = requestDiagnostics
        let workspace = workspaceServices ?? WorkspaceSharedServices(database: expectedTaskDatabase.db,
            lsp: workspaceHomeDirectory.map { LSPManager(homeDirectory: $0) })
        // A mistakenly supplied workspace must not route draft I/O to another database.
        // The ordinary process supplies an explicit matching owner and shares one writer.
        drafts = workspace.drafts.hasExplicitDatabaseOwner(expectedTaskDatabase.db)
            ? workspace.drafts : ChatDraftWriter(database: expectedTaskDatabase.db)
        promptArchive = workspace.promptArchive.hasExplicitDatabaseOwner(expectedTaskDatabase.db)
            ? workspace.promptArchive : PromptArchiveService(database: expectedTaskDatabase.db)
        skillLibraryProvisioner = workspace.skillLibraryProvisioner
        workspaceActivity = workspace.activity
        chatScrollBridge = workspaceServices == nil ? .shared : .workspace()
        let account = providerAccount ?? AppProviderAccountScope(defaults: internalModelDefaults ?? .standard)
        self.console = console ?? ChatConsole(store: GenerationLogStore())
        let events = AppEventBus()
        self.events = events
        approvals = ToolApprovalCenter(events: events)
        turnPhases = TurnPhaseCenter()
        directRotationPresentation = DirectRotationPresentation()
        renderedRows = RenderedMessageStore()
        imagePaths = ChatImagePathExtractionCache()
        base64Images = ChatBase64ImageCache()
        thumbnails = ChatThumbnailCache()
        spoilers = ChatSpoilerStore()
        toolResults = ToolResultStore()
        providerHealth = account.health
        internalModels = account.internalModels
        quotaGate = account.quota
        modelCooldowns = account.cooldowns
        toolCallRepairStats = ToolCallRepairStats()
        toolServices = ToolRuntimeServices(lsp: workspace.lsp, mcp: workspace.mcp)
        self.codeGraph = codeGraph ?? workspace.codeGraph
        orchestratorQuestions = OrchestratorQuestionTracker()
        goalDispatcher = OrchestratorGoalDispatcher()
        let expectedTasks = ExpectedTaskStore(bridge: expectedTaskDatabase, markInterrupted: markInterruptedTasks)
        self.expectedTasks = expectedTasks
        expectedTaskDispatcher = ExpectedTaskDispatcher(store: expectedTasks)
        worktreeWorkers = WorktreeWorkerCoordinator(tasks: expectedTasks)
        self.completionSound = completionSound ?? CompletionSoundPlayer()
        workspaceActivity.register(turnPhases)
    }

    /// - Input: файловый приёмник в отдельном каталоге окружения.
    /// - Output: окружение со своей памятью и файловым журналом.
    /// - What: чтение и запись делят один приёмник, не создают второй актор.
    /// - Dependencies: ChatConsole.
    package convenience init(consoleFileSink: ChatConsoleFileSink) {
        self.init(console: ChatConsole(store: GenerationLogStore(), fileSink: consoleFileSink))
    }
}
