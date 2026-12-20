import Foundation

/// Общие низкоуровневые хелперы разбора параметров действий: типизированные
/// чтения из `[String: Any]` и нормализация значений. Вынесены из основного
/// файла (лимит ≤600 строк).
@MainActor
extension AppActionRouter {
    // MARK: - Parameter helpers

    /// - Input: сырое имя языка.
    /// - Output: `AppLanguage` или nil.
    /// - What: сначала rawValue, затем алиасы en/ru/….
    /// - Dependencies: `AppLanguage`.
    package static func language(named raw: String) -> AppLanguage? {
        if let direct = AppLanguage(rawValue: raw) { return direct }
        switch raw.lowercased() {
        case "en", "english": return .english
        case "ru", "russian": return .russian
        case "es", "spanish": return .spanish
        case "fr", "french": return .french
        case "de", "german": return .german
        case "zh", "chinese": return .chineseSimplified
        case "ja", "japanese": return .japanese
        case "ko", "korean": return .korean
        case "pt", "portuguese": return .portuguese
        case "ar", "arabic": return .arabic
        default: return nil
        }
    }

    /// - Input: состояние пункта.
    /// - Output: `done`/`pending`/`upcoming`.
    /// - What: строковое имя для API.
    /// - Dependencies: `SpecWizardChecklistLogic.ItemState`.
    package func stateName(_ state: SpecWizardChecklistLogic.ItemState) -> String {
        switch state {
        case .done: return "done"
        case .pending: return "pending"
        case .upcoming: return "upcoming"
        }
    }

    /// - Input: JSON-строка или nil.
    /// - Output: разобранное значение или nil.
    /// - What: парсит UTF-8 JSON.
    /// - Dependencies: `JSONSerialization`.
    package func jsonValue(_ raw: String?) -> Any? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    /// - Input: имя параметра и словарь.
    /// - Output: непустая строка.
    /// - What: бросает missingParameter, если нет или пусто.
    /// - Dependencies: `AppActionError`.
    package func requireString(_ name: String, _ params: [String: Any]) throws -> String {
        guard let raw = params[name] as? String, !raw.isEmpty else {
            throw AppActionError.missingParameter(name)
        }
        return raw
    }

    /// - Input: имя параметра и словарь.
    /// - Output: распознанный Bool.
    /// - What: использует `bool`, иначе missingParameter.
    /// - Dependencies: `bool`, `AppActionError`.
    package func requireBool(_ name: String, _ params: [String: Any]) throws -> Bool {
        guard let value = bool(params[name]) else {
            throw AppActionError.missingParameter(name)
        }
        return value
    }

