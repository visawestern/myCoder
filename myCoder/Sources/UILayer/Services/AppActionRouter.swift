import Foundation

/// Semantic bridge between the local HTTP API and AppState. Every mutation is
/// applied on the main actor; the endpoint catalog lives in
/// `AppActionRouter+Catalog.swift`, domain handlers in the sibling
/// `AppActionRouter+*` files. The catalog is the discovery contract for
/// automation clients (and mirrors the app's primary buttons/commands).
@MainActor
package final class AppActionRouter {
    /// Общий экземпляр процесса (книга, п. 3.4): диспетчер без своего
    /// изменяемого состояния — окно, его `AppEnvironment` и `AppUIServices`
    /// приходят параметром `appState`; меню, API и панели зовут одну точку входа.
    package static let shared = AppActionRouter()

    private let accessibility: AppAccessibilityBridge

    package init() {
        accessibility = .system
    }

    package init(accessibility: AppAccessibilityBridge) {
        self.accessibility = accessibility
    }

    // MARK: - Dispatch

    /// Главная точка входа: выполняет действие по имени и возвращает JSON-результат.
    ///
    /// - Input: имя действия, словарь параметров и `AppState`.
    /// - Output: словарь ответа (обычно с `ok`).
    /// - What: большой `switch` по `action` направляет в обработчик (`app.state`, UI, чат, remote-действия и др.); неизвестное действие бросает `AppActionError.unknownAction`, неверные параметры — ошибки валидации обработчиков; выполняется на `@MainActor`.
    /// - Dependencies: `AppState`, обработчики действий роутера.
    @MainActor
    package func perform(action: String, params: [String: Any], appState: AppState, source: ActionCallSource = .local) async throws -> [String: Any] {
        // Phase 4.1: проверка уровня доступа ДО диспетча. Локальный канал
        // не ограничен; remote — deny by default (см. AppActionAccessPolicy).
        if case .deny(let reason) = AppActionAccessPolicy.decision(
            action: action, source: source, params: params,
            levels: AppActionAccessPolicy.levelsByAction(catalog: Self.catalog)) {
            throw AppActionError.accessDenied(reason)
        }
        switch action {
        case "app.state":
            return snapshot(appState: appState)
        case "app.activate":
            accessibility.activate()
            return ["status": "activated"]
        case "app.settings.open":
            if let raw = params["tab"] as? String, let tab = SettingsTab(rawValue: raw) {
                appState.settingsTab = tab
            }
            appState.showSettings = true
            return ["status": "open", "tab": appState.settingsTab.rawValue]
        case "app.settings.close":
            appState.showSettings = false
            return ["status": "closed"]
        case "app.sidebar.toggle":
            appState.sidebarVisible = bool(params["visible"]) ?? !appState.sidebarVisible
            return ["visible": appState.sidebarVisible]
        case "app.terminal.toggle":
            appState.showTerminal = bool(params["visible"]) ?? !appState.showTerminal
            return ["visible": appState.showTerminal]
        case "app.goal.toggle":
            appState.showGoal = bool(params["visible"]) ?? !appState.showGoal
            return ["visible": appState.showGoal]
        case "app.search.toggle":
            appState.showSearch = bool(params["visible"]) ?? !appState.showSearch
            return ["visible": appState.showSearch]
        case "app.notifications.toggle":
            appState.showNotifications = bool(params["visible"]) ?? !appState.showNotifications
            return ["visible": appState.showNotifications]
        case "app.language.set":
            let raw = try requireString("language", params)
            let language = Self.language(named: raw)
            guard let language else {
                throw AppActionError.invalidParameter("language", raw)
            }
            appState.setLanguage(language)
            return ["language": language.rawValue]
        case "app.agentMode.set":
            let raw = try requireString("mode", params)
            guard let mode = AgentMode(rawValue: raw) else {
                throw AppActionError.invalidParameter("mode", raw)
            }
            appState.agentMode = mode
            return ["mode": mode.rawValue]
        case "app.accessLevel.set":
            let raw = try requireString("level", params)
            guard let level = AccessLevel(rawValue: raw) else {
                throw AppActionError.invalidParameter("level", raw)
            }
            appState.accessLevel = level
            return ["level": level.rawValue]
        case "app.variant.set":
            let raw = try requireString("variant", params)
            appState.selectedVariant = raw
            return ["variant": raw]
        case "app.flag.set":
            let name = try requireString("name", params)
            let value = try requireBool("value", params)
            switch name {
            case "maxTokens": appState.maxTokens = value
            case "askBeforeChanges": appState.askBeforeChanges = value
            case "inputDropdownEnabled": appState.inputDropdownEnabled = value
            default: throw AppActionError.invalidParameter("name", name)
            }
            return ["name": name, "value": value]

        case "app.contextMode.set":
            let raw = try requireString("mode", params)
            guard let mode = ContextMode(rawValue: raw) else {
                throw AppActionError.invalidParameter("mode", raw)
            }
            guard appState.selectContextMode(mode) else {
                throw AppActionError.failed("internal model required for mode \(raw): assign one via internalModel.add")
            }
            return ["contextMode": appState.contextMode.rawValue,
                    "effectiveContextMode": appState.effectiveContextMode.rawValue]

        case "project.list":
            return ["workspaces": appState.workspaces.map(workspaceRow)]
        case "project.state":
            return projectState(appState: appState)
        case "project.create":
            return try createProject(params: params, appState: appState)
        case "project.open":
            return try openProject(params: params, appState: appState)
        case "project.select":
            return try selectProject(params: params, appState: appState)
        case "project.finder.open":
            let path = (params["path"] as? String) ?? appState.selectedWorkspace?.path
            guard let path, !path.isEmpty else {
                throw AppActionError.missingParameter("path")
            }
            appState.openFolderInFinder(path)
            return ["status": "opened", "path": path]
        case "project.creation.begin":
            let mode = ProjectCreationMode(rawValue: (params["mode"] as? String) ?? "empty") ?? .empty
            appState.beginProjectCreation(mode: mode)
            return ["showProjectCreation": true, "mode": mode.rawValue]
        case "project.creation.cancel":
            appState.showProjectCreation = false
            return ["showProjectCreation": false]

        case "wizard.state":
            let session = try wizardSession(params: params, appState: appState)
            return wizardState(session: session, appState: appState)
        case "wizard.save":
            let session = try wizardSession(params: params, appState: appState)
            if let goal = params["goal"] as? String { session.draft.goal = goal }
            if let stack = params["stack"] as? String { session.draft.stack = stack }
            if let constraints = params["constraints"] as? String { session.draft.constraints = constraints }
            if let model = params["plannerModel"] as? String { session.draft.plannerModel = model }
            if let model = params["coderModel"] as? String { session.draft.coderModel = model }
            guard session.saveDraft() else {
                throw AppActionError.failed(session.errorMessage ?? "Could not save the wizard draft")
            }
            return wizardState(session: session, appState: appState)
        case "wizard.interview.start":
            let session = try wizardSession(params: params, appState: appState)
            guard session.draft.step == .interview else {
                throw AppActionError.failed("Save the project brief and model roles first")
            }
            await session.submitAnswer("")
            if let error = session.errorMessage { throw AppActionError.failed(error) }
            return wizardState(session: session, appState: appState)
        case "wizard.answer":
            let session = try wizardSession(params: params, appState: appState)
            let answer = try requireString("answer", params)
            await session.submitAnswer(answer)
            if let error = session.errorMessage { throw AppActionError.failed(error) }
            return wizardState(session: session, appState: appState)
        case "wizard.spec.generate":
            let session = try wizardSession(params: params, appState: appState)
            await session.generateSpecification()
            if let error = session.errorMessage { throw AppActionError.failed(error) }
            return wizardState(session: session, appState: appState)
        case "wizard.spec.edit":
            let session = try wizardSession(params: params, appState: appState)
            let markdown = try requireString("markdown", params)
            session.saveSpecificationEdits(markdown)
            if let error = session.errorMessage { throw AppActionError.failed(error) }
            return wizardState(session: session, appState: appState)
        case "wizard.decompose":
            let session = try wizardSession(params: params, appState: appState)
            await session.generateDecomposition()
            if let error = session.errorMessage { throw AppActionError.failed(error) }
            return wizardState(session: session, appState: appState)
        case "wizard.node.status":
            let session = try wizardSession(params: params, appState: appState)
            let node = try resolveNode(params: params, session: session)
            let status = try requireString("status", params)
            guard session.updateNodeStatus(nodeID: node.id, status: status) else {
                throw AppActionError.failed(session.errorMessage ?? "Could not update the node")
            }
            return wizardState(session: session, appState: appState)
        case "wizard.node.start":
            let session = try wizardSession(params: params, appState: appState)
            let node = try resolveNode(params: params, session: session)
            guard let chat = appState.startSpecNodeCoding(wizard: session, node: node) else {
                throw AppActionError.failed(session.errorMessage ?? "Could not start the node")
            }
            let updated = session.nodes.first(where: { $0.id == node.id }) ?? node
            return [
                "chatId": chat.id,
                "node": nodeRow(updated, session: session)
            ]
        case "wizard.node.next":
            let session = try wizardSession(params: params, appState: appState)
            guard let node = session.nextRunnableNode() else {
                return ["node": NSNull(), "reason": "No runnable node"]
            }
            return ["node": nodeRow(node, session: session)]
        case "wizard.node.linkSession":
            let session = try wizardSession(params: params, appState: appState)
            let node = try resolveNode(params: params, session: session)
            let sessionID = try requireString("sessionId", params)
            let state = (params["state"] as? String) ?? "active"
            guard session.linkSession(sessionID, toNode: node.id, state: state) else {
                throw AppActionError.failed(session.errorMessage ?? "Could not link the session")
            }
            return ["status": "linked", "nodeId": node.id, "sessionId": sessionID]
        case "wizard.finish":
            let session = try wizardSession(params: params, appState: appState)
            let forced = bool(params["forced"]) ?? false
            guard session.finishWizard(forced: forced) else {
                throw AppActionError.failed(session.errorMessage ?? "Wizard is not ready")
            }
            appState.finishSpecWizard(for: session.projectPath)
            return wizardState(session: session, appState: appState)

        case "session.list":
            return ["sessions": appState.sessions.map(sessionRow), "selectedSessionId": appState.selectedSession?.id ?? ""]
        case "session.select":
            let id = try requireString("id", params)
            guard let session = appState.sessions.first(where: { $0.id == id })
                    ?? appState.materializeSessionFromDatabase(id: id) else {
                throw AppActionError.notFound("session \(id)")
            }
            appState.selectSession(session)
            return ["selectedSessionId": session.id]
        case "session.new":
            let title = (params["title"] as? String) ?? "New chat"
            let session = appState.createStandaloneSession(title: title)
            // Select through the app so the chat panel reloads the message
            // store; assigning `selectedSession` directly left the previous
            // chat on screen.
            appState.selectSession(session)
            return sessionRow(session)
        case "session.rename":
            let id = try requireString("id", params)
            let title = try requireString("title", params)
            appState.renameSessionInDatabaseUI(id: id, title: title)
            return ["id": id, "title": title]
        case "session.delete":
            let id = try requireString("id", params)
            guard appState.canModifyWorkspaceChat(id) else {
                throw AppActionError.failed(L.t("This chat is running in another window"))
            }
            appState.deleteSessionInDatabaseUI(id: id)
            return ["deleted": id]
        case "session.export":
            let id = try requireString("id", params)
            guard let markdown = appState.sessionTranscriptMarkdown(sessionId: id) else {
                throw AppActionError.notFound("session transcript \(id)")
            }
            let title = appState.sessions.first(where: { $0.id == id })?.title ?? "chat"
            let fileName = SessionTranscriptLogic.fileName(title: title)
            let destination: URL
            if let raw = params["path"] as? String, !raw.isEmpty {
                destination = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
            } else {
                destination = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Downloads", isDirectory: true)
                    .appendingPathComponent(fileName)
            }
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try markdown.write(to: destination, atomically: true, encoding: .utf8)
            return ["path": destination.path, "bytes": markdown.utf8.count]
        case "chat.send":
            let message = try requireString("message", params)
            let result = MyCoderAPIServer.dispatchAPISend(
                appState: appState,
                providerId: params["providerId"] as? String,
                modelId: params["modelId"] as? String,
                chatId: params["chatId"] as? String,
                message: message, headless: params["headless"] as? Bool == true
            )
            let target: MyCoderAPIServer.ResolvedSendTarget
            switch result {
            case .success(let resolved): target = resolved
            case .failure(.readOnly):
                return ["status": "refused", "reason": MyCoderAPIServer.APISendRefusal.readOnly.rawValue]
            case .failure(let refusal): throw AppActionError.failed(refusal.rawValue)
            }
            return [
                "status": "sent",
                "chatId": target.chatID,
                "providerId": target.providerID,
                "modelId": target.modelID
            ]
        case "chat.stop":
            if appState.environment.isBusyInAnotherWindow((params["chatId"] as? String) ?? appState.selectedSession?.id) {
                return ["status": "idle"]
            }
            if let chat = (params["chatId"] as? String) ?? appState.selectedSession?.id,
               appState.environment.headlessTurns.stop(chat) { return ["status": "stopping"] }
            if let chat = params["chatId"] as? String, chat != appState.selectedSession?.id {
                return ["status": "idle"]
            }
            WindowGenerationStopNotification.post(to: appState.environment)
            return ["status": "stopping"]
        case "session.draft":
            return try await sessionDraft(params: params, appState: appState)
        case "composer.input":
            return try composerInput(params: params, appState: appState)
        case "terminal.run":
            let command = try requireString("command", params)
            let directory = (params["path"] as? String) ?? appState.selectedWorkspace?.path ?? ""
            let timeout = min(max(int(params["timeout"]) ?? 30, 1), 600)
            let result = await Task.detached {
                TerminalActionRuntime.run(command, directory, TimeInterval(timeout))
            }.value
            return ["output": result.output, "exitCode": Int(result.exitCode)]
        case "subagent.spawn":
            return try await subagentSpawn(params: params, appState: appState)

        case "context.compaction.stop", "context.compaction.rollback", "context.compaction.retry":
            // The compaction lives in the chat panel (it owns the task and
            // the message store), so the router only asks for the action.
            let control = String(action.split(separator: ".").last ?? "")
            NotificationCenter.default.post(
                name: .apiCompactionControlRequested,
                object: appState.environment,
                userInfo: ["action": control]
            )
            return ["status": "requested", "action": control]

        case "context.compaction.chooseModel":
            // The model menu of the banner is a choice too — it must be
            // reachable without the accessibility tree.
            let providerID = try requireString("providerID", params)
            let modelID = try requireString("modelID", params)
            guard !appState.isRetiredProvider(providerID) else {
                throw AppActionError.invalidParameter("providerID", "This provider is no longer supported.")
            }
            NotificationCenter.default.post(
                name: .apiCompactionControlRequested,
                object: appState.environment,
                userInfo: [
                    "action": "chooseModel",
                    "providerID": providerID,
                    "modelID": modelID
                ]
            )
            return ["status": "requested", "action": "chooseModel",
                    "providerID": providerID, "modelID": modelID]

        case "browser.fetch":
            return try await BrowserFetchAPILogic.performInApp(
                params: params, projectRoot: appState.toolWorkingDirectory,
                accessLevel: appState.effectiveAccessLevel,
                services: appState.environment.toolServices)

        case "provider.list":
            return ["providers": providerRows(appState: appState)]
        case "provider.select":
            let id = try requireString("id", params)
            guard !appState.isRetiredProvider(id) else {
                throw AppActionError.invalidParameter("id", "This provider is no longer supported.")
            }
            appState.selectProvider(id, persistPreference: false)
            return ["providerId": appState.selectedProviderID, "modelId": appState.effectiveSelectedModel()]
        case "model.select":
            let id = try requireString("id", params)
            appState.selectModel(id, persistPreference: false)
            return ["modelId": appState.selectedModel]
        case "model.list":
            return ["models": appState.availableModels, "selectedModel": appState.effectiveSelectedModel()]
        case "internalModel.list":
            return ["models": internalModelRows(store: appState.environment.internalModels)]
        case "internalModel.add":
            let providerID = try requireString("providerId", params)
            let modelID = try requireString("modelId", params)
            guard !appState.isRetiredProvider(providerID) else {
                throw AppActionError.invalidParameter("providerId", "This provider is no longer supported.")
            }
            let store = appState.environment.internalModels
            store.add(InternalModelRef(providerID: providerID, modelID: modelID))
            return ["models": internalModelRows(store: store)]
        case "internalModel.remove":
            let providerID = try requireString("providerId", params)
            let modelID = try requireString("modelId", params)
            let store = appState.environment.internalModels
            store.remove(InternalModelRef(providerID: providerID, modelID: modelID))
            return ["models": internalModelRows(store: store)]

        case "git.refresh", "git.commit", "git.push", "git.branch.checkout", "git.pr.create":
            return try await gitAction(action: action, params: params, appState: appState)

        case "approval.list":
            return ["approvals": appState.environment.approvals.allPendingApprovals().map { entry in
                AppEventPayloads.approvalPayload(
                    entry.approval, sessionID: entry.sessionID, assistantID: entry.assistantID)
            }]
        case "question.answer":
            guard let answers = params["answers"] as? [[String]] else {
                throw AppActionError.missingParameter("answers")
            }
            let requestID = params["requestID"] as? String
            if let pending = appState.pendingQuestionRequest {
                if pending.replyOrigin == .capturedLocal, requestID == nil {
                    throw AppActionError.missingParameter("requestID")
                }
                guard pending.answerRoute(expectedRequestID: requestID) != .stale else {
                    throw AppActionError.failed("The question is no longer current")
                }
            }
            var info: [String: Any] = ["answers": answers]
            if let requestID { info["requestID"] = requestID }
            NotificationCenter.default.post(
                name: .submitPlanQuestionAnswers, object: appState.environment, userInfo: info)
            return ["submitted": true, "count": answers.count]

        case "toolApproval.resolve":
            let approvalID = try requireString("id", params)
            let approved = try requireBool("approved", params)
            // Headless/CEO-путь: без окна единственный подписчик уведомления
            // отсутствует, поэтому сначала снимаем блокировку в самом центре.
            appState.environment.approvals.resolve(id: approvalID, approved: approved)
            NotificationCenter.default.post(
                name: .localToolApprovalResolved,
                object: appState.environment,
                userInfo: ["approvalID": approvalID, "approved": approved]
            )
            return ["status": "resolved", "approvalID": approvalID, "approved": approved]
        case "ui.tree":
            let depth = int(params["depth"]) ?? 8
            let limit = int(params["limit"]) ?? 1200
            return accessibility.tree(maxDepth: depth, limit: limit)
        case "ui.click":
            return try accessibility.click(params: params)
        case "ui.mouseMove", "ui.mouseClick", "ui.rightClick":
            guard let x = params["x"] as? NSNumber else {
                throw AppActionError.missingParameter("x")
            }
            guard let y = params["y"] as? NSNumber else {
                throw AppActionError.missingParameter("y")
            }
            switch action {
            case "ui.mouseMove":
                return appState.environment.chatScrollBridge.moveMouse(axX: x.doubleValue, axY: y.doubleValue)
            case "ui.rightClick":
                return appState.environment.chatScrollBridge.rightClickMouse(axX: x.doubleValue, axY: y.doubleValue)
            default:
                return appState.environment.chatScrollBridge.clickMouse(axX: x.doubleValue, axY: y.doubleValue)
            }
        case "ui.menu":
            return try accessibility.menu()
        case "ui.menuClick":
            return try accessibility.menuClick(params: params)
        case "ui.setValue":
            return try accessibility.setValue(params: params)
        case "ui.invoke":
            // Internal "button press": dispatches the named action directly,
            // without macOS Accessibility permission. The AX-based ui.click
            // stays available for real pointer automation.
            let target = try requireString("action", params)
            guard target != "ui.invoke" else {
                throw AppActionError.failed("ui.invoke cannot invoke itself")
            }
            let nested = params["params"] as? [String: Any] ?? [:]
            // Канал вызова пробрасывается во вложенный диспатч (F-R6-2):
            // без этого вложенное действие исполнялось бы как локальное,
            // и одна правка каталога превратила бы ui.invoke в полный обход.
            return try await perform(action: target, params: nested, appState: appState, source: source)

        // Удалённый myCoder: HTTPS-handshake + сжатый AES-128-GCM обмен.
        // Диспетчер живёт в AppActionRouter+Remote (лимит 600 строк файла).
        case "remote.server.start", "remote.server.stop", "remote.token",
             "remote.connect", "remote.state", "remote.invoke",
             "remote.screenshot", "remote.disconnect":
            return try await remoteAction(
                action: action, params: params,
                controller: appState.uiServices.remote, display: appState.uiServices.remoteDisplay)

        // Автономный CEO-режим: заказчик даёт задание и принимает этапы.
        case "ceo.submitTask", "ceo.state", "ceo.acceptSpec", "ceo.feedback",
             "ceo.pause", "ceo.resume", "ceo.stop":
            return try await ceoAction(action: action, params: params, controller: appState.uiServices.ceo)
        case "ceo.approval.resolve":
            return ceoResolveApproval(params: params, appState: appState)

        // Вкладки проектов в тонкой полосе над чатом.
        case "tabs.open":
            return openProjectTab(params: params, appState: appState)
        case "tabs.select":
            return try selectProjectTab(params: params, appState: appState)
        case "tabs.close":
            return try closeProjectTab(params: params, appState: appState)
        case "tabs.newChat":
            return try newChatFromTab(params: params, appState: appState)
        case "tabs.state":
            return projectTabsState(appState: appState)
        case "ui.titlebar":
            return titlebarState(appState: appState)

        case "goal.state":
            return goalState(appState: appState, params: params)
        case "goal.list":
            let context = goalContext(appState: appState, params: params)
            let goals = GoalContextLogic.visibleGoals(
                GoalStore.load(homeDirectory: Self.homeDirectory),
                context: context
            )
            return ["goals": goals.map(goalRow)]
        case "goal.create":
            let title = try requireString("title", params)
            return try applyGoal(.create(title: title), appState: appState, params: params)
        case "goal.start":
            return try applyGoal(.start, appState: appState, params: params)
        case "goal.pause":
            return try applyGoal(.pause, appState: appState, params: params)
        case "goal.resume":
            return try applyGoal(.resume, appState: appState, params: params)
        case "goal.delete":
            let index = int(params["index"])
            return try applyGoal(.delete(index: index), appState: appState, params: params)
        case "goal.edit":
            let title = try requireString("title", params)
            return try applyGoal(.edit(title: title), appState: appState, params: params)
        case "goal.verify":
            let answer = params["answer"] as? String ?? ""
            return try await verifyGoal(answer: answer, appState: appState, params: params)

        case "ui.screenshot":
            return try screenshot(params: params, source: source)
        case "ui.screenshots.list":
            return ["screenshots": ScreenshotsStore.list().map(\.dictionary)]

        case "chat.rollback":
            // Полный откат диалога к запросу: тот же путь, что и кнопка
            // «Откатить к этому запросу» в чате (уведомление rollbackRequested).
            let request = try Self.rollbackRequest(
                params: params,
                defaultChatID: appState.selectedSession?.id
            )
            guard appState.canModifyWorkspaceChat(request.chatID) else {
                throw AppActionError.failed(L.t("This chat is running in another window"))
            }
            NotificationCenter.default.post(
                name: .rollbackRequested,
                object: appState.environment,
                userInfo: ["messageId": request.messageID, "chatId": request.chatID ?? ""]
            )
            return ["ok": true, "messageId": request.messageID, "chatId": request.chatID ?? ""]

        default:
            throw AppActionError.unknownAction(action)
        }
    }

}
