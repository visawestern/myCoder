import SwiftUI
import AppKit
import MyCoderStorage

/// Synchronous admission, not proof a provider request has completed.
enum ComposerSendAdmission: Equatable {
    case accepted, busy, refused
}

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
        sessionID: String?, composerLaunch: ComposerLaunchReceipt? = nil
    ) async -> String? {
        guard composerLaunch?.current(self) != false else { return nil }
        // The send targets the session captured when it was requested, not
        // whatever chat happens to be visible after the preparation awaits.
        if let sessionID {
            return sessionID
        }

        if case .mimoServe = route {
            do {
                let client = composerLaunch?.mimoClient ?? appState.mimoClient
                let remote = try await client.createSession(title: String(title.prefix(50)))
                guard composerLaunch?.current(self) != false else { return nil }
                if let composerLaunch {
                    return try composerLaunch.createFreshSession(self, id: remote.id, title: remote.title)
                }
                let bridge = DatabaseBridge.shared
                if let workspace = appState.selectedWorkspace {
                    bridge.createSession(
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
                    bridge.createSession(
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
                    directory: appState.selectedWorkspace?.path ?? ChatSession.standaloneProjectKey,
                    select: false
                )
                return remote.id
            } catch {
                return nil
            }
        }

        if let composerLaunch {
            do {
                let sessionTitle = ChatTitleLogic.title(for: title, existingTitles: appState.sessions.map(\.title))
                return try composerLaunch.createFreshSession(self, id: UUID().uuidString, title: sessionTitle)
            } catch { return nil }
        }
        return appState.createLocalSessionForSend(title: title)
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
        _ = ComposerHumanSendAdmission.submit { origin in sendMessageWithAdmission(origin: origin) }
    }

    /// - Input: this exact composer and root-bound target.
    /// - Output: whether the synchronous host accepted, held or refused the input.
    /// - What: an API consumer must not mistake a silent pre-dispatch return for acceptance.
    /// - Dependencies: existing composer guards, reservation, queue and local command path.
    @MainActor func sendMessageWithAdmission(origin: ComposerSendProvenance) -> ComposerSendAdmission {
        let targetSessionID = messageStore.currentSessionID ?? appState.selectedSession?.id
        guard appState.canModifyWorkspaceChat(targetSessionID) else { return .busy }
        // A sub-agent chat is managed by its parent agent: user messages
        // would race the parent's writes into the same transcript.
        guard SubagentChatAccessLogic.canCompose(appState.selectedSession) else {
            appState.shellActionNotice = L.t(AppLocalizationKey.locSubagentChatReadOnly)
            return .refused
        }
        guard MessageSendValidation.canSend(
            text: messageText,
            images: attachmentStore.attachedImages,
            files: attachmentStore.attachedFiles
        ) else { return .refused }

        let originalDraft = ComposerDraftSnapshot(text: messageText, files: attachmentStore.attachedFiles,
            images: attachmentStore.attachedImages)
        let isPlainComposerRequest = !messageText.hasPrefix("/")
        // Slash command interception (plan Раздел 5 Блок 3 п.30). Commands that
        // don't map to plain text are handled locally and short-circuit the send;
        // instruction-injecting commands rewrite the outgoing text.
        if messageText.hasPrefix("/") {
            let parsed = SlashCommandRegistry.parse(messageText)
            let builtIn = parsed.flatMap { BuiltInSlashCommand(rawValue: $0.name) }
            let commandState = appState.commandDisabledState
            let executor = SlashCommandExecutor(
                hasGitRepo: !(appState.selectedWorkspace?.path ?? "").isEmpty,
                commands: builtIn == nil ? appState.availableSlashCommands(state: commandState) : SlashCommandRegistry.builtInCommands,
                homeDirectory: appState.registryHomeDirectory,
                customIsEnabled: { !CommandFileManager.isDisabled($0, state: commandState) })
            let action = executor.execute(messageText)
            switch action {
            case .setSessionGoal(let goal):
                appState.setCurrentSessionGoal(goal)
                messageText = ""
                messageStore.append(Message(role: .assistant, content: "🎯 Goal set: \(goal)", isFinished: true))
                return .accepted
            case .showSessionGoal:
                let g = appState.currentSessionGoal ?? "(no goal set)"
                messageText = ""
                messageStore.append(Message(role: .assistant, content: "🎯 Current goal: \(g)", isFinished: true))
                return .accepted
            case .compactConversation:
                guard let owner = commandPresentationOwner(), let chat = owner.scope.chatID else { return .refused }
                messageText = ""
                Task {
                    await self.compactConversation(reason: "manual /compact", sessionID: chat,
                        manualOwnerIsCurrent: { self.commandPresentationOwner() == owner })
                }
                return .accepted
            case .remember(let fact):
                guard let owner = commandPresentationOwner() else {
                    appState.shellActionNotice = L.t(.locMemoryFailed)
                    return .refused
                }
                messageText = ""
                Task { await self.rememberProjectFact(fact, owner: owner) }
                return .accepted
            case .goal(let goalCommand):
                messageText = ""
                Task { await self.runGoalCommand(goalCommand) }
                return .accepted
            case .gitRequiredError(let cmd):
                messageText = ""
                messageStore.append(Message(role: .assistant, content: "Command /\(cmd) needs a git repository in this workspace.", isFinished: true))
                return .accepted
            case .unknownCommand(let name, _):
                rejectUnavailableSlashCommand(name)
                return .refused
            case .projectCommand(let command, let arguments):
                messageText = ""
                runProjectCommand(command, arguments: arguments)
                return .accepted
            case .summarizeConversation:
                messageText = ""
                summarizeVisibleConversation()
                return .accepted
            case .enterPlanMode:
                appState.agentMode = .plan
                messageText = parsed?.argument ?? ""
                return .accepted
            case .openCommitComposer, .createPullRequest, .requestReview, .showContext:
                messageText = ""
                dispatchWorkspaceCommand(action)
                return .accepted
            case .injectInstruction(let instruction):
                switch ComposerInstructionPreparation.decide(instruction: instruction, builtIn: builtIn,
                    parsed: parsed, files: attachmentStore.attachedFiles, images: attachmentStore.attachedImages) {
                case .needsTarget(let command):
                    appState.shellActionNotice = command.description
                    return .refused
                case .ready(let preparedInstruction):
                    messageText = preparedInstruction
                }
            case .passthrough:
                break
            }
        }
        // A send is already preparing its context; a second one would race
        // with it. The composer keeps the text and the input bar says why.
        guard !appState.isCompilingContext, pendingComposerLaunch == nil else { return .busy }
        // A retired ordinary Stop may still be saving a physically started
        // action. Keep the composer draft intact until that attempt settles.
        guard appState.isLoading || admitSettledOrdinaryPredecessor(sessionID: targetSessionID) else { return .busy }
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
            return .accepted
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
            return .accepted
        }
        
        let wasLoading = appState.isLoading
        if ExpectedTaskIntakeLogic.shouldAdmitIdleOriginalStrategy(
            source: origin == .composerHuman ? .directComposerHuman : .queuedOrAPI,
            loading: wasLoading, plain: isPlainComposerRequest, queuedEdit: composerHoldsQueuedMessage,
            hasAttachments: !attachmentStore.attachedFiles.isEmpty || !attachmentStore.attachedImages.isEmpty,
            mode: appState.effectiveContextMode, agentMode: appState.agentMode, text: messageText) {
            return sendIdleOriginalStrategyReplan(targetSessionID: targetSessionID)
        }
        let environment = appState.environment
        let predecessor: OrdinaryStoredHistoryScope?
        let reservation: UUID?
        if wasLoading {
            predecessor = nil
            reservation = nil
        }
        else {
            do { predecessor = try captureSettledOrdinaryPredecessor(sessionID: targetSessionID) }
            catch {
                reportHeldOrdinaryPredecessor(error)
                return .busy
            }
            guard !environment.workspaceActivity.hasReservation(targetSessionID, for: environment.turnPhases),
                  let owned = environment.workspaceActivity.reserve(targetSessionID, for: environment.turnPhases)
            else { return .busy }
            reservation = owned
        }
        let text = messageText
        let includeGuide = pointGuideDraft.map { $0.includes(override: pointGuidePreferenceOverride) }
        let files = attachmentStore.attachedFiles
        let images = attachmentStore.attachedImages
        // Capture only a genuine user origin before draft clear or detached work.
        // Generated goal/spec/CEO text and the existing queue/slash paths never mint it.
        let guidance = captureGuidanceForSend(origin: origin, wasLoading: wasLoading, isPlainRequest: isPlainComposerRequest,
            predecessor: predecessor, prompt: text, files: files, images: images, sessionID: targetSessionID)
        let taskGuidance = guidance.ordinary
        let routedGuidance = guidance.routed
        let serveOrchestrator = LegacyServeOrchestratorIntake.capture(view: self, origin: origin,
            wasLoading: wasLoading, plainRequest: isPlainComposerRequest, predecessor: predecessor,
            sessionID: targetSessionID, reservation: reservation, prompt: text, files: files, images: images)
        // Capture the actual directive and original human consent before clearing or restoring drafts.
        let expectedDirective = ExpectedTaskIntakeLogic.shouldCreateExpectedTask(
            isLoading: wasLoading, mode: appState.effectiveContextMode)
            ? ExpectedTask(sessionID: targetSessionID ?? "", text: text, files: files, images: images) : nil
        let originalStrategyReplan = expectedDirective.flatMap {
            captureOriginalStrategyReplan(task: $0, origin: origin, plainRequest: isPlainComposerRequest)
        }
        if let task = expectedDirective, ExpectedTaskIntakeLogic.isOriginalStrategyRequest(
            source: origin == .composerHuman ? .directComposerHuman : .queuedOrAPI,
            plain: isPlainComposerRequest, queuedEdit: composerHoldsQueuedMessage,
            hasAttachments: !files.isEmpty || !images.isEmpty, mode: appState.effectiveContextMode,
            agentMode: appState.agentMode, text: text) {
            return admitPreparedOriginalStrategyReplan(task: task, captured: originalStrategyReplan)
        }
        if wasLoading {
            pointGuidePreferenceOverride = nil
            messageText = ""
            clearDraft()
            attachmentStore.clear()
            restoreStashedDraftIfNeeded()
            if let task = expectedDirective {
                // Orchestrator mode: assess the original captured directive instead of a blind queue entry.
                appState.environment.expectedTasks.add(task)
                assessExpectedTask(task)
                return .accepted
            }
            messageQueue.enqueue(
                text: text,
                files: files,
                images: images,
                type: MessageType(from: appState.agentMode),
                sessionID: messageStore.currentSessionID ?? appState.selectedSession?.id
            )
            return .accepted
        }
        
        // Capture the target chat now: the task may start after the user has
        // already switched to another chat.
        guard let reservation else { return .busy }
        let payload = ComposerDraftSnapshot(text: text, files: files, images: images)
        guard let launch = ComposerLaunchReceipt(panel: self, sessionID: targetSessionID,
            predecessor: predecessor, token: reservation, input: payload, originalDraft: originalDraft,
            originalHumanEdit: origin.isHumanAuthored && isPlainComposerRequest && !wasLoading
                && TaskGuidanceProfileSelection.requestsProjectEdit(text)) else {
            environment.workspaceActivity.release(targetSessionID, token: reservation)
            messageText = originalDraft.text
            appState.shellActionNotice = L.t("The original chat or model changed. The draft was not sent.")
            appState.shellActionNoticeTone = .warning
            return .refused
        }
        pendingComposerLaunch = launch
        // Keep the originating saved draft durable while the actor handoff is pending.
        if let targetSessionID, !composerHoldsQueuedMessage,
           WorkspaceSceneSelectionScope.sameBytes(targetSessionID, draftComposerSessionID),
           environment.drafts.hasExplicitDatabaseOwner(appState.databaseBridge.db) {
            environment.drafts.save(sessionID: targetSessionID, text: originalDraft.text,
                images: originalDraft.images, files: originalDraft.files)
        }
        // Run the whole turn off the main actor so the UI never freezes while
        // the model/tools work (user directive 2026-10-30: интерфейс не
        // блокируется при отправке). UI updates inside hop back to main via
        // `MainActor.run`/`messageStore`.
        let handoff = ComposerTurnHandoff(text: text, files: files, images: images,
                                          sessionID: targetSessionID, includeGuide: includeGuide,
                                          taskGuidance: taskGuidance)
        currentTask = Task.detached(priority: .userInitiated) {
            await handoff.deliver { captured in
                await RoutedComposerGuidanceSlot.$current.withValue(routedGuidance) {
                    await sendDirectly(text: captured.text, files: captured.files, images: captured.images,
                                       sessionID: captured.sessionID, includeGuide: captured.includeGuide,
                                       capturedPredecessor: predecessor, predecessorWasCaptured: true,
                                       composerGuidance: captured.taskGuidance, serveOrchestrator: serveOrchestrator, composerLaunch: launch)
                }
            }
            await environment.workspaceActivity.release(targetSessionID, token: reservation)
            await MainActor.run {
                launch.finish(self)
                if launch.committed, !appState.isLoading, isSettledOrdinaryPredecessorCurrent(predecessor, sessionID: targetSessionID) {
                    messageQueue.processNext()
                }
            }
        }
        return .accepted
    }

    /// Move a queued message back into the composer. The draft that was already
    /// in the composer is stashed and restored after the edited message is sent.
    @MainActor
    /// - Input: `queued` — QueuedMessage
    /// - Output: нет
    /// - What: Move a queued message back into the composer. The draft that was already in the composer is stashed and restored after the edited message is sent.
    /// - Dependencies: `QueuedMessage`, `ComposerDraftSnapshot`, `MessageType`
    package func editQueuedMessage(_ queued: QueuedMessage) {
        guard messageQueue.removeSettlingDirective(id: queued.id,
            store: appState.environment.expectedTasks, status: .cancelled) != nil else { return }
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
        guard let target = queued.savedChatID,
              let session = appState.sessions.first(where: { $0.id.utf8.elementsEqual(target.utf8) }) else {
            appState.shellActionNotice = OrdinaryHistoryFailureCopy.queuedOwnerUnavailable(appState.appLanguage)
            appState.shellActionNoticeTone = .warning
            return
        }
        guard SubagentChatAccessLogic.canCompose(session) else {
            appState.shellActionNotice = L.t(AppLocalizationKey.locSubagentChatReadOnly)
            return
        }
        guard let shouldInterrupt = forceQueuedInterruptionAdmission(target: target) else {
            appState.shellActionNotice = OrdinaryHistoryFailureCopy.queuedOwnerUnavailable(appState.appLanguage)
            appState.shellActionNoticeTone = .warning
            return
        }
        let predecessor: OrdinaryStoredHistoryScope?
        do { predecessor = try captureSettledOrdinaryPredecessor(sessionID: target) }
        catch {
            reportHeldOrdinaryPredecessor(error)
            // Preserve the exact held force item. If the old action is live,
            // request Stop but never replace its capture or show a duplicate.
            var pending = messageQueue.pendingMessages
            guard let index = pending.firstIndex(where: { $0.id == queued.id }) else { return }
            let requested = pending.remove(at: index)
            pending.insert(requested, at: 0)
            messageQueue.pendingMessages = pending
            if shouldInterrupt, (error as? OrdinarySuccessorAdmission.Hold) == .settling,
               let turn = currentAssistantTurn, turn.sessionID?.utf8.elementsEqual(target.utf8) == true,
               appState.environment.turnPhases.isActive(turn),
               !appState.environment.turnPhases.isOrdinaryTerminalReserved(turn) {
                stopGeneration(cancelQueued: false)
            }
            return
        }
        // A final answer is already being committed. Keep the directive in
        // the normal queue rather than cancelling the immutable final save
        // or creating a competing successor in this same chat.
        if let turn = currentAssistantTurn,
           appState.environment.turnPhases.isOrdinaryTerminalReserved(turn) { return }
        let previousTask = shouldInterrupt ? currentTask : nil
        let activity = appState.environment.workspaceActivity
        guard let reservation = activity.reserve(target, for: appState.environment.turnPhases) else { return }
        guard let claim = messageQueue.reserveForcedProcessing(id: queued.id,
            stop: { if shouldInterrupt { stopGeneration(cancelQueued: false) } }) else {
                activity.release(target, token: reservation)
                return
            }
        currentTask = Task { @MainActor in
            var admitted: (id: String, sessionID: String?, scope: OrdinaryStoredHistoryScope?)?
            await ForcedSendOrderingLogic.run(
                showUserMessage: {
                    admitted = await appendOptimisticUserMessage(queued, target: target, predecessor: predecessor, claim: claim)
                    return admitted?.id
                },
                abortPreviousTurn: { await ForcedSendOrderingLogic.abort(previousTask) },
                send: { optimisticID in
                    guard let admitted, optimisticID == admitted.id else { return }
                    await sendDirectly(text: queued.text, files: queued.files, images: queued.images,
                        agentModeOverride: queued.type.toAgentMode, existingUserMessageID: admitted.id,
                        sessionID: admitted.sessionID, queuedSince: queued.queuedSince,
                        capturedPredecessor: admitted.scope, predecessorWasCaptured: true)
                }
            )
            activity.release(target, token: reservation)
            let advance = messageQueue.finishProcessingAfterReservationRelease(claim)
            if advance, !appState.isLoading,
               isSettledOrdinaryPredecessorCurrent(admitted?.scope ?? predecessor, sessionID: admitted?.sessionID ?? target) {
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
    package func appendOptimisticUserMessage(_ queued: QueuedMessage, target: String?,
        predecessor: OrdinaryStoredHistoryScope?, claim: MessageQueue.ProcessingClaim
    ) async -> (id: String, sessionID: String?, scope: OrdinaryStoredHistoryScope?)? {
        guard !Task.isCancelled, let savedTarget = queued.savedChatID,
              target?.utf8.elementsEqual(savedTarget.utf8) == true,
              isSettledOrdinaryPredecessorCurrent(predecessor, sessionID: savedTarget) else { return nil }
        let sessionID = await prepareSessionBeforeAppending(route: currentRoute(), title: queued.text, sessionID: savedTarget)
        guard sessionID != nil else { return nil }
        let scope: OrdinaryStoredHistoryScope?
        do {
            if let predecessor { scope = predecessor }
            else { scope = try captureSettledOrdinaryPredecessor(sessionID: sessionID) }
        } catch {
            reportHeldOrdinaryPredecessor(error)
            return nil
        }
        guard !Task.isCancelled, let scope, isSettledOrdinaryPredecessorCurrent(scope, sessionID: sessionID)
        else { return nil }
        let message = Message(
            role: .user,
            content: queued.text,
            files: queued.files.isEmpty ? nil : queued.files,
            parts: MessagePartsBuilder.displayParts(text: queued.text, images: queued.images)
        )
        guard admitCommittedQueuedHuman(message, item: queued, claim: claim, scope: scope) else { return nil }
        if messageStore.currentSessionID == nil, let sessionID {
            messageStore.currentSessionID = sessionID
        }
        if let sessionID,
           appState.selectedSession?.id == nil || appState.selectedSession?.id == sessionID,
           let preparedSession = appState.sessions.first(where: { $0.id == sessionID }) {
            appState.selectedSession = preparedSession
        }
        return (message.id, sessionID, scope)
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
