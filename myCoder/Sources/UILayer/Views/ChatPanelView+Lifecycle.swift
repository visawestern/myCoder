import SwiftUI
import MyCoderStorage

/// Жизненный цикл панели чата: выбор и загрузка сессии, профиль прогрева
/// markdown и подписки при появлении. Вынесено из ChatPanelView+Scroll.swift:
/// к прокрутке эти обработчики не относятся.
extension ChatPanelView {
    /// - Input: id выбранной сессии или nil.
    /// - Output: нет; панель показывает выбранный чат (из памяти или из базы) или
    ///   отсоединена, маршрутизация и прогрев настроены под него.
    /// - What: без выбора ленты не очищаются — фоновый ответ продолжает писать в свою.
    /// - Dependencies: `messageStore.detach`, `parkQueuedEditIfLeaving`, `reloadModelRouting`,
    ///   `prepareMarkdownPrewarmProfile`, `SessionReloadLogic`, `loadSessionMessages`,
    ///   `appState.showPanelForChatIfPooled`.
    package func handleSelectedSessionChange(_ newSessionID: String?) {
        passiveStructuralUIServices?.visibleProseOpeningTiming.cancelIfSelectionChanged(
            sceneID: passiveScrollSceneID, panel: workspacePanelVisibility)
        passiveStructuralRuntime.returningTail = nil
        messageStore.cancelOpeningHistory()
        guard let sessionID = newSessionID else {
            // Detach, do not clear: a model turn started in another chat keeps
            // streaming into its own feed and must survive "no chat selected".
            messageStore.detach()
            parkQueuedEditIfLeaving(for: nil)
            messageText = ""
            attachmentStore.clear()
            stashedComposerDraft = nil
            restoreStashedDraftAfterSend = false
            composerHoldsQueuedMessage = false
            // M1: no chat selected → the composer shows the project default
            // routing and an empty journal, not the previous chat's state.
            reloadModelRouting()
            return
        }
        // M1: routing configuration and executed-route journal are per chat.
        reloadModelRouting()
        prepareMarkdownPrewarmProfile()
        // The API selected this freshly created, empty feed synchronously.
        // Opening it again would detach it and invalidate the pending send.
        let freshAPILaunch = pendingComposerLaunch?.boundFreshAPIEditor == true
            && pendingComposerLaunch?.sessionID == sessionID && messageStore.currentSessionID == sessionID
        if freshAPILaunch {
            chatRowFrames = [:]
            currentUserMessageID = nil
            appState.environment.expectedTasks.load(sessionID: sessionID)
            appState.scheduleGitRefresh(sessionID: sessionID)
        } else if SessionReloadLogic.shouldReloadMessages(
            hasCachedMessages: messageStore.hasLoadedMessages(sessionID: sessionID)
        ) {
            loadSessionMessages(sessionID: sessionID)
        } else {
            // The chat is already in memory: show it immediately. Re-reading it
            // from the database would replace chunks of a turn that is still
            // streaming into this chat.
            let previousVisitID = messageStore.partsHydrationVisitID
            messageStore.currentSessionID = sessionID
            if messageStore.partsHydrationVisitID != previousVisitID, !appState.serverConnected,
               messageStore.dbBridge === appState.databaseBridge {
                passiveStructuralRuntime.returningTail = messageStore.readReturningTail(sessionID: sessionID)
            }
        }
        // User directive 2026-09-09: moving to another chat/project surfaces
        // THAT chat's pooled webview ("another tab of the same site") when one
        // exists; otherwise the panel keeps showing whatever it showed.
        let projectID = appState.selectedWorkspace?.id
            ?? appState.selectedWorkspace?.path ?? "global"
        appState.showPanelForChatIfPooled(projectID: projectID, chatID: sessionID)
        if messageStore.loadingSessionID == nil {
            resumeExpectedTasksForCurrentOwner(sessionID: sessionID)
        }
    }

    /// Prewarming only pays off when it uses exactly the render profile of the
    /// visible rows (scaled font, theme, code settings). A fixed 14 pt / stale
    /// theme produced entries the renderer never asked for, so it looked like
    /// a cache but every row still rebuilt.
    /// - Input: нет.
    /// - Output: нет; профиль прогрева markdown в хранилище совпадает с профилем строк.
    /// - What: шрифт, тема и настройки кода берутся те же, что у видимых строк.
    /// - Dependencies: `WorkspaceRenderedRowsPresentation`, `InterfaceTypography.scaled`, `CodeDisplaySettings`, `appState.settings`.
    package func prepareMarkdownPrewarmProfile() {
        WorkspaceRenderedRowsPresentation.bindPrewarm(
            messageStore, scene: workspaceRenderedRows, fallback: appState.environment.renderedRows
        )
        messageStore.markdownPrewarmProjectRoot = appState.toolWorkingDirectory
        messageStore.markdownPrewarmFontSize = InterfaceTypography.scaled(
            14,
            scale: appState.settings.zoom.fontScale
        )
        messageStore.markdownPrewarmTextColor = Color.mimo.textPrimary
        messageStore.markdownPrewarmCodeSettings = CodeDisplaySettings(settings: appState.settings)
        messageStore.markdownPrewarmIsLightInterface = Color.mimo.isLightTheme
    }

