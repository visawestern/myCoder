import SwiftUI
import AppKit

extension ChatPanelView {
    @MainActor
    /// - Input: текст, файлы, изображения, ошибка, id существующего сообщения.
    /// - Output: нет.
    /// - What: сохраняет отклонённую отправку и уведомление, чтобы не потерять ввод.
    /// - Dependencies: `FileInfo`, `ClipboardImage`, `messageStore`.
    package func recordRejectedSend(text: String,
                                    files: [FileInfo],
                                    images: [ClipboardImage],
                                    error: String,
                                    existingUserMessageID: String? = nil) {
        let preparedSessionID: String?
        if messageStore.currentSessionID == nil {
            preparedSessionID = appState.prepareLocalSessionForSend(title: text)
            messageStore.currentSessionID = preparedSessionID
        } else {
            preparedSessionID = messageStore.currentSessionID
        }
        // Force-send already appended the user bubble; never append a second
        // copy just because the send was rejected.
        if existingUserMessageID == nil {
            let userMessage = Message(
                role: .user,
                content: text,
                files: files.isEmpty ? nil : files,
                parts: MessagePartsBuilder.displayParts(text: text, images: images)
            )
            messageStore.append(userMessage)
        }
        messageStore.append(Message(role: .assistant, content: error, isFinished: true))
        if let preparedSessionID,
           let preparedSession = appState.sessions.first(where: { $0.id == preparedSessionID }) {
            appState.selectedSession = preparedSession
        }
    }

    @MainActor
    /// - Input: маршрут, заголовок, id сессии.
    /// - Output: id сессии для добавления сообщения или nil.
    /// - What: создаёт/находит сессию перед append.
    /// - Dependencies: `SendRoute`, `messageStore`.
    package func prepareSessionBeforeAppending(
        route: SendRoute,
        title: String,
        sessionID: String?
    ) async -> String? {
        // The send targets the session captured when it was requested, not
        // whatever chat happens to be visible after the preparation awaits.
        if let sessionID {
            return sessionID
        }

        if case .mimoServe = route {
            do {
                let remote = try await appState.mimoClient.createSession(title: String(title.prefix(50)))
                if let workspace = appState.selectedWorkspace {
                    DatabaseBridge.shared.createSession(
                        id: remote.id,
                        projectId: workspace.path,
                        title: remote.title,
                        directory: workspace.path,
                        branch: workspace.branch,
                        agentMode: appState.agentMode.rawValue,
                        modelId: appState.selectedModel.isEmpty ? nil : appState.selectedModel,
                        providerId: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID
                    )
                } else {
                    // Audit 2026-09-09: a serve-route chat started with NO
                    // workspace got no DB row at all (only the `if let
                    // workspace` branch persisted) — after restart it
                    // vanished from the sidebar even though its messages
                    // live in the global DB under the server session id.
                    // Persist it as standalone so it survives and shows in
                    // the Chats group like every other workspace-less chat.
                    DatabaseBridge.shared.createSession(
                        id: remote.id,
                        projectId: ChatSession.standaloneProjectKey,
                        title: remote.title,
                        directory: ChatSession.standaloneProjectKey,
                        branch: nil,
                        agentMode: appState.agentMode.rawValue,
                        modelId: appState.selectedModel.isEmpty ? nil : appState.selectedModel,
                        providerId: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID
                    )
                }
                appState.registerSessionFromServer(
                    id: remote.id,
                    title: remote.title,
                    directory: appState.selectedWorkspace?.path ?? remote.directory,
                    select: false
                )
                return remote.id
            } catch {
                return nil
            }
        }

        return appState.prepareLocalSessionForSend(title: title)
    }