    /// - Input: произвольное значение.
    /// - Output: Bool или nil.
    /// - What: приводит Bool/Int/строку.
    /// - Dependencies: нет.
    package func bool(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? Int { return value != 0 }
        if let value = value as? String {
            switch value.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    /// - Input: произвольное значение.
    /// - Output: Int или nil.
    /// - What: приводит Int/строку/Double.
    /// - Dependencies: нет.
    package func int(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? String { return Int(value) }
        if let value = value as? Double { return Int(value) }
        return nil
    }

    // MARK: - Internal models / chat draft rows

    /// - Input: хранилище внутренних моделей текущего окружения.
    /// - Output: строки назначенных внутренних моделей (`providerID/modelID`).
    /// - What: использует только модели окружения, переданного при вызове API.
    /// - Dependencies: `InternalModelStore`.
    package func internalModelRows(store: InternalModelStore) -> [[String: Any]] {
        store.models.map {
            ["providerID": $0.providerID, "modelID": $0.modelID]
        }
    }

    /// - Input: `sessionID` — чат.
    /// - Output: словарь черновика: `sessionId`, `text`, `images`, `files`.
    /// - What: читает черновик из БД и декодирует вложения; картинки отдаются
    ///   метаданными (mimeType+bytes), без base64 в ответе.
    /// - Dependencies: `DatabaseManager.getSessionDraft`, `ChatDraftPayload.decode`.
    package func draftInfo(sessionID: String) -> [String: Any] {
        let persisted = (try? DatabaseManager.shared.getSessionDraft(sessionId: sessionID))
            ?? (text: nil, attachmentsJSON: nil)
        let decoded = ChatDraftPayload.decode(persisted.attachmentsJSON)
        return [
            "sessionId": sessionID,
            "text": persisted.text ?? "",
            "images": decoded.images.map { image in
                ["mimeType": image.mimeType, "bytes": image.pngData.count] as [String: Any]
            },
            "files": decoded.files.map { file in
                ["name": file.name, "type": file.type.rawValue,
                 "path": file.path ?? NSNull()] as [String: Any]
            }
        ]
    }

    /// - Input: `params` действия `session.draft`; `appState` — для чата по умолчанию.
    /// - Output: словарь черновика после (необязательной) записи текста.
    /// - What: `id` из params или выбранный чат; если пришёл `text` — заменяет
    ///   текст черновика, сохраняя вложения как есть.
    /// - Dependencies: `DatabaseManager.setSessionDraft`, `draftInfo`.
    package func sessionDraft(params: [String: Any], appState: AppState) throws -> [String: Any] {
        let sessionID = (params["id"] as? String)
            ?? appState.selectedSession?.id
            ?? ""
        guard !sessionID.isEmpty else { throw AppActionError.missingParameter("id") }
        if let text = params["text"] as? String {
            let current = (try? DatabaseManager.shared.getSessionDraft(sessionId: sessionID))
                ?? (text: nil, attachmentsJSON: nil)
            try DatabaseManager.shared.setSessionDraft(
                sessionId: sessionID,
                text: text.isEmpty ? nil : text,
                attachmentsJSON: current.attachmentsJSON)
        }
        return draftInfo(sessionID: sessionID)
    }

    /// - Input: `params` действия `composer.input`; `appState`.
    /// - Output: `["applied": true, "sessionId": ..., "mode": ...]`.
    /// - What: выбирает целевой чат при необходимости и постит
    ///   `composerInputRequested`; живой композер применяет текст/вложения
    ///   в своё поле ввода, поэтому срабатывает тот же путь сохранения
    ///   черновика, что и у ручного ввода с клавиатуры.
    /// - Dependencies: `NotificationCenter`, `AppState.selectSession`.
    package func composerInput(params: [String: Any], appState: AppState) throws -> [String: Any] {
        let text = params["text"] as? String
        let images = params["images"] as? [[String: Any]] ?? []
        let files = params["files"] as? [[String: Any]] ?? []
        guard text != nil || !images.isEmpty || !files.isEmpty else {
            throw AppActionError.missingParameter("text|images|files")
        }
        var sessionID = appState.selectedSession?.id ?? ""
        if let target = params["sessionId"] as? String, !target.isEmpty, target != sessionID {
            guard let session = appState.sessions.first(where: { $0.id == target })
                    ?? appState.materializeSessionFromDatabase(id: target) else {
                throw AppActionError.notFound("session \(target)")
            }
            appState.selectSession(session)
            sessionID = target
        }
        guard !sessionID.isEmpty else { throw AppActionError.missingParameter("sessionId") }
        let mode = (params["mode"] as? String) ?? "append"
        var userInfo: [AnyHashable: Any] = ["sessionId": sessionID, "mode": mode]
        if let text { userInfo["text"] = text }
        if !images.isEmpty { userInfo["images"] = images }
        if !files.isEmpty { userInfo["files"] = files }
        NotificationCenter.default.post(name: .composerInputRequested, object: nil, userInfo: userInfo)
        return ["applied": true, "sessionId": sessionID, "mode": mode]
    }

    /// - Input: состояние приложения.
    /// - Output: текст отказа или nil.
    /// - What: механический гейт коммита/пуша: пока у открытого чата есть
    ///   ожидаемые задачи, способные менять файлы, git-действие не идёт.
    /// - Dependencies: `CommitGateLogic`, `DatabaseBridge`.
    package static func expectedTaskBlock(appState: AppState) -> String? {
        let bridge = appState.databaseBridge
        let all = bridge.allExpectedTasks()
        let scoped: [ExpectedTask]
        if let sessionID = appState.selectedSession?.id {
            // F-MD-7: блокируют задачи этого чата И чатов с тем же каталогом
            // (воркеры соседнего чата правят тот же проект).
            let directory = appState.selectedSession?.directory ?? ""
            let normalizedDirectory = ChatSession.normalizedPath(directory)
            scoped = all.filter { task in
                if task.sessionID == sessionID { return true }
                guard !normalizedDirectory.isEmpty,
                      let taskDirectory = bridge.sessionDirectory(forSessionID: task.sessionID)
                else { return false }
                return ChatSession.normalizedPath(taskDirectory) == normalizedDirectory
            }
        } else {
            // Headless API без выбранного чата: любая летящая работа блокирует.
            scoped = all
        }
        let blocking = CommitGateLogic.blockingTasks(scoped)
        return blocking.isEmpty ? nil : CommitGateLogic.blockedMessage(blocking)
    }

    /// - Input: `params` действия `subagent.spawn`; `appState`.
    /// - Output: `SubagentRunner.Context` для запуска.
    /// - What: транспорт — как у отправки чата (`SendRouteResolver`), в
    ///   per-role режиме — через `SubagentTransportResolver`; родительский
    ///   чат — из params или выбранный; корень проекта — из params или
    ///   выбранного воркспейса.
    /// - Dependencies: `SendRouteResolver`, `SubagentTransportResolver`, `AppState`.
    package func subagentContext(params: [String: Any], appState: AppState) -> SubagentRunner.Context {
        let route = SendRouteResolver.route(
            selectedProviderID: appState.selectedProviderID,
            selectedModel: appState.effectiveSelectedModel(),
            serverConnected: appState.serverConnected,
            isACP: appState.isSelectedACPProvider,
            customProviders: appState.customProviders,
            localProviders: LocalProviderLogic.load(),
            serverProviderIDs: appState.serverProviders.map(\.id))
        let fallback: SubagentRunner.Transport
        switch route {
        case .openAICompatible(let baseURL, let apiKey, let model):
            fallback = .openAICompatible(
                baseURL: URL(string: baseURL) ?? URL(fileURLWithPath: "/"),
                apiKey: apiKey ?? "", model: model)
        default:
            fallback = .unsupported(
                reason: "subagent.spawn requires a direct OpenAI-compatible route (current route: \(route))")
        }
        let transport = SubagentTransportResolver.transport(
            configuration: appState.modelRoutingConfiguration,
            primary: appState.primaryModelAssignment(),
            context: appState.roleTransportContext(),
            fallback: fallback)
        return SubagentRunner.Context(
            parentSessionID: (params["parentId"] as? String) ?? appState.selectedSession?.id ?? "",
            projectKey: appState.selectedWorkspace?.id ?? ChatSession.standaloneProjectKey,
            directory: appState.selectedWorkspace?.path ?? ChatSession.standaloneProjectKey,
            projectRoot: (params["path"] as? String) ?? appState.selectedWorkspace?.path ?? "",
            transport: transport,
            quotaGate: appState.environment.quotaGate,
            toolServices: appState.environment.toolServices)
    }

    /// - Input: `params` действия `subagent.spawn`; `appState`.
    /// - Output: словарь `{sessionId, title, status}` (+ `text` при wait=true).
    /// - What: создаёт дочернюю сессию сразу; без `wait` запуск уходит в
    ///   фоновую задачу и возвращается running, с `wait` — дожидается финала.
    /// - Dependencies: `subagentContext`, `SubagentRunner.makeChild`, `SubagentActionRuntime.runChild`.
    package func subagentSpawn(params: [String: Any], appState: AppState) async throws -> [String: Any] {
        let prompt = try requireString("prompt", params)
        let description = (params["description"] as? String) ?? prompt
        let context = subagentContext(params: params, appState: appState)
        if case .unsupported(let reason) = context.transport {
            throw AppActionError.failed(reason)
        }
        let child = SubagentRunner.makeChild(description: description, prompt: prompt, context: context)
        if bool(params["wait"]) ?? false {
            let outcome = await SubagentActionRuntime.runChild(child, description, prompt, context)
            return ["sessionId": child.id, "title": child.title, "text": outcome.text,
                    "status": outcome.failed ? SubagentRunner.statusFailed : SubagentRunner.statusDone]
        }
        Task { _ = await SubagentActionRuntime.runChild(child, description, prompt, context) }
        return ["sessionId": child.id, "title": child.title, "status": SubagentRunner.statusRunning]
    }
}

/// Шов исполнения терминальных команд для роутера: прод — настоящий шелл
/// (`ProjectShellRunner` с guard'ом от катастрофических команд), тесты
/// подменяют замыкание и проверяют роутинг без настоящего процесса.
package enum TerminalActionRuntime {
    package static var run: (_ command: String, _ workingDirectory: String, _ timeout: TimeInterval) -> ProjectShellResult = { command, directory, timeout in
        // Каталог приходит параметром API, поэтому исключение «внутри проекта»
        // здесь не действует: жёсткий запрет удаления — в полную силу.
        ProjectShellRunner.run(command: command, workingDirectory: directory,
                               timeoutSeconds: timeout, projectRoot: "")
    }
}

/// Шов запуска субагента для роутера: прод — фазы `SubagentRunner`, тесты
/// подменяют только `runChild` (создание сессии остаётся настоящим).
package enum SubagentActionRuntime {
    package static var runChild: (_ child: ChatSession, _ description: String, _ prompt: String, _ context: SubagentRunner.Context) async -> (text: String, failed: Bool) = { child, description, prompt, context in
        await SubagentRunner.runChild(child, description: description, prompt: prompt, context: context)
    }
}
