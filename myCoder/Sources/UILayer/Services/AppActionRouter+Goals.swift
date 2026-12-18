import Foundation

/// Хелперы цели (ЦЕЛЬ) и скриншотов: общие для `goal.*` и `ui.screenshot`
/// действий. Вынесены из основного файла (лимит ≤600 строк).
@MainActor
extension AppActionRouter {
    // MARK: - ЦЕЛЬ + screenshots helpers

    /// Где лежит goals.json. Под тестовым раннером — изолированный temp-домен
    /// (паттерн `AppState.registryHomeDirectory`, аудит 2026-09-13): иначе
    /// `goal.*` API-действия писали бы в реальный `~/.mycoder/goals.json`
    /// пользователя (и тесты зависели бы от его реальных целей).
    package static var homeDirectory: URL {
        if TestRunDetector.isRunningTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-test-home", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Apply a ЦЕЛЬ goal command through the SAME service the sidebar buttons
    /// and `/goal` use — the API never bypasses a user-doable path.
    ///
    /// The command is scoped to the open chat/project, exactly like the
    /// sidebar: an optional `chatID`/`projectPath` parameter overrides the
    /// current scope for automation clients.
    /// - Input: `command` — GoalCommand, `appState` — AppState, `params` — [String: Any]
    /// - Output: [String: Any]
    /// - What: Apply a ЦЕЛЬ goal command through the SAME service the sidebar buttons and `/goal` use — the API never bypasses a user-doable path.
    /// - Dependencies: `GoalCommand`, `AppState`, `GoalService.apply`, `GoalContextLogic.target`, `GoalLauncher.launch`
    package func applyGoal(_ command: GoalCommand,
                   appState: AppState,
                   params: [String: Any] = [:]) throws -> [String: Any] {
        let context = goalContext(appState: appState, params: params)
        let outcome = try GoalService.apply(
            command,
            homeDirectory: Self.homeDirectory,
            language: appState.appLanguage,
            context: context
        )
        // Создание цели сразу запускает её (директива 2026-11-13):
        // start/resume/создание отправляют полный промпт цели в чат через
        // обычный send-путь (обработчик apiSendRequested), чтобы модель
        // получила его с полным контекстом, как от юзера.
        let launchedGoalID: UUID?
        switch command {
        case .create:
            launchedGoalID = outcome.createdGoalID
        case .start, .resume:
            // Цель именно этого контекста: «первая активная» из всего стора
            // могла принадлежать другому чату — её промпт уходил туда.
            launchedGoalID = GoalContextLogic.target(in: outcome.goals, context: context)?.id
        default:
            launchedGoalID = nil
        }
        if let launchedGoalID {
            _ = GoalLauncher.launch(
                goalID: launchedGoalID,
                homeDirectory: Self.homeDirectory,
                language: appState.appLanguage,
                fallbackChatID: context.chatID
            )
        }
        return ["reply": outcome.reply, "goals": outcome.goals.map(goalRow)]
    }

    /// Определяет контекст целей: чат и проект.
    ///
    /// - Input: `appState` — состояние приложения; `params` — необязательные `chatID`, `projectPath`.
    /// - Output: `GoalContext`.
    /// - What: берёт контекст выбранного чата/проекта и переопределяет `chatID`/`projectPath` из params; пустая строка после обрезки сбрасывает значение в nil.
    /// - Dependencies: `GoalContextLogic`, `AppState`.
    package func goalContext(appState: AppState, params: [String: Any] = [:]) -> GoalContext {
        let session = appState.selectedSession
        var context = GoalContextLogic.context(
            chatID: session?.id,
            sessionDirectory: session?.directory,
            selectedWorkspacePath: appState.selectedWorkspace?.path
        )
        if let chatID = params["chatID"] as? String {
            let trimmed = chatID.trimmingCharacters(in: .whitespacesAndNewlines)
            context.chatID = trimmed.isEmpty ? nil : trimmed
        }
        if let projectPath = params["projectPath"] as? String {
            let trimmed = projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
            context.projectPath = trimmed.isEmpty ? nil : trimmed
        }
        return context
    }

    /// Собирает состояние целей для API.
    ///
    /// - Input: `appState`; `params` — как в `goalContext`.
    /// - Output: словарь `goals` и `activeGoalId` (или NSNull).
    /// - What: загружает цели из хранилища, оставляет видимые в контексте, активной считает первую в состоянии `.active`.
    /// - Dependencies: `GoalStore`, `GoalContextLogic`, `goalContext`, `goalRow`.
    package func goalState(appState: AppState, params: [String: Any] = [:]) -> [String: Any] {
        let goals = GoalContextLogic.visibleGoals(
            GoalStore.load(homeDirectory: Self.homeDirectory),
            context: goalContext(appState: appState, params: params)
        )
        let active = goals.first(where: { $0.state == .active })
        return [
            "goals": goals.map(goalRow),
            "activeGoalId": active?.id.uuidString ?? NSNull()
        ]
    }

    /// Преобразует цель в JSON-словарь.
    ///
    /// - Input: `goal` — `UserGoal`.
    /// - Output: словарь: id, title, state, счётчики плана, план, даты (unix), chatID, projectPath.
    /// - What: необязательные chatID/projectPath заменяются на NSNull; `doneCount` — шаги со статусом `.done`.
    /// - Dependencies: `UserGoal`.
    package func goalRow(_ goal: UserGoal) -> [String: Any] {
        [
            "id": goal.id.uuidString,
            "title": goal.title,
            "state": goal.state.rawValue,
            "planCount": goal.plan.count,
            "doneCount": goal.plan.filter { $0.status == .done }.count,
            "plan": goal.plan.map { item in
                [
                    "title": item.title,
                    "status": item.status.rawValue,
                    "subtasks": item.subtasks.map { ["title": $0.title, "status": $0.status.rawValue] },
                ] as [String: Any]
            },
            "createdAt": goal.createdAt.timeIntervalSince1970,
            "updatedAt": goal.updatedAt.timeIntervalSince1970,
            "chatID": goal.chatID ?? NSNull(),
            "projectPath": goal.projectPath ?? NSNull()
        ]
    }

    /// `ui.screenshot`: mirrors the «Скриншоты» menu — the same capture that a
    /// user can trigger from the interface, never an API-only operation.
    /// Remote-путь с `path` запрещён (F-R6-1): `ui.screenshot` классифицирован
    /// remoteAllowed ради inline-снимка пульта, но запись PNG в файл по пути
    /// вызывающего с удалённого канала перезаписывала бы произвольные файлы.
    /// Пульту остаются inline и каталог скриншотов по умолчанию.
    /// - Input: `params` — [String: Any], `source` — ActionCallSource
    /// - Output: [String: Any]
    /// - What: `ui.screenshot`: mirrors the «Скриншоты» menu — the same capture that a user can trigger from the interface, never an API-only operation. Remote-путь с `path` запрещён (F-R6-1): `ui.screenshot` классифицирован remoteAllowed ради inline-снимка пульта, но запись PNG в файл по пути вызывающего с удалённого канала перезаписывала бы произвольные файлы. Пульту остаются inline и каталог скриншотов по умолчанию.
    /// - Dependencies: `ActionCallSource`, `AppWindowCapture.capture`, `AppActionError.failed`, `AppActionError.accessDenied`, `AppWindowCapture.write`, `ScreenshotsStore.captureAndSave`
    package func screenshot(params: [String: Any], source: ActionCallSource = .local) throws -> [String: Any] {
        // Удалённый пульт запрашивает inline PNG, чтобы показать снимок
        // удалённого окна у себя, не передавая путь к файлу между машинами.
        // `frame: true` — снимок всего окна вместе со строкой заголовка.
        let includeFrame = bool(params["frame"]) == true
        if bool(params["inline"]) == true {
            guard let shot = AppWindowCapture.capture(includeFrame: includeFrame) else {
                throw AppActionError.failed("capture failed: no visible window content")
            }
            return ["ok": true, "base64": shot.pngData.base64EncodedString(),
                    "width": shot.width, "height": shot.height,
                    "method": shot.method, "windowTitle": shot.windowTitle]
        }
        if let rawPath = params["path"] as? String, !rawPath.isEmpty {
            guard source == .local else {
                throw AppActionError.accessDenied(
                    "remote ui.screenshot with a caller-chosen path is denied; use inline=true or the default screenshots store")
            }
            guard let shot = AppWindowCapture.capture(includeFrame: includeFrame) else {
                throw AppActionError.failed("capture failed: no visible window content")
            }
            let url = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath)
            try AppWindowCapture.write(shot, to: url)
            return ["ok": true, "path": url.path, "method": shot.method,
                    "width": shot.width, "height": shot.height, "windowTitle": shot.windowTitle]
        }
        let info = try ScreenshotsStore.captureAndSave()
        return ["ok": true, "path": info.path, "method": info.method,
                "width": info.width, "height": info.height, "windowTitle": info.windowTitle]
    }

