import SwiftUI
import AppKit

extension ChatPanelView {
    /// - Input: нет.
    /// - Output: нет.
    /// - What: останавливает генерацию, отменяя и очередь.
    /// - Dependencies: `stopGeneration(cancelQueued:)`.
    package func stopGeneration() {
        stopGeneration(cancelQueued: true)
    }

    /// - Input: `cancelQueued` — отменять ли очередь.
    /// - Output: нет.
    /// - What: отменяет волну цели и текущий ход его сессии, чистит индикаторы.
    /// - Dependencies: `OrchestratorGoalDispatcher`, `messageStore`, `appState`.
    package func stopGeneration(cancelQueued: Bool) {
        if let visible = messageStore.currentSessionID ?? appState.selectedSession?.id,
           appState.environment.headlessTurns.stop(visible) { return }
        // A message ID can occur in multiple chats. Only the captured attempt
        // may stop its row, clear approvals or end a phase.
        let phases = appState.environment.turnPhases
        let turn = currentAssistantTurn.flatMap { phases.isActive($0) ? $0 : nil }
        if let turn, phases.isOrdinaryTerminalReserved(turn) {
            // The provider has already finished. Do not cancel the exact
            // pending storage receipt or overwrite its answer with Stop.
            // The explicit Stop still cancels other queued/background work.
            if cancelQueued {
                messageQueue.cancelAll()
                messageQueue.resume()
                if let sessionID = turn.sessionID {
                    let tasks = appState.environment.toolServices.backgroundCommands
                    Task { await tasks.terminateRunningTasks(sessionID: sessionID) }
                }
            }
            return
        }
        if currentAssistantMessageID != nil && turn == nil { return }
        let turnSessionID = turn == nil ? (messageStore.currentSessionID ?? appState.selectedSession?.id) : turn?.sessionID
        let serveStop = turn.flatMap { phases.takeLegacyServeStop(for: $0) }
        appState.environment.goalDispatcher.cancel()
        currentTask?.cancel()
        currentTask = nil
        // A direct-model turn may be suspended on queued approvals. Deny
        // only this chat's queue; approvals in other chats keep waiting.
        if let sessionID = turnSessionID {
            let pendingIDs = appState.environment.approvals.pendingApprovals(in: sessionID).map(\.id)
            appState.environment.approvals.cancelPending(in: sessionID)
            for id in pendingIDs {
                appState.notificationService.remove(id)
            }
            if appState.pendingQuestionRequest?.sessionID == sessionID {
                appState.pendingQuestionRequest = nil
            }
        }
        sseClient.disconnect()
        if cancelQueued {
            messageQueue.cancelAll()
            messageQueue.resume()
        }

        if let turn {
            guard phases.isActive(turn), currentAssistantTurn == turn else { return }
            messageStore.stopAssistantReply(
                for: turn, phases: phases, streamingText: streamingText,
                placeholder: L.t(AppLocalizationKey.locGenerationStopped),
                finish: { appState.endGeneration($0, phase: .cancelled) })
            guard phases.turn(for: turnSessionID) == turn, currentAssistantTurn == turn else { return }
        }
        if let serveStop {
            // Best effort on the admitted original Serve client; local Stop has
            // already committed. Direct, ACP, unadmitted and stale routes never abort MiMo.
            Task { _ = try? await phases.dispatchLegacyServeStop(serveStop) }
        }
        appState.isLoading = false
        clearProviderRetry(sessionID: turnSessionID)
        currentAssistantTurn = nil
        currentAssistantMessageID = nil
        streamingText = ""
        appState.notificationService.generationStopped()
        appState.scheduleGitRefresh(sessionID: turnSessionID)
        // Явная остановка (кнопка Stop, не force-send новой директивой):
        // процессы сессии убиваются, а не уходят в фон (owner 2026-12-12).
        if cancelQueued, let sessionID = turnSessionID {
            let backgroundCommands = appState.environment.toolServices.backgroundCommands
            Task { await backgroundCommands.terminateRunningTasks(sessionID: sessionID) }
        }
        // Отложенные директивы переоцениваются и на остановке: ход завершён,
        // чат свободен — иначе они висят в очереди до следующего хода
        // (owner 2026-12-11: «запусти файл в браузере» не исполнилась).
        reevaluateDeferredExpectedTasks()
    }
    
