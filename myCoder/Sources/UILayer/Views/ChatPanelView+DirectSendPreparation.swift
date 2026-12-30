import SwiftUI
import AppKit
import MyCoderStorage
import MyCoderServices

/// Everything the send coordinator needs after validation, session selection
/// and the optimistic user bubble. A nil result means the send was rejected
/// and already reported to the user.
package struct DirectSendPreparationResult {
    package var assistantID: String
    package var selectedID: String?
    package var messageID: String
    package var agentMode: AgentMode
    package var sendOptions: MessageSendOptions
    package var localProviders: [LocalProviderConfig]
    package let capturedRoute: CapturedDirectRoute
    package var turnSessionID: String?
    package var capturedProjectRoot: String
    package var capturedToolRoot: String
    package var capturedModelID: String
    package var capturedParameters: ModelCallParameters
    package var priorTurnsForContext: [ChatHistoryBuilder.Turn]
    package var earlyPreparedSessionID: String?
    package var sendSessionID: String?
    package var appendedUserMessageID: String?
    package var earlySendInfo: MessageSendInfo
    package var collectionMode: ContextMode = .normal
    package var projectContinuationHandoff: ProjectContinuationHandoff? = nil
    package var capturedRoutingMode: ModelRoutingMode = .single
    package var capturedRoutedWriterAuthorization: CapturedRoutedWriterAuthorization?
    /// Exact directory captured for the selected ordinary direct chat (not today's workspace).
    package var ordinaryHistoryDirectory: String?
    package var ordinaryPredecessorScope: OrdinaryStoredHistoryScope?
    package var collectionRecordingOwner: ContextCollectionRecordingOwner? = nil
    /// Provisional saved composer proof. Not an active prompt/route/phase grant.
    package var composerGuidance: ComposerTaskGuidanceCapture.Prepared? = nil
    /// Файлы, приложенные в прошлых сообщениях чата: перечитываются с диска
    /// каждый ход (модель видит текущую версию, а не снимок в истории).
    package var priorAttachedFiles: [FileInfo] = []
    /// Пути из прошлых вызовов инструментов (читал/правил), самые свежие
    /// первыми: кандидаты точечного контекста на «продолжай».
    package var focusFiles: [String] = []

    package init(assistantID: String, selectedID: String? = nil, messageID: String, agentMode: AgentMode, sendOptions: MessageSendOptions, localProviders: [LocalProviderConfig], capturedRoute: CapturedDirectRoute, turnSessionID: String? = nil, capturedProjectRoot: String, capturedToolRoot: String, capturedModelID: String, capturedParameters: ModelCallParameters, priorTurnsForContext: [ChatHistoryBuilder.Turn], earlyPreparedSessionID: String? = nil, sendSessionID: String? = nil, appendedUserMessageID: String? = nil, earlySendInfo: MessageSendInfo) {
        self.assistantID = assistantID
        self.selectedID = selectedID
        self.messageID = messageID
        self.agentMode = agentMode
        self.sendOptions = sendOptions
        self.localProviders = localProviders
        self.capturedRoute = capturedRoute
        self.turnSessionID = turnSessionID
        self.capturedProjectRoot = capturedProjectRoot
        self.capturedToolRoot = capturedToolRoot
        self.capturedModelID = capturedModelID
        self.capturedParameters = capturedParameters
        self.priorTurnsForContext = priorTurnsForContext
        self.earlyPreparedSessionID = earlyPreparedSessionID
        self.sendSessionID = sendSessionID
        self.appendedUserMessageID = appendedUserMessageID
        self.earlySendInfo = earlySendInfo
    }
}

