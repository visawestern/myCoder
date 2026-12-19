import Foundation

extension MyCoderAPIServer {
    /// - Input: нет.
    /// - Output: HTTP-ответ со списком экшенов.
    /// - What: берёт статический каталог и сериализует его.
    /// - Dependencies: `AppActionRouter.catalog`, `jsonResponse`.
    package func handleActions() async -> String {
        // Каталог — immutable `static let`, не трогает AppState. Лишний hop
        // на main actor под нагрузкой полного прогона блокировал ответ на 120с+.
        let actions = AppActionRouter.catalog
        return jsonResponse(["count": actions.count, "actions": actions])
    }

    /// Read-only diagnostic: reports the CURRENT mouse cursor identity
    /// (NSCursor.current), the mouse position, and the view chain under the
    /// pointer for every visible window. Used to verify cursor behavior in the
    /// running app (e.g. I-beam over the composer) without guessing.
    /// - Input: нет
    /// - Output: String
    /// - What: Read-only diagnostic: reports the CURRENT mouse cursor identity (NSCursor.current), the mouse position, and the view chain under the pointer for every visible window. Used to verify cursor behavior in the running app (e.g. I-beam over the composer) without guessing.
    /// - Dependencies: `CursorDiagnostics.snapshot`
    package func handleCursorDebug() async -> String {
        let result = await Self.mainRead { CursorDiagnostics.snapshot() }
        return jsonResponse(result)
    }

    /// - Input: нет.
    /// - Output: HTTP-ответ с состоянием приложения.
    /// - What: читает состояние на main и сериализует в JSON.
    /// - Dependencies: `mainRead`, `currentAppState`, `jsonResponse`.
    package func handleState() async -> String {
        guard let appState = await Self.mainRead({ currentAppState() }) else {
            return jsonResponse(["error": "app not ready"])
        }
        let state = await Self.mainRead {
            AppActionRouter.shared.snapshot(appState: appState)
        }
        return jsonResponse(state)
    }

    /// - Input: JSON-тело.
    /// - Output: HTTP-ответ.
    /// - What: находит действие и выполняет его на main с параметрами.
    /// - Dependencies: `mainRead`, `jsonResponse`, `JSONSerialization`.
    package func handleAction(body: String) async -> String {
        guard let appState = await Self.mainRead({ currentAppState() }) else {
            return jsonResponse(["error": "app not ready"])
        }
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let action = json["action"] as? String, !action.isEmpty else {
            return jsonResponse(["error": "action is required"])
        }
        let params = (json["params"] as? [String: Any]) ?? [:]
        do {
            let result = try await AppActionRouter.shared.perform(
                action: action,
                params: params,
                appState: appState
            )
            appState.environment.events.publish("api.action", payload: ["action": action, "ok": true])
            return jsonResponse(["ok": true, "action": action, "result": result])
        } catch {
            appState.environment.events.publish("api.action", payload: [
                "action": action, "ok": false, "error": error.localizedDescription])
            return jsonResponse(["ok": false, "action": action, "error": error.localizedDescription])
        }
    }

    /// - Input: нет.
    /// - Output: информация о провайдерах.
    /// - What: одним mainRead берёт состояние и собирает данные, иначе ошибку.
    /// - Dependencies: `mainRead`, `currentAppState`.
    package func providersInfo() async -> [String: Any] {
        // Один mainRead вместо отдельной проверки: под нагрузкой полного
        // прогона каждый лишний переход на main actor добавляет секунды.
        guard await Self.mainRead({ currentAppState() != nil }) else {
            return ["error": "app not ready"]
        }
        var providers: [[String: Any]] = []
        
        // Web providers
        let webConfigs = WebProviderStore.load()
        for config in webConfigs {
            providers.append([
                "id": "web:\(config.id)",
                "name": config.displayName,
                "vendor": config.vendor.id,
                "isConnected": WebProviderConnectivity.isConnected(config),
                "models": config.allModels,
                "selectedModel": config.selectedModel
            ])
        }
        
        return ["providers": providers]
    }
    
    /// - Input: нет.
    /// - Output: информация о чатах.
    /// - What: одним переходом на main собирает список чатов.
    /// - Dependencies: `mainRead`, `currentAppState`.
    package func chatsInfo() async -> [String: Any] {
        // Один переход на main actor вместо двух: под нагрузкой полного
        // прогона каждый await mainRead может ждать секунды.
        return await Self.mainRead {
            guard let appState = currentAppState() else {
                return ["error": "app not ready"]
            }
            let sessions = appState.sessions.map { session in
                [
                    "id": session.id,
                    "title": session.title,
                    "directory": session.directory,
                    "updatedAt": session.updatedAt.timeIntervalSince1970
                ]
            }
            return [
                "sessions": sessions,
                "selectedSessionId": appState.selectedSession?.id ?? "",
                "selectedProviderId": appState.selectedProviderID,
                "selectedModel": SendAPIResponseLogic.modelID(
                    selectedModel: appState.selectedModel,
                    effectiveModel: appState.effectiveSelectedModel()
                )
            ]
        }
    }
    