    /// The user message the navigator should mark as current: resolved from
    /// the persistent row frames against the visible viewport band.
    ///
    /// Input: an optional scroll snapshot (nil = read the bridge).
    /// Output: updates `currentUserMessageID` only when it changes.
    /// Dependencies: `chatRowFrames`, `messageStore.navigatorIndex`.
    /// - Input: `snapshot` — ChatScrollBridge.Snapshot?
    /// - Output: нет
    /// - What: The user message the navigator should mark as current: resolved from the persistent row frames against the visible viewport band.
    /// - Dependencies: `ChatScrollBridge`, `Snapshot`, `chatScrollBridge`, `CGRect`, `UserMessageIndexLogic.entries`, `ChatNavigatorLayoutLogic.resolvedCurrentUserMessageID`
    package func updateCurrentVisibleUserMessage(snapshot: ChatScrollBridge.Snapshot? = nil) {
        // Идёт переход навигатора: строки по пути к цели не должны мигать
        // активными (C9). Цель уже назначена активной в момент клика.
        guard !scrollTracking.isCurrentMessageFrozen() else { return }
        let current = snapshot ?? chatScrollBridge.currentSnapshot()
        guard current.viewportHeight > 0 else { return }
        // Кадры строк — в content-пространстве, поэтому видимая область —
        // это просто [offsetY, offsetY + viewportHeight].
        let visible = CGRect(x: 0, y: current.offsetY, width: 1, height: current.viewportHeight)
        // The navigator reads only user rows; the display projection only
        // alters assistant rows. Do not fold/parse every assistant response
        // on a layout tick while the deferred navigator index is still empty.
        let entries = messageStore.navigatorIndex.isEmpty
            ? UserMessageIndexLogic.entries(fromMessages: messageStore.messages)
            : messageStore.navigatorIndex
        let resolved = ChatNavigatorLayoutLogic.resolvedCurrentUserMessageID(
            visibleRect: visible,
            frames: chatRowFrames,
            entries: entries,
            isAtBottom: current.isAtBottom
        )
        // Обновляем только при смене сообщения: иначе скролл перестраивал бы
        // навигатор и весь чат на каждом кадре.
        if currentUserMessageID != resolved {
            currentUserMessageID = resolved
        }
    }

    // MARK: - Navigator jump (whole-session list)

    /// Jump to a message chosen in the navigator.
    ///
    /// The feed is a window (W1, owner 2026-12-12). A loaded row is a plain
    /// scrollTo; an older one is paged in first (big local pages, then the
    /// server for server-only history). No animation: animating a long jump
    /// forces SwiftUI to lay out every intermediate row.
    ///
    /// - Parameters:
    ///   - messageID: target message id.
    ///   - proxy: chat scroll proxy.
    /// - Input: `messageID` — String, `proxy` — ScrollViewProxy
    /// - Output: нет
    /// - What: Jump to a message chosen in the navigator.
    /// - Dependencies: `ScrollViewProxy`
    package func jumpToNavigatorMessage(_ messageID: String, proxy: ScrollViewProxy) {
        // S11: клик в навигаторе — уход от низа СРАЗУ, ещё до подгрузки
        // страниц: иначе чанки стрима тянули ленту вниз, пока цель грузится.
        cancelReadingNavigationForLocalInput()
        releaseTailFollow()
        notePassiveStructuralInteraction(lazyNavigationTargetID: messageID)
        if let inline = captureMountedInlineReadingTarget(messageID) {
            inlineHistory.interrupt()
            revealNavigatorMessage(messageID, proxy: proxy, inlineTarget: inline)
            return
        }
        if requestStructuralNavigation(targetID: messageID, intent: .navigator, proxy: proxy) { return }
        guard let jump = scrollTracking.beginReadingJump(context: readingJumpContext) else { return }
        if messageStore.messages.contains(where: { $0.id.utf8.elementsEqual(messageID.utf8) }) {
            revealNavigatorMessage(messageID, proxy: proxy, readingJump: jump)
            return
        }
        guard let sessionID = messageStore.currentSessionID else { return }
        Task { @MainActor in
            guard stillOwnsReadingJump(jump) else { return }
            _ = await seekMessage(messageID, sessionID: sessionID, mayApply: { stillOwnsReadingJump(jump) })
            guard stillOwnsReadingJump(jump),
                  messageStore.currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true,
                  messageStore.messages.contains(where: { $0.id.utf8.elementsEqual(messageID.utf8) }) else { return }
            revealNavigatorMessage(messageID, proxy: proxy, readingJump: jump)
        }
    }