    /// - Input: an unavailable slash-command name, not expanded template content.
    /// - Output: a local notice; draft, attachments and history stay untouched.
    /// - What: never erase the user's text or submit a raw marker when its command disappears.
    /// - Dependencies: explicit window language and the existing shell notice.
    func rejectUnavailableSlashCommand(_ name: String) {
        appState.shellActionNotice = String(format: AppLocalization.string(.terminalCommandNotFound,
            language: appState.appLanguage), "/" + name)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: проверяет доступ, валидирует ввод и запускает отправку в выбранный маршрут.
    /// - Dependencies: `SubagentChatAccessLogic`, `L.t`, `messageText`, `attachmentStore`.
    package func sendMessage() {
        let targetSessionID = messageStore.currentSessionID ?? appState.selectedSession?.id
        guard appState.canModifyWorkspaceChat(targetSessionID) else { return }
        // A sub-agent chat is managed by its parent agent: user messages
        // would race the parent's writes into the same transcript.
        guard SubagentChatAccessLogic.canCompose(appState.selectedSession) else {
            appState.shellActionNotice = L.t(AppLocalizationKey.locSubagentChatReadOnly)
            return
        }
        guard MessageSendValidation.canSend(
            text: messageText,
            images: attachmentStore.attachedImages,
            files: attachmentStore.attachedFiles
        ) else { return }

        // Slash command interception (plan Раздел 5 Блок 3 п.30). Commands that
        // don't map to plain text are handled locally and short-circuit the send;
        // instruction-injecting commands rewrite the outgoing text.
        if messageText.hasPrefix("/") {
            let parsed = SlashCommandRegistry.parse(messageText)
            let builtIn = parsed.flatMap { BuiltInSlashCommand(rawValue: $0.name) }
            let executor = SlashCommandExecutor(
                hasGitRepo: !(appState.selectedWorkspace?.path ?? "").isEmpty,
                commands: builtIn == nil ? SlashCommandRegistry.allCommands() : SlashCommandRegistry.builtInCommands)
            let action = executor.execute(messageText)
            switch action {
            case .setSessionGoal(let goal):
                appState.setCurrentSessionGoal(goal)
                messageText = ""
                messageStore.append(Message(role: .assistant, content: "🎯 Goal set: \(goal)", isFinished: true))
                return
            case .showSessionGoal:
                let g = appState.currentSessionGoal ?? "(no goal set)"
                messageText = ""
                messageStore.append(Message(role: .assistant, content: "🎯 Current goal: \(g)", isFinished: true))
                return
            case .compactConversation:
                guard let owner = commandPresentationOwner(), let chat = owner.scope.chatID else { return }
                messageText = ""
                Task {
                    await self.compactConversation(reason: "manual /compact", sessionID: chat,
                        manualOwnerIsCurrent: { self.commandPresentationOwner() == owner })
                }
                return
            case .remember(let fact):
                guard let owner = commandPresentationOwner() else {
                    appState.shellActionNotice = L.t(.locMemoryFailed)
                    return
                }
                messageText = ""
                Task { await self.rememberProjectFact(fact, owner: owner) }
                return
            case .goal(let goalCommand):
                messageText = ""
                Task { await self.runGoalCommand(goalCommand) }
                return
            case .gitRequiredError(let cmd):
                messageText = ""
                messageStore.append(Message(role: .assistant, content: "Command /\(cmd) needs a git repository in this workspace.", isFinished: true))
                return
            case .unknownCommand(let name, _):
                rejectUnavailableSlashCommand(name)
                return
            case .projectCommand(let command, let arguments):
                messageText = ""
                runProjectCommand(command, arguments: arguments)
                return
            case .summarizeConversation:
                messageText = ""
                summarizeVisibleConversation()
                return
            case .enterPlanMode:
                appState.agentMode = .plan
                messageText = parsed?.argument ?? ""
                return
            case .openCommitComposer, .createPullRequest, .requestReview, .showContext:
                messageText = ""
                dispatchWorkspaceCommand(action)
                return
            case .injectInstruction(let instruction):
                switch ComposerInstructionPreparation.decide(instruction: instruction, builtIn: builtIn,
                    parsed: parsed, files: attachmentStore.attachedFiles, images: attachmentStore.attachedImages) {
                case .needsTarget(let command):
                    appState.shellActionNotice = command.description
                    return
                case .ready(let preparedInstruction):
                    messageText = preparedInstruction
                }
            case .passthrough:
                break
            }
        }
        // A send is already preparing its context; a second one would race
        // with it. The composer keeps the text and the input bar says why.
        guard !appState.isCompilingContext else { return }
        if let error = SendReadinessLogic.connectionValidationError(
            serverConnected: appState.serverConnected,
            selectedProviderID: appState.selectedProviderID,
            customProviders: appState.customProviders,
            localProviderIDs: appState.localProviderIDs,
            serverProviderIDs: appState.serverProviders.map(\.id)
        ) {
            let rejectedText = messageText
            let rejectedFiles = attachmentStore.attachedFiles
            let rejectedImages = attachmentStore.attachedImages
            recordRejectedSend(text: rejectedText, files: rejectedFiles, images: rejectedImages, error: error)
            messageText = ""
            clearDraft()
            attachmentStore.clear()
            restoreStashedDraftIfNeeded()
            return
        }
        if let error = SendReadinessLogic.sendValidationError(
            modelID: appState.selectedModel,
            providerID: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID,
            effectiveModelID: appState.effectiveSelectedModel()
        ) {
            let rejectedText = messageText
            let rejectedFiles = attachmentStore.attachedFiles
            let rejectedImages = attachmentStore.attachedImages
            recordRejectedSend(text: rejectedText, files: rejectedFiles, images: rejectedImages, error: error)
            messageText = ""
            clearDraft()
            attachmentStore.clear()
            restoreStashedDraftIfNeeded()
            return
        }
        
        let text = messageText
        let includeGuide = pointGuideDraft.map { pointGuideExclusion != $0 }
        pointGuideExclusion = nil
        let files = attachmentStore.attachedFiles
        let images = attachmentStore.attachedImages
        messageText = ""
        clearDraft()
        attachmentStore.clear()
        restoreStashedDraftIfNeeded()
        
        if appState.isLoading {
            let sessionID = messageStore.currentSessionID ?? appState.selectedSession?.id ?? ""
            if ExpectedTaskIntakeLogic.shouldCreateExpectedTask(
                isLoading: true, mode: appState.effectiveContextMode) {
                // Orchestrator mode: the directive becomes an expected task
                // that is assessed against the running turn instead of a
                // blind queue entry (the orchestrator decides when/how it runs).
                let task = ExpectedTask(
                    sessionID: sessionID,
                    text: text,
                    files: files,
                    images: images
                )
                appState.environment.expectedTasks.add(task)
                assessExpectedTask(task)
                return
            }
            messageQueue.enqueue(
                text: text,
                files: files,
                images: images,
                type: MessageType(from: appState.agentMode),
                sessionID: messageStore.currentSessionID ?? appState.selectedSession?.id
            )
            return
        }
        
        // Capture the target chat now: the task may start after the user has
        // already switched to another chat.
        let environment = appState.environment
        guard let reservation = environment.workspaceActivity.reserve(targetSessionID, for: environment.turnPhases)
        else { return }
        // Run the whole turn off the main actor so the UI never freezes while
        // the model/tools work (user directive 2026-10-30: интерфейс не
        // блокируется при отправке). UI updates inside hop back to main via
        // `MainActor.run`/`messageStore`.
        let handoff = ComposerTurnHandoff(text: text, files: files, images: images,
                                          sessionID: targetSessionID, includeGuide: includeGuide)
        currentTask = Task.detached(priority: .userInitiated) {
            await handoff.deliver { captured in
                await sendDirectly(text: captured.text, files: captured.files, images: captured.images,
                                   sessionID: captured.sessionID, includeGuide: captured.includeGuide)
            }
            await environment.workspaceActivity.release(targetSessionID, token: reservation)
        }
    }

    /// Move a queued message back into the composer. The draft that was already
    /// in the composer is stashed and restored after the edited message is sent.
    @MainActor
    /// - Input: `queued` — QueuedMessage
    /// - Output: нет
    /// - What: Move a queued message back into the composer. The draft that was already in the composer is stashed and restored after the edited message is sent.
    /// - Dependencies: `QueuedMessage`, `ComposerDraftSnapshot`, `MessageType`
    package func editQueuedMessage(_ queued: QueuedMessage) {
        guard messageQueue.remove(id: queued.id) != nil else { return }
        appState.environment.expectedTasks.settleQueuedDirective(queued, as: .cancelled)
        let current = ComposerDraftSnapshot(
            text: messageText,
            files: attachmentStore.attachedFiles,
            images: attachmentStore.attachedImages
        )
        if composerHoldsQueuedMessage, !current.isEmpty {
            // Switching edit targets: put the previously edited queued message
            // back instead of silently discarding it.
            messageQueue.enqueue(
                text: current.text,
                files: current.files,
                images: current.images,
                type: MessageType(from: appState.agentMode),
                sessionID: queued.sessionID
            )
        } else if stashedComposerDraft == nil, !current.isEmpty {
            stashedComposerDraft = current
        }
        messageText = queued.text
        attachmentStore.replaceImages(queued.images)
        attachmentStore.replaceFiles(queued.files)
        composerHoldsQueuedMessage = true
        queuedEditSessionID = queued.sessionID
            ?? messageStore.currentSessionID
            ?? appState.selectedSession?.id
        restoreStashedDraftAfterSend = stashedComposerDraft != nil
        appState.inputFocusRequest += 1
    }

    /// Interrupt the current turn and send this queued message immediately.
    /// Remaining queued messages stay visible and resume after the forced send.
    @MainActor
    /// - Input: `queued` — QueuedMessage
    /// - Output: нет
    /// - What: Interrupt the current turn and send this queued message immediately. Remaining queued messages stay visible and resume after the forced send.
    /// - Dependencies: `QueuedMessage`, `SubagentChatAccessLogic.canCompose`, `AppLocalizationKey.locSubagentChatReadOnly`, `ForcedSendOrderingLogic.run`, `ForcedSendOrderingLogic.abort`
    package func forceSendQueued(_ queued: QueuedMessage) {
        guard SubagentChatAccessLogic.canCompose(appState.selectedSession) else {
            appState.shellActionNotice = L.t(AppLocalizationKey.locSubagentChatReadOnly)
            return
        }
        let previousTask = currentTask
        guard messageQueue.beginForcedSend(
            id: queued.id, store: appState.environment.expectedTasks,
            stop: { stopGeneration(cancelQueued: false) }
        ) else { return }
        currentTask = Task { @MainActor in
            // Пузырь показывается до обрыва прошлого хода: иначе лента
            // оставалась пустой, пока старый ответ дописывался, и пользователь
            // отправлял запрос повторно.
            await ForcedSendOrderingLogic.run(
                showUserMessage: { await appendOptimisticUserMessage(queued) },
                // Прошлый ход ОБРЫВАЕТСЯ, а не дожидается: иначе оба запроса
                // шли параллельно и оба писали в один чат (owner directive
                // 2026-12-03 — force-send заменяет ответ).
                abortPreviousTurn: {
                    await ForcedSendOrderingLogic.abort(previousTask)
                },
                send: { optimisticID in
                    await sendDirectly(
                        text: queued.text,
                        files: queued.files,
                        images: queued.images,
                        agentModeOverride: queued.type.toAgentMode,
                        existingUserMessageID: optimisticID,
                        sessionID: queued.sessionID,
                        queuedSince: queued.queuedSince
                    )
                }
            )
            guard !Task.isCancelled else { return }
            messageQueue.resume()
            if !appState.isLoading {
                messageQueue.processNext()
            }
        }
    }

    /// Appends the user bubble for a forced send immediately, with the same
    /// session the send will use. Context parts and attachment payloads are
    /// filled in by `sendDirectly` once compilation finishes.
    @MainActor
    /// - Input: `queued` — QueuedMessage
    /// - Output: String?
    /// - What: Appends the user bubble for a forced send immediately, with the same session the send will use. Context parts and attachment payloads are filled in by `sendDirectly` once compilation finishes.
    /// - Dependencies: `QueuedMessage`, `Message`, `MessagePartsBuilder.displayParts`
    package func appendOptimisticUserMessage(_ queued: QueuedMessage) async -> String? {
        let route = currentRoute()
        let sessionID = await prepareSessionBeforeAppending(
            route: route,
            title: queued.text,
            sessionID: queued.sessionID
                ?? messageStore.currentSessionID
                ?? appState.selectedSession?.id
        )
        let message = Message(
            role: .user,
            content: queued.text,
            files: queued.files.isEmpty ? nil : queued.files,
            parts: MessagePartsBuilder.displayParts(text: queued.text, images: queued.images)
        )
        messageStore.append(message, to: sessionID)
        if messageStore.currentSessionID == nil, let sessionID {
            messageStore.currentSessionID = sessionID
        }
        if let sessionID,
           appState.selectedSession?.id == nil || appState.selectedSession?.id == sessionID,
           let preparedSession = appState.sessions.first(where: { $0.id == sessionID }) {
            appState.selectedSession = preparedSession
        }
        return message.id
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: возвращает отложенный черновик в композер после отправки.
    /// - Dependencies: `restoreStashedDraftAfterSend`, `stashedComposerDraft`, `messageText`.
    package func restoreStashedDraftIfNeeded() {
        composerHoldsQueuedMessage = false
        queuedEditSessionID = nil
        guard restoreStashedDraftAfterSend, let draft = stashedComposerDraft else { return }
        messageText = draft.text
        attachmentStore.replaceImages(draft.images)
        attachmentStore.replaceFiles(draft.files)
        stashedComposerDraft = nil
        restoreStashedDraftAfterSend = false
    }

}