    /// - Input: JSON-тело с message.
    /// - Output: HTTP-ответ.
    /// - What: валидирует тело и отправляет сообщение в чат.
    /// - Dependencies: `jsonResponse`, `JSONSerialization`.
    package func handleSend(body: String) async -> String {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? String else {
            return jsonResponse(["error": "message is required"])
        }
        
        guard let appState = await Self.mainRead({ currentAppState() }) else {
            return jsonResponse(["error": "app not ready"])
        }
        
        let chatId = json["chatId"] as? String
        let providerId = json["providerId"] as? String
        let modelId = json["modelId"] as? String

        // Round 29 R4: apply all @Published mutations on the main thread AND
        // wait for them here, so the HTTP response reports the post-mutation
        // state. The previous fire-and-forget version returned stale values:
        // for a new chat the response carried "" / the previously selected
        // session instead of the freshly created one.
        let target = await Self.mainRead {
            let target = Self.resolveSendTargets(appState: appState,
                                                 providerId: providerId,
                                                 modelId: modelId,
                                                 chatId: chatId,
                                                 message: message)
            NotificationCenter.default.post(
                name: Notification.Name("apiSendRequested"),
                object: nil,
                userInfo: ["message": message, "chatId": target.chatID]
            )
            return target
        }
        return jsonResponse([
            "status": "sent",
            "message": message,
            "chatId": target.chatID,
            "providerId": target.providerID,
            "modelId": target.modelID
        ])
    }

    package struct ResolvedSendTarget {
        package let chatID: String
        package let providerID: String
        package let modelID: String

        package init(chatID: String, providerID: String, modelID: String) {
            self.chatID = chatID
            self.providerID = providerID
            self.modelID = modelID
        }
    }

    /// Applies provider/model selection, creates or selects the target session,
    /// and reads back the resulting state — all on the main actor. The returned
    /// triple is exactly what `/api/send` must echo to the client.
    @MainActor
    /// - Input: `appState` — AppState, `providerId` — String?, `modelId` — String?, `chatId` — String?, `message` — String
    /// - Output: ResolvedSendTarget
    /// - What: Applies provider/model selection, creates or selects the target session, and reads back the resulting state — all on the main actor. The returned triple is exactly what `/api/send` must echo to the client.
    /// - Dependencies: `AppState`, `ResolvedSendTarget`, `ChatSession`, `SendTargetPlanLogic.plan`, `API`, `Chat`
    package static func resolveSendTargets(appState: AppState,
                                   providerId: String?,
                                   modelId: String?,
                                   chatId: String?,
                                   message: String = "") -> ResolvedSendTarget {
        if let providerId = providerId {
            appState.selectProvider(providerId, persistPreference: false)
        }
        if let modelId = modelId, !modelId.isEmpty {
            appState.selectModel(modelId, persistPreference: false)
        }

        var targetSession: ChatSession?
        if let cid = chatId {
            // Audit 2026-09-09: resolve through the database as well — a
            // request arriving during startup (or for a persisted chat never
            // merged into memory) must hit the STORED chat, not spawn a
            // duplicate "API Chat".
            targetSession = appState.materializeSessionFromDatabase(id: cid)
        }
        if targetSession == nil {
            // Audit 2026-09-08: API chats used to be in-memory-only (temp
            // directory, never persisted) and vanished after restart. Create
            // a persisted chat so it survives and shows in the sidebar.
            // Live run 2026-11-03: an OPEN PROJECT must produce a project
            // chat, otherwise the working directory falls back to home and the
            // model is told `cwd: /Users/apple` while the context pack lists
            // project files — it then answers "project not in current
            // directory" and searches the whole disk.
            let plan = SendTargetPlanLogic.plan(
                chatId: chatId,
                selectedWorkspace: appState.selectedWorkspace
            )
            if plan.createsStandalone {
                targetSession = appState.createStandaloneSession(
                    title: message.isEmpty ? "API Chat" : message
                )
            } else if let workspace = appState.selectedWorkspace {
                targetSession = appState.createProjectSession(
                    in: workspace,
                    title: message.isEmpty ? "API Chat" : message
                )
            } else {
                targetSession = appState.createStandaloneSession(
                    title: message.isEmpty ? "API Chat" : message
                )
            }
        }
        if let session = targetSession {
            appState.selectedSession = session
        }

        return ResolvedSendTarget(
            chatID: appState.selectedSession?.id ?? "",
            providerID: appState.selectedProviderID,
            modelID: SendAPIResponseLogic.modelID(
                selectedModel: appState.selectedModel,
                effectiveModel: appState.effectiveSelectedModel()
            )
        )
    }
    