    /// Scroll to one message without animation and mark it active immediately.
    ///
    /// - Parameters:
    ///   - messageID: target id.
    ///   - proxy: chat scroll proxy.
    /// - Input: `messageID` — String, `proxy` — ScrollViewProxy
    /// - Output: нет
    /// - What: Scroll to one message without animation and mark it active immediately.
    /// - Dependencies: `ScrollViewProxy`, `DispatchQueue.main`, `chatScrollBridge`, `ChatNavigatorLayoutLogic.isFrameVisible`
    package func revealNavigatorMessage(_ messageID: String, proxy: ScrollViewProxy,
                                         presentationTicket: PassiveStructuralPanelRuntime.NavigationAuthority? = nil,
                                         readingJump: ChatScrollTracking.ReadingJump? = nil,
                                         inlineTarget: OrdinaryInlineReadingTarget? = nil) {
        guard structuralNavigationStillPublished(presentationTicket),
              inlineTarget.map({ readingTargetIsCurrent(messageID, inline: $0) }) != false,
              let sessionID = messageStore.currentSessionID,
              let jump = readingJump ?? scrollTracking.beginReadingJump(context: readingJumpContext),
              stillOwnsReadingJump(jump) else { return }
        currentUserMessageID = messageID
        // Переход — уход от низа: без этого следующий чанк стрима вернул
        // бы читателя вниз (C9). Активное сообщение заморожено на время
        // переходов и повторов ниже.
        releaseTailFollow(invalidatingReadingJump: false)
        scrollTracking.currentMessageFrozenUntil = Date().addingTimeInterval(0.6)
        let attempt = {
            guard stillOwnsReadingJump(jump), structuralNavigationStillPublished(presentationTicket),
                  messageStore.currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true,
                  readingTargetIsCurrent(messageID, inline: inlineTarget) else { return }
            proxy.scrollTo(messageID, anchor: .top)
        }
        DispatchQueue.main.async { attempt() }
        // Далёкая строка LazyVStack может не материализоваться с первого
        // scrollTo: повторяем переход, только пока цель вне видимой области
        // и только в той же сессии. Цель видна — больше ничего не дёргаем,
        // поэтому поздний повтор никогда не тащит читателя обратно.
        for delay in [0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard stillOwnsReadingJump(jump) else { return }
                let snapshot = chatScrollBridge.currentSnapshot()
                guard !ChatNavigatorLayoutLogic.isFrameVisible(
                    chatRowFrames[messageID],
                    offsetY: snapshot.offsetY,
                    viewportHeight: snapshot.viewportHeight
                ) else { return }
                attempt()
            }
        }
    }

    /// - Input: `message`.
    /// - Output: нет.
    /// - What: переносит текст, картинки и файлы сообщения в композер.
    /// - Dependencies: `MessageEditLogic.draft`, `messageText`, `attachmentStore`.
    package func loadMessageIntoComposer(_ message: Message) {
        let draft = MessageEditLogic.draft(from: message)
        messageText = draft.text
        attachmentStore.replaceImages(draft.images)
        attachmentStore.replaceFiles(draft.files)
    }

    @MainActor
    /// - Input: строка повтора из видимого чата.
    /// - Output: нет.
    /// - What: откладывает повтор только для исходного посещения, не выбирая чат заново.
    /// - Dependencies: `MessageEditLogic`, `MessageSendValidation`, `visibleResendStillMatches`.
    package func resendMessage(_ message: Message) {
        guard let sessionID = messageStore.currentSessionID, !sessionID.isEmpty,
              let session = appState.selectedSession, session.id == sessionID,
              SubagentChatAccessLogic.canCompose(session),
              MessageEditLogic.canResend(message) else { return }
        let draft = MessageEditLogic.draft(from: message)
        guard visibleResendStillMatches(message, draft: draft), MessageSendValidation.canSend(
            text: draft.text,
            images: draft.images,
            files: draft.files
        ) else { return }

        if appState.isLoading {
            messageQueue.enqueue(
                text: draft.text,
                files: draft.files,
                images: draft.images,
                type: MessageType(from: appState.agentMode),
                sessionID: sessionID
            )
            return
        }

        let visitID = messageStore.partsHydrationVisitID
        let selectionEpoch = appState.sessionRecords.selectionEpoch
        let workspaceGeneration = appState.tabs.workspaceSelectionGeneration
        // The scheduled action may not take a destination or payload from
        // a later chat visit. This is a UI admission check, not a DB lease.
        currentTask = Task { @MainActor in
            guard !Task.isCancelled, messageStore.currentSessionID == sessionID,
                  messageStore.partsHydrationVisitID == visitID,
                  appState.sessionRecords.selectionEpoch == selectionEpoch,
                  appState.tabs.workspaceSelectionGeneration == workspaceGeneration,
                  let selected = appState.selectedSession, selected.id == sessionID,
                  selected.directory == session.directory, SubagentChatAccessLogic.canCompose(selected),
                  visibleResendStillMatches(message, draft: draft) else { return }
            await sendDirectly(text: draft.text, files: draft.files, images: draft.images, sessionID: sessionID)
        }
    }

    @MainActor
    /// - Input: исходная строка и её точные данные для отправки.
    /// - Output: true только для единственной такой строки в ленте окна-владельца.
    /// - What: сверяет данные для отправки, а не служебные изменения отображения.
    /// - Dependencies: `MessageStore.exportSnapshot`, `MessageEditLogic.draft`.
    private func visibleResendStillMatches(_ message: Message, draft: MessageEditLogic.Draft) -> Bool {
        guard let visible = messageStore.exportSnapshot(ownedBy: appState.databaseBridge) else { return false }
        let matches = visible.filter { $0.id == message.id }
        guard matches.count == 1, let current = matches.first, current.role == message.role,
              current.timestamp == message.timestamp, !current.isStreaming else { return false }
        let payload = MessageEditLogic.draft(from: current)
        return payload.text == draft.text
            && payload.files.elementsEqual(draft.files, by: { lhs, rhs in
                lhs.name == rhs.name && lhs.type == rhs.type && lhs.path == rhs.path
            })
            && payload.images.elementsEqual(draft.images, by: { lhs, rhs in
                lhs.mimeType == rhs.mimeType && lhs.base64 == rhs.base64
            })
    }
}
