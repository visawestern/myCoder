import Foundation

extension CEOModeController {
    // MARK: - Production defaults (nil = real implementation)
    // Видимы в модуле: их вызывают `init` и цикл из `CEOModeController.swift`.

    /// Реализация порта generateSpec по умолчанию: просит модель составить ТЗ.
    ///
    /// - Input: task — текст задачи заказчика.
    /// - Output: String — сгенерированное ТЗ в виде модулей; бросает ошибку модели.
    /// - What: Отправляет во внутренний раннер системный промпт CEO (формат «## MOD-ID: Title», parent/children/source/test, REQ/AC) и задачу как пользовательское сообщение.
    /// - Dependencies: InternalModelRunner, DirectChatMessage
    static func generateSpecDefault(_ task: String) async throws -> String {
        try await InternalModelRunner.complete(messages: [
            DirectChatMessage(role: "system", content: """
            You are the CEO agent. Produce a complete technical specification as standalone
            modules. Use "## MOD-ID: Title" headings and lines parent:, children:,
            source:, test:, - REQ:, - AC:. Acceptance criteria must be binary.
            Never invent source facts; write source-required: true when missing.
            """),
            DirectChatMessage(role: "user", content: task)
        ])
    }

    /// Выбирает проект задачи, если он открыт; иначе чат создаётся в текущем.
    /// - Input: `projectPath` — String
    /// - Output: Bool
    /// - What: Выбирает проект задачи, если он открыт; иначе чат создаётся в текущем.
    /// - Dependencies: нет
    static func selectProjectDefault(_ projectPath: String) async -> Bool {
        guard let state = __myCoderAppState,
              let target = workspace(matching: projectPath, in: state.workspaces) else { return false }
        if state.selectedWorkspace?.id != target.id {
            state.selectWorkspace(target)
        }
        return true
    }

    /// Реализация порта openChat по умолчанию: создаёт локальный чат для модуля.
    ///
    /// - Input: title — заголовок нового чата.
    /// - Output: String — id созданного чата; бросает AppActionError.failed.
    /// - What: Берёт глобальный AppState; без него или если чат не создан — ошибка. Иначе вызывает createLocalSessionForSend.
    /// - Dependencies: __myCoderAppState, AppState.createLocalSessionForSend(title:)
    static func openChatDefault(_ title: String) async throws -> String {
        guard let state = __myCoderAppState else {
            throw AppActionError.failed("app not ready: cannot open CEO chat")
        }
        guard let id = state.createLocalSessionForSend(title: title) else {
            throw AppActionError.failed("CEO chat was not created")
        }
        return id
    }

    /// Реализация порта sendTask по умолчанию: отправляет сообщение в чат и ждёт свежий ответ.
    ///
    /// - Input: chatID — id чата; text — текст сообщения.
    /// - Output: String — текст нового ответа ассистента; бросает ошибку по таймауту (180 с).
    /// - What: Через awaitFreshAnswer публикует .apiSendRequested с message и chatId и опрашивает БД каждые 1,5 с, пока не появится завершённый ответ ассистента.
    /// - Dependencies: NotificationCenter, DatabaseBridge.shared.loadMessages, awaitFreshAnswer
    static func sendTaskDefault(_ chatID: String, _ text: String) async throws -> String {
        try await awaitFreshAnswer(
            post: {
                NotificationCenter.default.post(
                    name: .apiSendRequested,
                    object: nil,
                    userInfo: ["message": text, "chatId": chatID])
            },
            load: { DatabaseBridge.shared.loadMessages(sessionId: chatID) },
            timeout: 180,
            pollNanoseconds: 1_500_000_000)
    }

    /// Реализация порта applyGoal по умолчанию: создаёт цель в GoalService.
    ///
    /// - Input: goal — цель, выведенная из плана.
    /// - Output: нет; бросает ошибку GoalService.
    /// - What: Вызывает GoalService.apply(.create) с заголовком цели, домашним каталогом роутера и языком приложения (по умолчанию английский).
    /// - Dependencies: GoalService, AppActionRouter.homeDirectory, __myCoderAppState
    static func applyGoalDefault(_ goal: CEOGoal) async throws {
        _ = try GoalService.apply(
            .create(title: goal.title),
            homeDirectory: AppActionRouter.homeDirectory,
            language: __myCoderAppState?.appLanguage ?? .english)
    }

    /// Возвращает URL файла снапшота режима CEO.
    ///
    /// - Input: нет
    /// - Output: URL — ceo-mode.json в домашнем каталоге приложения.
    /// - What: Добавляет имя файла к AppActionRouter.homeDirectory.
    /// - Dependencies: AppActionRouter.homeDirectory
    static func snapshotURL() -> URL {
        AppActionRouter.homeDirectory.appendingPathComponent("ceo-mode.json")
    }

    /// Читает сохранённый снапшот режима CEO с диска.
    ///
    /// - Input: нет
    /// - Output: CEOModeSnapshot? — декодированный снапшот или nil при отсутствии/порче файла.
    /// - What: Читает файл по snapshotURL() и декодирует JSON.
    /// - Dependencies: snapshotURL(), JSONDecoder
    static func loadDefaultSnapshot() -> CEOModeSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL()),
              let snapshot = try? JSONDecoder().decode(CEOModeSnapshot.self, from: data) else {
            return nil
        }
        return snapshot
    }

    /// Записывает снапшот режима CEO на диск.
    ///
    /// - Input: snapshot — снапшот для сохранения.
    /// - Output: нет — ошибки кодирования/записи молча игнорируются.
    /// - What: Кодирует в JSON, создаёт каталог при необходимости и пишет в snapshotURL().
    /// - Dependencies: snapshotURL(), FileManager, JSONEncoder
    static func persistDefault(_ snapshot: CEOModeSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let url = snapshotURL()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url)
    }
}