    /// `goal.verify`: runs the same devil's-advocate verification the post-turn
    /// hook uses, on the active goal, and returns the verdict + continuation.
    /// - Input: `answer` — String, `appState` — AppState, `params` — [String: Any]
    /// - Output: [String: Any]
    /// - What: `goal.verify`: runs the same devil's-advocate verification the post-turn hook uses, on the active goal, and returns the verdict + continuation.
    /// - Dependencies: `AppState`, `GoalContextLogic.visibleGoals`, `GoalStore.load`, `AppActionError.notFound`, `GoalVerificationService`, `InternalModelRunner.complete`
    package func verifyGoal(answer: String,
                    appState: AppState,
                    params: [String: Any] = [:]) async throws -> [String: Any] {
        let goals = GoalContextLogic.visibleGoals(
            GoalStore.load(homeDirectory: Self.homeDirectory),
            context: goalContext(appState: appState, params: params)
        )
        guard let goal = goals.first(where: { $0.state == .active }) else {
            throw AppActionError.notFound("active goal")
        }
        let service = GoalVerificationService { system, user in
            try await InternalModelRunner.complete(messages: [
                DirectChatMessage(role: "system", content: system),
                DirectChatMessage(role: "user", content: user),
            ])
        }
        let outcome = await service.verify(
            goal: goal, lastAssistantText: answer, language: appState.appLanguage)
        return [
            "goalId": goal.id.uuidString,
            "title": goal.title,
            "complete": outcome.verdict.complete,
            "notDone": outcome.verdict.notDone,
            "reason": outcome.verdict.reason,
            "continuation": outcome.continuation ?? NSNull()
        ]
    }
}