    /// - Input: нет.
    /// - Output: информация о сообщениях.
    /// - What: одним mainRead читает сообщения из БД состояния.
    /// - Dependencies: `mainRead`, `currentAppState`.
    package func messagesInfo() async -> [String: Any] {
        // Один mainRead: под нагрузкой полного прогона второй переход на
        // перегруженный main actor добавлял секунды к ответу HTTP.
        // БД берётся у СОСТОЯНИЯ (в проде это `.shared`), а не у глобального
        // синглтона: состояние с изолированной БД должно отдавать свои
        // сообщения, а не чужие из общей базы.
        let state = await Self.mainRead { (
            ready: currentAppState() != nil,
            sessionID: currentAppState()?.selectedSession?.id,
            bridge: currentAppState()?.databaseBridge
        ) }
        guard state.ready else { return ["error": "app not ready"] }
        guard let sessionID = state.sessionID else { return ["messages": []] }

        let messages = state.bridge?.loadMessages(sessionId: sessionID) ?? []
        let result = messages.map { msg -> [String: Any] in
            var row = MessageAPIRowLogic.row(for: msg)
            // Route metadata chips (web-provider turns): header info the UI
            // renders above the answer; the content text stays clean
            // (user directive 2026-09-08).
            let chips = msg.parts.compactMap { part -> [String]? in
                if case .routeInfo(let chips) = part { return chips }
                return nil
            }.first ?? []
            if !chips.isEmpty {
                row["routeChips"] = chips
            }
            // Tool-call parts (web-agent loop): each spoiler in the UI.
            let toolParts: [[String: Any]] = msg.parts.compactMap { part -> [String: Any]? in
                guard case .toolCall(let name, let args, let result, let callID) = part else { return nil }
                var p: [String: Any] = [
                    "type": "toolCall",
                    "name": name,
                    "args": args
                ]
                if let result { p["result"] = result }
                if let callID { p["callID"] = callID }
                return p
            }
            if !toolParts.isEmpty {
                row["parts"] = toolParts
            }
            // Pending approval card (web agent): the interactive Allow/Deny
            // request the driver is waiting on.
            if let approvalID = msg.pendingApprovalID {
                row["pendingApproval"] = [
                    "id": approvalID,
                    "tool": msg.pendingApprovalTool ?? "",
                    "message": msg.pendingApprovalMessage ?? ""
                ]
            }
            return row
        }
        return ["messages": result, "sessionId": sessionID]
    }
    
    /// - Input: JSON-тело.
    /// - Output: HTTP-ответ.
    /// - What: разбирает тело и применяет выбор на main.
    /// - Dependencies: `mainRead`, `jsonResponse`.
    package func handleSelect(body: String) async -> String {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let appState = await Self.mainRead({ currentAppState() }) else {
            return jsonResponse(["error": "invalid body or app not ready"])
        }
        
        // Выбор применяется до ответа: клиент, который сразу читает
        // /api/chats, обязан увидеть уже выбранный чат и модель.
        await Self.mainRead {
            if let providerId = json["providerId"] as? String {
                appState.selectProvider(providerId, persistPreference: false)
            }
            if let modelId = json["modelId"] as? String {
                appState.selectModel(modelId, persistPreference: false)
            }
            if let chatId = json["chatId"] as? String {
                if let session = appState.sessions.first(where: { $0.id == chatId }) {
                    appState.selectedSession = session
                }
            }
        }
        
        return jsonResponse(["status": "selected"])
    }
    
    /// - Input: словарь.
    /// - Output: HTTP-ответ с pretty JSON.
    /// - What: сериализует или отдаёт 500.
    /// - Dependencies: `JSONSerialization`.
    package func jsonResponse(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: .prettyPrinted),
              let json = String(data: data, encoding: .utf8) else {
            return "HTTP/1.1 500 Internal Server Error\r\nContent-Type: application/json\r\n\r\n{\"error\":\"serialization failed\"}"
        }
        return "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(json.utf8.count)\r\n\r\n\(json)"
    }
    
    /// - Input: нет.
    /// - Output: HTTP 404 с JSON-ошибкой.
    /// - What: стандартный ответ на неизвестный маршрут.
    /// - Dependencies: нет.
    package func notFound() -> String {
        return "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\n\r\n{\"error\":\"not found\"}"
    }
}
