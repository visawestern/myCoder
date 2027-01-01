import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension ChatPanelView {
    /// Whether the chat currently on screen has a live turn. The composer
    /// shows Stop only for that chat; a background turn is stopped from its
    /// own row/chat, not from an unrelated composer.
    package var visibleSessionIsStreaming: Bool {
        guard let sessionID = messageStore.currentSessionID else { return false }
        return appState.streamingSessionIDs.contains(sessionID)
    }

    /// - Input: уведомление с messageId.
    /// - Output: нет.
    /// - What: находит сообщение и запускает откат+отправку, а не просто перенос текста.
    /// - Dependencies: `messageStore`, `performRollback`, `Notification`.
    package func editMessageFromNotification(_ notification: Notification) {
        guard let messageID = notification.userInfo?["messageId"] as? String,
              let message = messageStore.messages.first(where: { $0.id == messageID }) else { return }
        // Правка сообщения = откат + отправка (owner directive 2026-12-03):
        // не просто грузим текст в composer, а выполняем ту же процедуру
        // отката, что кнопка «Откатить к этому запросу» — гасим агентов,
        // откатываем файлы, урезаем чат. Затем открывается редактор.
        let sessionID = messageStore.sessionID(owningMessageID: messageID)
            ?? messageStore.currentSessionID
            ?? appState.selectedSession?.id
        guard let sessionID else { return }
        // Редактировать можно запрос пользователя: у ответа модели «откат к
        // этому запросу» бессмысленен.
        guard message.role == .user else {
            loadMessageIntoComposer(message)
            return
        }
        Task {
            await performRollback(targetMessageID: messageID, sessionID: sessionID)
            await MainActor.run {
                loadMessageIntoComposer(message)
            }
        }
    }

    /// Полноценный откат диалога к запросу пользователя: план → аудитор →
    /// безопасное исполнение (корзина+снапшоты) → урезание чата → чип.
    @MainActor
    /// - Input: `notification` — Notification
    /// - Output: нет
    /// - What: Полноценный откат диалога к запросу пользователя: план → аудитор → безопасное исполнение (корзина+снапшоты) → урезание чата → чип.
    /// - Dependencies: `Notification`
    package func handleRollbackRequest(_ notification: Notification) {
        guard let messageID = notification.userInfo?["messageId"] as? String else { return }
        let sessionID = (notification.userInfo?["chatId"] as? String)
            ?? appState.selectedSession?.id
        guard let sessionID else { return }
        Task {
            await performRollback(targetMessageID: messageID, sessionID: sessionID)
        }
    }

    /// Остановить всё, что сейчас работает в этом чате: генерацию, субагентов
    /// и фоновые команды. Откат не должен соревноваться с живым агентом,
    /// который пишет файлы прямо во время восстановления (owner directive
    /// 2026-12-03).
    @MainActor
    /// - Input: `sessionID` — String
    /// - Output: нет
    /// - What: Остановить всё, что сейчас работает в этом чате: генерацию, субагентов и фоновые команды. Откат не должен соревноваться с живым агентом, который пишет файлы прямо во время восстановления (owner directive 2026-12-03).
    /// - Dependencies: `BackgroundCommandCenter.shared`
    package func stopEverythingForRollback(sessionID: String) async {
        // Генерация этого чата: отменяем задачу, рвём SSE, гасим серверную
        // сессию. Очередь не трогаем — её сообщения уйдут после отката.
        if messageStore.currentSessionID == sessionID {
            stopGeneration(cancelQueued: false)
        }
        // Фоновые команды чата: без этого откат правит файлы из-под процесса,
        // который в них же пишет. Центр — @MainActor, поэтому идём через
        // Task на главном акторе, а не из синхронного контекста.
        let backgroundCommands = appState.environment.toolServices.backgroundCommands
        let runningTaskIDs = await backgroundCommands.activeTasks()
            .filter { $0.sessionID == nil || $0.sessionID == sessionID }
            .map(\.id)
        for id in runningTaskIDs {
            await backgroundCommands.cancel(id: id)
        }
    }

    @MainActor
    /// - Input: id сообщения и сессии.
    /// - Output: нет.
    /// - What: гасит активные процессы чата, берёт фид или срез из БД и откатывает.
    /// - Dependencies: `stopEverythingForRollback`, `messageStore`, `DatabaseBridge`.
    package func performRollback(targetMessageID: String, sessionID: String) async {
        let environment = appState.environment
        // A rollback may remove the very row the ordinary terminal save owns.
        // Refuse this rollback until the final receipt settles rather than
        // racing deletion; the currently active model has already finished.
        if let turn = environment.turnPhases.turn(for: sessionID),
           environment.turnPhases.isOrdinaryTerminalReserved(turn) {
            appState.shellActionNotice = OrdinaryHistoryFailureCopy.rollbackWait(appState.appLanguage)
            return
        }
        guard appState.canModifyWorkspaceChat(sessionID),
              let token = environment.workspaceActivity.reserve(sessionID, for: environment.turnPhases) else { return }
        defer { environment.workspaceActivity.release(sessionID, token: token) }
        // Сначала гасим всё активное в чате — иначе агент домойшет файлы
        // параллельно с восстановлением, и откат «откатывает» не то.
        await stopEverythingForRollback(sessionID: sessionID)
        // Живой фид, если чат открыт; иначе — полный срез из БД (API-откат
        // невыбранного чата). `RollbackDialogueLoader` — чистая функция с тестами.
        let messages = RollbackDialogueLoader.resolve(
            for: sessionID,
            fromStore: { messageStore.messages(in: sessionID) },
            fromDatabase: { DatabaseBridge.shared.loadMessages(sessionId: $0) }
        )
        guard !messages.isEmpty else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        // Проект отката определяется сессией, а не тем, что открыто в
        // сайдбаре: API-откат может относиться к другому чату. Для чата без
        // проекта рабочий каталог — домашний, как и при выполнении
        // инструментов (`ProjectlessWorkspaceLogic`).
        let sessionDirectory = DatabaseBridge.shared.sessionDirectory(forSessionID: sessionID)
        let projectPath = ProjectlessWorkspaceLogic.workingDirectory(
            sessionDirectory: sessionDirectory,
            workspacePath: appState.selectedWorkspace?.path,
            homeDirectory: home.path
        )

        let input = RollbackContextBuilder.build(from: messages)
        let entries = RollbackUndoLoader.load(
            sessionID: sessionID, projectPath: projectPath, homeDirectory: home)

        let context = RollbackCoordinatorContext(
            targetMessageID: targetMessageID,
            messages: input.messages,
            undoEntries: entries,
            irreversibleActions: input.irreversibleActions,
            snapshotRestoring: RollbackSnapshotRestorer(projectPath: projectPath),
            trashStoring: RollbackTrashStore(homeDirectory: home),
            undoMarking: RollbackUndoMarker(projectPath: projectPath)
        )

        let chip = await RollbackCoordinator.run(context: context, auditor: TurnSupportModels.live.rollbackAuditor)

        let deps = RollbackChatApplier.Dependencies(
            messages: messages,
            sessionID: sessionID,
            homeDirectory: home,
            removeMessage: { id in
                // Even an unloaded API chat must confirm deletion before restoring the input.
                guard self.messageStore.remove(id: id, includingUnloaded: true) else {
                    throw AppActionError.failed("Could not remove a message during rollback")
                }
            },
            appendMessage: { msg in
                self.messageStore.append(msg, to: sessionID)
            },
            restorePrompt: { text in
                self.messageText = text
            }
        )
        do {
            try RollbackChatApplier.apply(chip: chip, dependencies: deps)
        } catch {
            AppLog.reportFailure("Apply chat rollback", error: error)
        }
    }

    /// - Input: уведомление с messageId.
    /// - Output: нет.
    /// - What: находит сообщение и вызывает resendMessage.
    /// - Dependencies: `messageStore`, `resendMessage`.
    package func resendMessageFromNotification(_ notification: Notification) {
        guard let messageID = notification.userInfo?["messageId"] as? String,
              let message = messageStore.messages.first(where: { $0.id == messageID }) else { return }
        resendMessage(message)
    }

    /// - Input: уведомление с message и chatId.
    /// - Output: нет.
    /// - What: отказывает сабагент-чату, иначе отправляет сообщение из API.
    /// - Dependencies: `SubagentChatAccessLogic`, `messageStore`.
    package func handleAPISendRequest(_ notification: Notification) {
        guard (notification.object as? AppEnvironment) === appState.environment else { return }
        let claim = notification.userInfo?["dispatchClaim"] as? APISendClaim
        if let claim, !claim.take(appState) { return }
        guard appState.canModifyWorkspaceChat(notification.userInfo?["chatId"] as? String) else {
            claim?.complete(.busy, for: appState)
            return
        }
        guard let message = notification.userInfo?["message"] as? String, !message.isEmpty else {
            claim?.complete(.refused, for: appState)
            return
        }
        let chatId = notification.userInfo?["chatId"] as? String
        // A sub-agent chat is driven by its parent agent: an API message
        // addressed to it is refused, never appended to its transcript.
        if let chatId, !chatId.isEmpty,
           let target = appState.liveSession(forChatTab: chatId),
           SubagentChatAccessLogic.isReadOnly(target) {
            appState.shellActionNotice = L.t(AppLocalizationKey.locSubagentChatReadOnly)
            claim?.complete(.refused, for: appState)
            return
        }
        // Запуск цели: только на пустой очереди и никогда поверх текущего
        // хода. Пока чат занят, запоминаем ровно один запуск — задвоения нет.
        if notification.userInfo?["goalLaunch"] as? Bool == true,
           !GoalActivationLogic.canActivate(
               isLoading: appState.isLoading,
               queuedCount: messageQueue.pendingMessages.count) {
            pendingGoalLaunch = (message: message, chatID: chatId)
            claim?.complete(.accepted, for: appState)
            return
        }
        let origin: ComposerSendProvenance = notification.userInfo?["goalLaunch"] as? Bool == true
            ? .hostAutomatic : (claim?.provenance ?? .hostAutomatic)
        let destination = chatId.flatMap { $0.isEmpty ? nil : $0 } ?? messageStore.currentSessionID ?? appState.selectedSession?.id
        guard origin != .apiHuman || !automaticSendHeldByReservation(sessionID: destination) else {
            claim?.complete(.busy, for: appState)
            return
        }
        if let chatId, !chatId.isEmpty {
            messageStore.currentSessionID = chatId
        }
        let fresh = origin == .apiHuman && claim?.createdChatID != nil && claim?.createdChatID == chatId
        if fresh, let chatId, !chatId.isEmpty {
            parkQueuedEditIfLeaving(for: chatId)
            // This session was just created by this exact synchronous claim.
            // A read still in flight belongs to the previous editor.
            pendingDraftHydration = nil
            unresolvedDraftHydration = nil
            assignDraftComposer(to: chatId)
        }
        let result = sendAutomaticallyWithAdmission(message, origin: origin)
        if fresh, result == .accepted, pendingComposerLaunch?.sessionID == chatId {
            pendingComposerLaunch?.boundFreshAPIEditor = true
        }
        claim?.complete(result, for: appState)
    }

    /// Sends text that did not come from the composer (HTTP API, goal launch,
    /// spec-node prompt) without touching what the user is typing.
    ///
    /// - Input: the text to send.
    /// - Output: none.
    /// - What: stashes the composer's text and attachments, sends `text` alone
    ///   through the normal send path, then puts the user's draft back. A
    ///   queued message being edited goes back to the queue. Before, the
    ///   automatic text replaced the draft and the user's attachments were
    ///   sent along with it (audit 2026-12-11, F30).
    /// - Dependencies: `sendMessage`, `restoreStashedDraftIfNeeded`,
    ///   `stashedComposerDraft`, `messageQueue`.
    @MainActor
    package func sendAutomatically(_ text: String) { _ = sendAutomaticallyWithAdmission(text, origin: .hostAutomatic) }

    /// - Input: exact proposed destination before any UI/draft mutation.
    /// - Output: true for the settled-but-still-reserved post-Stop window.
    /// - What: preserve already loading/compiling queue behavior, but never requeue a draft for a known refused immediate send.
    /// - Dependencies: existing workspace activity, current phase owner and compiling/loading state.
    @MainActor private func automaticSendHeldByReservation(sessionID: String?) -> Bool {
        !appState.isCompilingContext && !appState.isLoading
            && appState.environment.workspaceActivity.hasReservation(sessionID, for: appState.environment.turnPhases)
    }

    /// - Input: host-generated text for the selected exact chat.
    /// - Output: real queued or immediate synchronous admission.
    /// - What: the existing queue path accepts while compiling; an immediate refusal is not sent.
    /// - Dependencies: MessageQueue automatic admission and sendAutomaticMessageNow.
    @MainActor private func sendAutomaticallyWithAdmission(_ text: String, origin: ComposerSendProvenance) -> ComposerSendAdmission {
        let target = messageStore.currentSessionID ?? appState.selectedSession?.id
        guard origin != .apiHuman || !automaticSendHeldByReservation(sessionID: target) else { return .busy }
        var result: ComposerSendAdmission = .accepted
        // P6: keep the automatic message out of the draft while another
        // turn is preparing. Replacing the draft first used to lose it.
        messageQueue.admitAutomaticSend(
            text, isCompilingContext: appState.isCompilingContext, mode: appState.agentMode,
            currentSessionID: messageStore.currentSessionID, selectedSessionID: appState.selectedSession?.id,
            sendNow: { result = sendAutomaticMessageNow($0, origin: origin) }
        )
        return result
    }

    /// - Input: automatic text already admitted to the immediate-send path.
    /// - Output: none.
    /// - What: preserves any draft and attachments around the existing send.
    /// - Dependencies: `ComposerDraftSnapshot`, `sendMessage`, `restoreStashedDraftIfNeeded`.
    @MainActor
    private func sendAutomaticMessageNow(_ text: String, origin: ComposerSendProvenance) -> ComposerSendAdmission {
        let current = ComposerDraftSnapshot(
            text: messageText,
            files: attachmentStore.attachedFiles,
            images: attachmentStore.attachedImages
        )
        if composerHoldsQueuedMessage, !current.isEmpty {
            messageQueue.enqueue(
                text: current.text,
                files: current.files,
                images: current.images,
                type: MessageType(from: appState.agentMode),
                sessionID: queuedEditSessionID
                    ?? messageStore.currentSessionID
                    ?? appState.selectedSession?.id
            )
            composerHoldsQueuedMessage = false
        } else if !current.isEmpty, stashedComposerDraft == nil {
            stashedComposerDraft = current
        }
        restoreStashedDraftAfterSend = stashedComposerDraft != nil
        let hadDraftToRestore = restoreStashedDraftAfterSend
        attachmentStore.clear()
        messageText = text
        let result = sendMessageWithAdmission(origin: origin)
        // A refusal must not leave unaccepted API text in the composer.
        // The existing saved draft or previously requeued edit stays intact.
        restoreStashedDraftIfNeeded()
        if result != .accepted, !hadDraftToRestore {
            messageText = ""
            attachmentStore.clear()
        }
        return result
    }

    /// Отправляет отложенный запуск цели, когда очередь чата опустела.
    ///
    /// - Input: нет — читает `pendingGoalLaunch`, `appState.isLoading` и
    ///   очередь сообщений.
    /// - Output: нет — при готовности отправляет стартовый промпт цели тем же
    ///   send-путём и очищает отложенный запуск.
    /// - What: цель не прерывает работу и не задваивается (директива
    ///   2026-12-05): ждёт пустой очереди, затем активируется один раз.
    /// - Dependencies: `GoalActivationLogic.canActivate`, `sendMessage`.
    package func flushPendingGoalLaunch() {
        guard let pending = pendingGoalLaunch,
              !appState.environment.isBusyInAnotherWindow(pending.chatID) else { return }
        guard GoalActivationLogic.canActivate(
            isLoading: appState.isLoading,
            queuedCount: messageQueue.pendingMessages.count) else { return }
        pendingGoalLaunch = nil
        if let chatID = pending.chatID, !chatID.isEmpty {
            messageStore.currentSessionID = chatID
        }
        sendAutomatically(pending.message)
    }

    /// Stop / roll back / repeat the model-switch compaction from outside the
    /// app (the HTTP API). The banner offers the same actions — this is the
    /// same code path, not a second implementation.
    @MainActor
    /// - Input: `notification` — Notification
    /// - Output: нет
    /// - What: Stop / roll back / repeat the model-switch compaction from outside the app (the HTTP API). The banner offers the same actions — this is the same code path, not a second implementation.
    /// - Dependencies: `Notification`
    package func handleAPICompactionControl(_ notification: Notification) {
        guard let control = notification.userInfo?["action"] as? String else { return }
        switch control {
        case "stop":
            stopModelSwitchCompaction()
        case "rollback":
            rollbackModelSwitchCompaction()
        case "retry":
            retryModelSwitchCompaction()
        case "chooseModel":
            chooseAlternativeModelFromNotice(notification)
        default:
            break
        }
    }

    /// Pick one of the offered alternatives (the banner's model menu) from
    /// outside the app. Only the models the banner offers can be chosen — the
    /// notice is the list of models that hold the context without compaction.
    @MainActor
    /// - Input: `notification` — Notification
    /// - Output: нет
    /// - What: Pick one of the offered alternatives (the banner's model menu) from outside the app. Only the models the banner offers can be chosen — the notice is the list of models that hold the context without compaction.
    /// - Dependencies: `Notification`
    package func chooseAlternativeModelFromNotice(_ notification: Notification) {
        guard let providerID = notification.userInfo?["providerID"] as? String,
              let modelID = notification.userInfo?["modelID"] as? String,
              let notice = appState.modelSwitchCompactionNotice,
              let candidate = notice.alternatives.first(where: {
                  $0.providerID == providerID && $0.id == modelID
              }) else { return }
        chooseLargerModel(candidate)
    }

    /// - Input: уведомление с approvalID и approved.
    /// - Output: нет.
    /// - What: на main actor резолвит approval в ToolApprovalCenter.
    /// - Dependencies: `ToolApprovalCenter`, `Task { @MainActor in }`.
    package func handleLocalToolApprovalResolved(_ notification: Notification) {
        guard let approvalID = notification.userInfo?["approvalID"] as? String,
              let approved = notification.userInfo?["approved"] as? Bool else { return }
        Task { @MainActor in
            let assistantID = appState.environment.approvals.assistantID(for: approvalID)
            appState.environment.approvals.resolve(id: approvalID, approved: approved)
            appState.notificationService.remove(approvalID)
            if let assistantID {
                messageStore.update(id: assistantID) { msg in
                    msg.pendingApprovals.removeAll { $0.id == approvalID }
                }
            }
            MyCoderAPIServer.appendLog(
                "⏸ local tool approval tapped: id=\(approvalID) approved=\(approved)"
            )
        }
    }

    /// - Input: уведомление с approvalID и approved.
    /// - Output: нет.
    /// - What: резолвит approval в activeApprovalBox и убирает карточку из сообщения.
    /// - Dependencies: `activeApprovalBox`, `messageStore`.
    package func handleWebToolApprovalResolved(_ notification: Notification) {
        guard let approvalID = notification.userInfo?["approvalID"] as? String,
              let approved = notification.userInfo?["approved"] as? Bool else { return }
        activeApprovalBox?.resolve(id: approvalID, approved: approved)
        // Clear the card from the assistant message: the driver resumes with
        // the verdict and the turn continues.
        if let idx = messageStore.messages.firstIndex(where: {
            $0.pendingApprovalID == approvalID
        }) {
            messageStore.update(id: messageStore.messages[idx].id) { m in
                m.pendingApprovalID = nil
                m.pendingApprovalTool = nil
                m.pendingApprovalMessage = nil
                m.pendingApprovalIsDestructive = false
            }
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: копирует транскрипт или шлёт уведомление, что копировать нечего.
    /// - Dependencies: `ChatCopyLogic.result`, `NSPasteboard`.
    package func copyEntireChat() {
        switch ChatCopyLogic.result(from: messageStore.messages) {
        case .empty:
            NotificationCenter.default.post(name: .copyEntireChatUnavailable, object: nil)
        case .copied(let transcript):
            NSPasteboard.general.clearContents()
            let didCopy = NSPasteboard.general.setString(transcript, forType: .string)
            NotificationCenter.default.post(
                name: didCopy ? .copyEntireChatCompleted : .copyEntireChatUnavailable,
                object: nil
            )
        }
    }

    /// Copy or save the chat in one of the eight export variants.
    /// Input: the variant chosen in the top-bar menu. Output: none; copy
    /// variants fill the pasteboard, save variants open a real save panel and
    /// write the file. Dependencies: `ChatExportLogic`, `ChatHTMLBook`,
    /// AppState (title + user-visible notice).
    @MainActor
    /// - Input: chosen export variant and the validated window-and-chat scope.
    /// - Output: нет
    /// - What: Copy or save the chat in one of the eight export variants. variants fill the pasteboard, save variants open a real save panel and write the file. Dependencies: `ChatExportLogic`, `ChatHTMLBook`, AppState (title + user-visible notice).
    /// - Dependencies: `ChatExportVariant`, `MessageStore.exportSnapshot`, `AppState.databaseBridge`, `ChatExportLogic.content`.
    package func exportChat(variant: ChatExportVariant, scope: ChatExportScope) {
        let databaseBridge = appState.databaseBridge
        guard messageStore.currentSessionID == scope.sessionID,
              let messages = messageStore.exportSnapshot(ownedBy: databaseBridge) else { return }
        let title = appState.selectedSession?.title ?? L.t("Chat")
        // Экспорт должен содержать полные результаты тулов и тяжёлые части
        // (reasoning, контекст): история могла грузиться слоями.
        let hydratedMessages = databaseBridge.hydrateExportSnapshot(messages, ownedBySession: scope.sessionID)
        guard let content = ChatExportLogic.content(
            for: variant,
            messages: hydratedMessages,
            title: title
        ) else {
            NotificationCenter.default.post(scope.copyOutcome(succeeded: false))
            appState.shellActionNotice = L.t("Nothing to export in this chat yet.")
            appState.shellActionNoticeTone = .warning
            return
        }
        if variant.isCopy {
            NSPasteboard.general.clearContents()
            let didCopy = NSPasteboard.general.setString(content, forType: .string)
            NotificationCenter.default.post(scope.copyOutcome(succeeded: didCopy))
            return
        }
        saveExport(content: content, variant: variant, title: title)
    }

    /// - Input: current panel and session.
    /// - Output: a row callback bound to the exact store, bridge and session, or nil.
    /// - What: requests lazy hydration only in this panel, without a process-wide message-ID event.
    /// - Dependencies: `MessagePartsHydrationAction`, `MessageStore.hydrateVisibleMessageParts`.
    @MainActor
    package var visiblePartsHydration: MessagePartsHydrationAction? {
        let store = messageStore
        let bridge = appState.databaseBridge
        guard let sessionID = store.currentSessionID else { return nil }
        let visitID = store.partsHydrationVisitID
        return MessagePartsHydrationAction(
            store: ObjectIdentifier(store), bridge: ObjectIdentifier(bridge), sessionID: sessionID, visitID: visitID,
            run: { [weak store] messageID in
                store?.hydrateVisibleMessageParts(messageID: messageID, sessionID: sessionID,
                                                  visitID: visitID, ownedBy: bridge)
            },
            readToolResult: { [weak store] messageID, receipt in
                store?.visibleToolResult(messageID: messageID, receipt: receipt,
                                         sessionID: sessionID, visitID: visitID, ownedBy: bridge)
            })
    }

    /// Write one save variant through the system save panel.
    /// Input: already-rendered content + variant + chat title. Output: none;
    /// success and failure surface through `shellActionNotice`.
    /// Dependencies: NSSavePanel, UniformTypeIdentifiers.
    @MainActor
    /// - Input: `content` — String, `variant` — ChatExportVariant, `title` — String
    /// - Output: нет
    /// - What: Write one save variant through the system save panel. success and failure surface through `shellActionNotice`.
    /// - Dependencies: `ChatExportVariant`, `NSSavePanel`, `UTType`, `ChatExportLogic.fileName`, `Save`, `SheetModalSupport.panel`
    private func saveExport(content: String, variant: ChatExportVariant, title: String) {
        let panel = NSSavePanel()
        if let extensionName = variant.fileExtension,
           let type = UTType(filenameExtension: extensionName) {
            panel.allowedContentTypes = [type]
        } else {
            panel.allowedContentTypes = [.plainText]
        }
        panel.nameFieldStringValue = ChatExportLogic.fileName(title: title, variant: variant)
        panel.canCreateDirectories = true
        panel.prompt = L.t("Save")
        Task { @MainActor in
            guard await SheetModalSupport.panel(panel) == .OK, let url = panel.url else { return }
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                appState.shellActionNotice = L.t("Saved %@", url.lastPathComponent)
                appState.shellActionNoticeTone = .success
            } catch let error {
                appState.shellActionNotice = L.t("Could not save the chat: %@", error.localizedDescription)
                appState.shellActionNoticeTone = .error
            }
        }
    
        }
    package var displayMessages: [Message] {
        MessageDisplayLogic.messagesForDisplay(messageStore.messages)
    }
    
    /// Sends a queued spec-node prompt exactly once, after the target chat has
    /// loaded and no other request is in flight.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Sends a queued spec-node prompt exactly once, after the target chat has loaded and no other request is in flight.
    /// - Dependencies: `SpecNodePromptFlushLogic.needsHistoryLoad`, `SpecNodePromptFlushLogic.shouldFlush`
    package func flushPendingSpecNodePrompt() {
        guard let pending = appState.pendingSpecNodePrompt else { return }
        if SpecNodePromptFlushLogic.needsHistoryLoad(
            pendingSessionID: pending.sessionID,
            selectedSessionID: appState.selectedSession?.id,
            loadedSessionID: messageStore.loadedSessionID,
            isLoadingMessages: messageStore.isLoadingMessages
        ) {
            loadSessionMessages(sessionID: pending.sessionID)
            return
        }
        guard SpecNodePromptFlushLogic.shouldFlush(
            pendingSessionID: pending.sessionID,
            selectedSessionID: appState.selectedSession?.id,
            currentSessionID: messageStore.currentSessionID,
            loadedSessionID: messageStore.loadedSessionID,
            isLoadingMessages: messageStore.isLoadingMessages,
            isBusy: appState.isLoading
        ) else { return }
        appState.pendingSpecNodePrompt = nil
        sendAutomatically(pending.text)
    }
}