extension ChatPanelView {
    /// Validates the turn, resolves its route, creates/selects the chat and
    /// appends the optimistic user bubble. Returns nil after reporting a
    /// rejected send, so the caller never continues with a half-built turn.
    /// - Input: `text` — String, `files` — [FileInfo], `images` — [ClipboardImage], `agentModeOverride` — AgentMode?, `retryPlan` — SessionBusyRetryLogic.RetryPlan?, `existingUserMessageID` — String?, `explicitSessionID` — String?
    /// - Output: DirectSendPreparationResult?
    /// - What: Validates the turn, resolves its route, creates/selects the chat and appends the optimistic user bubble. Returns nil after reporting a rejected send, so the caller never continues with a half-built turn.
    /// - Dependencies: `FileInfo`, `ClipboardImage`, `AgentMode`, `SessionBusyRetryLogic`, `RetryPlan`, `DirectSendPreparationResult`
    package func prepareDirectSendTurn(
        text: String,
        files: [FileInfo],
        images: [ClipboardImage],
        agentModeOverride: AgentMode?,
        retryPlan: SessionBusyRetryLogic.RetryPlan?,
        existingUserMessageID: String?,
        explicitSessionID: String?, capturedPredecessor: OrdinaryStoredHistoryScope? = nil,
        queuedAdmission: QueuedDirectUserAdmission? = nil,
        composerGuidance: ComposerTaskGuidanceCapture? = nil
    ) async -> DirectSendPreparationResult? {
        let collectionMode = appState.effectiveContextMode
        let capturedRouting = appState.modelRoutingConfiguration
        let capturedRoutingMode = capturedRouting.mode
        let capturedProviderID = appState.selectedProviderID
        let capturedModelID = appState.effectiveSelectedModel()
        if let error = SendReadinessLogic.connectionValidationError(
            serverConnected: appState.serverConnected,
            selectedProviderID: capturedProviderID,
            customProviders: appState.customProviders,
            localProviderIDs: appState.localProviderIDs,
            serverProviderIDs: appState.serverProviders.map(\.id)
        ) {
            if queuedAdmission != nil {
                appState.shellActionNotice = error
                appState.shellActionNoticeTone = .warning
                return nil
            }
            await MainActor.run {
                self.recordRejectedSend(
                    text: text,
                    files: files,
                    images: images,
                    error: error,
                    existingUserMessageID: existingUserMessageID
                )
            }
            return nil
        }

        let assistantID = retryPlan?.assistantMessageID ?? UUID().uuidString
        let selectedID = retryPlan?.sessionID ?? appState.selectedSession?.id
        let messageID = retryPlan?.messageID ?? MessageIDGenerator.next()
        let agentMode = agentModeOverride ?? appState.agentMode
        let sendOptions = SessionSendLogic.buildSendOptions(
            agentMode: agentMode,
            selectedVariant: appState.selectedVariant.isEmpty ? nil : appState.selectedVariant,
            modelID: capturedModelID,
            selectedProviderID: capturedProviderID,
            providers: appState.serverProviders,
            customProviders: appState.customProviders,
            messageID: messageID,
            accessLevel: appState.effectiveAccessLevel,
            localProviderIDs: appState.localProviderIDs
        )
        if let error = SendReadinessLogic.sendValidationError(
            modelID: appState.selectedModel,
            providerID: sendOptions.providerID,
            effectiveModelID: capturedModelID
        ) {
            if queuedAdmission != nil {
                appState.shellActionNotice = error
                appState.shellActionNoticeTone = .warning
                return nil
            }
            await MainActor.run {
                self.recordRejectedSend(
                    text: text,
                    files: files,
                    images: images,
                    error: error,
                    existingUserMessageID: existingUserMessageID
                )
                appState.isLoading = false
            }
            return nil
        }

        let localProviders = LocalProviderLogic.load(defaults: appState.defaults)
        let route = SendRouteResolver.route(
            selectedProviderID: capturedProviderID,
            selectedModel: capturedModelID,
            serverConnected: appState.serverConnected,
            isACP: appState.isSelectedACPProvider,
            customProviders: appState.customProviders,
            localProviders: localProviders,
            serverProviderIDs: appState.serverProviders.map(\.id)
        )
        let capturedRoute = CapturedDirectRoute(providerID: capturedProviderID, route: route)
        let routedWriterRoutes = capturedRoutingMode == .perRole && capturedRouting.rolesUseTools
            && capturedRoute.primary != nil && agentMode != .plan
            ? CapturedRoutedWriterRoutes(configuration: capturedRouting,
                primary: appState.primaryModelAssignment(),
                context: appState.roleTransportContext(agentMode: agentMode)) : nil
        // A turn belongs to the chat it was started in. Every `await` below
        // can span a chat switch (background generation), so the turn must
        // capture its session now and never read the visible one again.
        let turnSessionID: String? = explicitSessionID
        let initialPredecessor = capturedPredecessor
        guard isSettledOrdinaryPredecessorCurrent(initialPredecessor, sessionID: turnSessionID) else {
            reportHeldOrdinaryPredecessor(OrdinarySuccessorAdmission.Hold.unresolved)
            return nil
        }
        // The context collection must use the project of the OPEN CHAT, not
        // the globally selected workspace (user check 2026-11-08: a myCoder
        // chat collected llama.cpp context because llama.cpp was selected).
        // The session owns its project; the workspace is only the fallback
        // for chats that do not have one yet.
        let capturedSessionDirectory = await MainActor.run { () -> String? in
            guard let turnSessionID,
                  let session = appState.sessions.first(where: { $0.id.utf8.elementsEqual(turnSessionID.utf8) }) else {
                return nil
            }
            return session.directory
        }
        let sessionProjectRoot = capturedSessionDirectory ?? ""
        let capturedProjectRoot = SessionProjectRootLogic.resolve(
            sessionDirectory: sessionProjectRoot,
            selectedWorkspacePath: appState.selectedWorkspace?.path
        )
        // C2: папка инструментов — чата хода, не видимого чата.
        let capturedToolRoot = await MainActor.run { appState.toolWorkingDirectory(forSession: turnSessionID) }
        let capturedParameters = ModelParameterResolver.parameters(for: capturedModelID, defaults: appState.defaults)
        // The context-assembly log opens with the user's own request; every
        // later action is recorded against it (user directive 2026-11-07).
        // It belongs to the chat that started the turn (C1), so it opens only
        // after the session id is known — see `sendSessionID` below.
        // A model switch into a smaller context window compacts the chat
        // before it continues: the turn waits for that compaction, otherwise
        // the history would be built from messages that are about to be
        // replaced by a summary.
        let ordinaryDirect = collectionMode == .normal && capturedRoute.primary != nil
            && capturedRoutingMode != .perRole
        // Ordinary direct history is budgeted at the actual POST from the full
        // ledger, never by the old visible-feed summary or re-reading prior files.
        guard isSettledOrdinaryPredecessorCurrent(initialPredecessor, sessionID: turnSessionID) else {
            reportHeldOrdinaryPredecessor(OrdinarySuccessorAdmission.Hold.unresolved)
            return nil
        }
        if ordinaryDirect {
            stopSupersededLegacyCompaction(sessionID: turnSessionID)
        } else {
            await awaitModelSwitchCompactionIfNeeded()
            guard isSettledOrdinaryPredecessorCurrent(initialPredecessor, sessionID: turnSessionID) else {
                reportHeldOrdinaryPredecessor(OrdinarySuccessorAdmission.Hold.unresolved)
                return nil
            }
            if collectionMode == .normal { await autoCompactIfNeeded(route: route, sessionID: turnSessionID) }
        }
        let priorWork = await MainActor.run { () -> (attached: [FileInfo], focus: [String]) in
            guard collectionMode == .normal, !ordinaryDirect else { return ([], []) }
            let msgs = messageStore.messages(in: turnSessionID)
            return (
                AttachedFilePromptLogic.priorFiles(in: msgs.filter { $0.role == .user }.map { (files: $0.files, parts: $0.parts) }),
                ChatWorkStateService.recentFiles(in: msgs, limit: ContextFocusFiles.maxFiles * 4)
            )
        }
        let normalPriorTurns = await MainActor.run { () -> [ChatHistoryBuilder.Turn] in
            guard collectionMode == .normal else { return [] }
            let msgs = messageStore.messages(in: turnSessionID)
            // C1: сводка сжатия идёт модели как реплика, а не отбрасывается.
            var history = ConversationCompactionLogic.historyForModel(msgs)
                .map(ConversationCompactionLogic.dialogueMessage)
            // Retry / force-send: the current user message may already be in
            // the store; it is not part of the PRIOR turns.
            if (retryPlan != nil || existingUserMessageID != nil), !history.isEmpty {
                history.removeLast()
            }
            return history.map {
                ChatHistoryBuilder.Turn(
                    role: roleString($0.role),
                    content: AttachedFilePromptLogic.historyContent(content: $0.content, parts: $0.parts),
                    isFinished: $0.isFinished
                )
            }
        }
        // Every message collects context, including the first one in a chat
        // with an open project (user directive 2026-11-03). The send path
        // never scans the project here: it reads the already-built index, so
        // the "hour-long scan" that forced the old first-turn skip is gone.
        // Пользователь должен немедленно видеть результат отправки: сначала
        // создаём/выбираем сессию (запись в БД + сайдбар), открываем её и
        // пишем в чат отправленное сообщение. Сборка контекста и вызов
        // модели происходят ПОТОМ (user directive 2026-10-30).
        let earlyPreparedSessionID = await prepareSessionBeforeAppending(
            route: route,
            title: text,
            sessionID: turnSessionID
        )
        let sendSessionID = earlyPreparedSessionID ?? turnSessionID
        guard sendSessionID != nil else {
            reportHeldOrdinaryPredecessor(OrdinarySuccessorAdmission.Hold.unresolved)
            return nil
        }
        let predecessorScope: OrdinaryStoredHistoryScope?
        do {
            if let initialPredecessor {
                guard isSettledOrdinaryPredecessorCurrent(initialPredecessor, sessionID: sendSessionID)
                else { throw OrdinarySuccessorAdmission.Hold.unresolved }
                predecessorScope = initialPredecessor
            } else {
                predecessorScope = try captureSettledOrdinaryPredecessor(sessionID: sendSessionID)
            }
        } catch {
            reportHeldOrdinaryPredecessor(error)
            return nil
        }
        let routedRegistry: CapturedRoutedProjectRegistryWitness? = predecessorScope.flatMap { scope in
            routedWriterRoutes?.hasExecutionWriter == true
                ? (try? appState.databaseBridge.db.captureRoutedProjectRegistry(scope)) : nil // best-effort: missing exact registry produces captured writer refusal
        }
        // The context-assembly journal belongs to the chat that started the
        // turn (C1): open it only now that the session id is known, then close
        // the request stage with the real history/project facts.
        await MainActor.run {
            appState.beginContextAssembly(
                message: text,
                projectRoot: capturedProjectRoot,
                sessionID: sendSessionID
            )
            appState.finishContextAction(
                key: ContextAssemblyLogLogic.requestKey,
                result: ContextActionText.requestResult(
                    priorTurns: normalPriorTurns.count, projectRoot: capturedProjectRoot),
                sessionID: sendSessionID
            )
        }
        let earlySendModelID = sendOptions.modelID ?? capturedModelID
        let earlySendInfo = MessageSendInfo(
            parameters: ModelParameterResolver.parameters(for: earlySendModelID, defaults: appState.defaults),
            modelID: earlySendModelID,
            providerID: sendOptions.providerID,
            variant: sendOptions.variant,
            tools: [],
            sentAt: Date()
        )
        let earlyUserID = UUID().uuidString
        let earlyUserTimestamp = Date()
        let earlyUserParts = MessagePartsBuilder.displayParts(text: text, images: images)
        var appendedUserMessageID: String?
        var collectionRecordingOwner: ContextCollectionRecordingOwner?
        var observedComposerGuidance: ComposerTaskGuidanceCapture.Prepared?
        var queueAdmissionRejected = false
        let appended = await MainActor.run { () -> Bool in
            guard !Task.isCancelled,
                  isSettledOrdinaryPredecessorCurrent(predecessorScope, sessionID: sendSessionID) else { return false }
            // Queued intake commits the exact new saved-chat human row before
            // acknowledgement. Force-send's existing row was committed by the
            // same admission path earlier; never append it again.
            let appendAction = SendUserMessageAppendLogic.action(
                hasRetryPlan: retryPlan != nil, existingUserMessageID: existingUserMessageID)
            let admittedGuidance = queuedAdmission == nil && appendAction == .appendNew
                && agentModeOverride == nil && files.isEmpty && images.isEmpty && capturedRoutingMode == .single
                ? admitComposerTaskGuidance(composerGuidance, predecessor: predecessorScope,
                    sessionID: sendSessionID, prompt: text, route: capturedRoute, modelID: capturedModelID,
                    contextMode: collectionMode, agentMode: agentMode, projectRoot: capturedProjectRoot)
                : nil
            let earlyUserMessage = Message(id: admittedGuidance?.userID ?? earlyUserID,
                role: .user, content: text, files: files.isEmpty ? nil : files,
                parts: earlyUserParts, sendInfo: earlySendInfo, timestamp: earlyUserTimestamp)
            if let queuedAdmission {
                guard appendAction == .appendNew, let predecessorScope,
                      queuedAdmission(earlyUserMessage, predecessorScope) else {
                    queueAdmissionRejected = true
                    return false
                }
                appendedUserMessageID = earlyUserMessage.id
            } else {
                // Keep the ordinary composer/retry's existing visible-feed
                // selection order; queued intake alone defers it until commit.
                if messageStore.currentSessionID == nil, let sendSessionID {
                    messageStore.currentSessionID = sendSessionID
                }
                switch appendAction {
                case .appendNew:
                    messageStore.append(earlyUserMessage, to: sendSessionID)
                    appendedUserMessageID = earlyUserMessage.id
                case .updateExisting:
                    appendedUserMessageID = existingUserMessageID
                case .skip:
                    break
                }
            }
            if messageStore.currentSessionID == nil, let sendSessionID {
                messageStore.currentSessionID = sendSessionID
            }
            if let earlyPreparedSessionID,
               let preparedSession = appState.sessions.first(where: { $0.id == earlyPreparedSessionID }),
               appState.selectedSession?.id == nil || appState.selectedSession?.id == sendSessionID {
                appState.selectedSession = preparedSession
            }
            let originalID = retryPlan.flatMap { retry in
                messageStore.messages(in: sendSessionID).last { row in
                    guard let capture = row.sendInfo?.pointRequest, let sendSessionID else { return false }
                    return capture.requestID == retry.messageID && capture.assistantID == retry.assistantMessageID
                        && capture.belongs(to: sendSessionID, projectRoot: capturedProjectRoot, userID: row.id, prompt: row.content)
                }?.id
            }
            collectionRecordingOwner = contextCollectionRecordingOwner(messageID: appendedUserMessageID ?? originalID,
                sessionID: sendSessionID, projectRoot: capturedProjectRoot)
            observedComposerGuidance = observeComposerTaskGuidance(admittedGuidance,
                predecessor: predecessorScope, appendedID: appendedUserMessageID, prompt: text)
            return true
        }
        guard appended else {
            if !queueAdmissionRejected, !Task.isCancelled { reportHeldOrdinaryPredecessor(OrdinarySuccessorAdmission.Hold.unresolved) }
            return nil
        }
        var handoff: ProjectContinuationHandoff?
        if collectionMode != .normal, retryPlan == nil, let sendSessionID, let appendedUserMessageID,
           turnSessionID?.utf8.elementsEqual(sendSessionID.utf8) == true,
           !sessionProjectRoot.isEmpty, sessionProjectRoot.utf8.elementsEqual(capturedProjectRoot.utf8) {
            // The user bubble is already persisted. Read its exact immediate
            // predecessor from SQLite, not whichever history window is displayed.
            handoff = await scopedProjectContinuationPrior(mode: collectionMode, prompt: text,
                sessionID: sendSessionID, sessionDirectory: sessionProjectRoot, currentUserID: appendedUserMessageID)
            if let handoff {
                appState.finishContextAction(key: ContextAssemblyLogLogic.requestKey,
                    result: ContextActionText.requestResult(priorTurns: handoff.turns.count,
                        projectRoot: capturedProjectRoot), sessionID: sendSessionID)
            }
        }
        var result = DirectSendPreparationResult(
            assistantID: assistantID,
            selectedID: selectedID,
            messageID: messageID,
            agentMode: agentMode,
            sendOptions: sendOptions,
            localProviders: localProviders,
            capturedRoute: capturedRoute,
            turnSessionID: turnSessionID,
            capturedProjectRoot: capturedProjectRoot,
            capturedToolRoot: capturedToolRoot,
            capturedModelID: capturedModelID,
            capturedParameters: capturedParameters,
            priorTurnsForContext: handoff?.turns ?? normalPriorTurns,
            earlyPreparedSessionID: earlyPreparedSessionID,
            sendSessionID: sendSessionID,
            appendedUserMessageID: appendedUserMessageID,
            earlySendInfo: earlySendInfo
        )
        result.collectionMode = collectionMode
        result.projectContinuationHandoff = handoff
        result.ordinaryPredecessorScope = predecessorScope
        result.capturedRoutingMode = capturedRoutingMode
        if let routedWriterRoutes, routedWriterRoutes.hasExecutionWriter {
            result.capturedRoutedWriterAuthorization = .init(registry: routedRegistry, routes: routedWriterRoutes)
        }
        result.collectionRecordingOwner = collectionRecordingOwner
        result.composerGuidance = observedComposerGuidance
        result.priorAttachedFiles = priorWork.attached
        result.focusFiles = priorWork.focus
        if ordinaryDirect, let sendSessionID {
            if turnSessionID?.utf8.elementsEqual(sendSessionID.utf8) == true,
               let capturedSessionDirectory {
                result.ordinaryHistoryDirectory = capturedSessionDirectory
            } else {
                result.ordinaryHistoryDirectory = await MainActor.run {
                    appState.sessions.first(where: { $0.id.utf8.elementsEqual(sendSessionID.utf8) })?.directory
                }
            }
        }
        return result
    }
    /// - Input: `role`.
    /// - Output: `user`, `assistant` или `system`.
    /// - What: строковое имя роли.
    /// - Dependencies: `MessageRole`.
    package func roleString(_ role: MessageRole) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }

}