    /// - Input: id загруженной сессии или nil.
    /// - Output: нет; карточки подтверждений возвращены, отложенный промпт узла спеки
    ///   отправлен.
    /// - What: вызывается после загрузки истории чата.
    /// - Dependencies: `reattachPendingApprovals`, `flushPendingSpecNodePrompt`.
    package func handleLoadedSessionChange(_ sessionID: String?) {
        if let sessionID {
            reattachPendingApprovals(sessionID: sessionID)
        }
        flushPendingSpecNodePrompt()
    }

    /// - Input: нет.
    /// - Output: нет; подключены вставка, обработчики очереди сообщений и заметок
    ///   диспетчера задач, загружен выбранный чат.
    /// - What: обработчик очереди отказывает в чужом чате субагента и ставит
    ///   отправку в `currentTask`, чтобы Стоп отменял и её.
    /// - Dependencies: `ChatPasteCoordinator`, `messageQueue`, `ExpectedTaskDispatcher`,
    ///   `ExpectedTaskStore`, `sendDirectly`, `loadSessionMessages`,
    ///   `reloadModelRouting`, `syncBackgroundActivity`.
    package func handleViewAppear() {
        messageQueue.setOnDiscard { queued in
            appState.environment.expectedTasks.settleQueuedDirective(queued, as: .cancelled)
        }
        messageQueue.setOnProcess(mayProcess: { queued in
            // This path only admits originally owned saved chats. An unsaved
            // queued draft is not authority to send into the current selection.
            guard let target = queued.savedChatID else { return false }
            let activity = appState.environment.workspaceActivity
            return !activity.hasReservation(target, for: appState.environment.turnPhases)
                && admitSettledOrdinaryPredecessor(sessionID: target, report: false)
        }, waitsForAdmission: true) { queued in
            guard let claim = messageQueue.processingClaim(for: queued.id) else { return }
            guard let targetID = queued.savedChatID,
                  let target = appState.sessions.first(where: { $0.id.utf8.elementsEqual(targetID.utf8) }) else {
                messageQueue.finishProcessing(claim)
                return
            }
            guard SubagentChatAccessLogic.canCompose(target) else {
                appState.shellActionNotice = L.t(AppLocalizationKey.locSubagentChatReadOnly)
                messageQueue.finishProcessing(claim)
                return
            }
            let predecessor: OrdinaryStoredHistoryScope?
            do { predecessor = try captureSettledOrdinaryPredecessor(sessionID: targetID) }
            catch {
                messageQueue.finishProcessing(claim)
                return
            }
            let activity = appState.environment.workspaceActivity
            guard let reservation = activity.reserve(targetID, for: appState.environment.turnPhases) else {
                messageQueue.finishProcessing(claim)
                return
            }
            // Synchronous shared reservation closes the gap before this Task
            // starts. A composer cannot reserve and clear the same chat draft.
            // Reserve one queue item across the async send. Its original ID,
            // task, and queuedSince remain intact until actual admission.
            self.currentTask = Task {
                await self.sendDirectly(text: queued.text, files: queued.files, images: queued.images,
                    agentModeOverride: queued.type.toAgentMode, sessionID: targetID,
                    queuedSince: queued.queuedSince, queuedAdmission: { message, scope in
                        admitCommittedQueuedHuman(message, item: queued, claim: claim, scope: scope)
                    }, capturedPredecessor: predecessor, predecessorWasCaptured: true)
                activity.release(targetID, token: reservation)
                if messageQueue.finishProcessingAfterReservationRelease(claim), !appState.isLoading,
                   isSettledOrdinaryPredecessorCurrent(predecessor, sessionID: targetID) {
                    messageQueue.processNext()
                }
            }
        }
        // Notes about dispatched parallel tasks are ordinary persisted
        // messages: the user sees them immediately and the model gets them on
        // its next call (the in-flight turn's context is never mutated).
        let store = messageStore
        let history = WindowChatHistory(database: appState.databaseBridge)
        appState.environment.expectedTaskDispatcher.noteSink = { sessionID, text in
            let message = Message(role: .assistant, content: text,
                                  agentName: "orchestrator", isFinished: true)
            history.saveNote(message, sessionID: sessionID)
            if store.currentSessionID == sessionID {
                store.append(message, to: sessionID)
            }
        }
        appState.environment.expectedTaskDispatcher.evidenceSink = { sessionID, message in
            history.saveNote(message, sessionID: sessionID)
            if store.currentSessionID == sessionID {
                store.append(message, to: sessionID)
            }
        }
        // Orchestrator intake limits come from Settings; applied when idle.
        appState.environment.expectedTaskDispatcher.applyLimits(ExpectedTaskLimits.resolved(
            maxParallel: appState.settings.expectedTaskMaxParallel,
            maxPerChat: appState.settings.expectedTaskMaxPerChat,
            verifyRequired: appState.settings.expectedTaskVerifyRequired
        ))
        if let sessionID = appState.selectedSession?.id {
            previousSessionID = sessionID
            prepareMarkdownPrewarmProfile()
            loadSessionMessages(sessionID: sessionID)
        }
        // M1: the panel can appear with a chat already selected (launch,
        // window reopen) — load that chat's routing config and journal.
        reloadModelRouting()
        // The model that is selected when the panel appears is the baseline
        // for the next switch: the notice names the model the chat came from.
        lastSelectedModel = appState.effectiveSelectedModel()
        flushPendingSpecNodePrompt()
    }
}
