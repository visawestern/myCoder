import SwiftUI
import AppKit

extension ChatPanelView {
    /// Imports the files chosen in the file picker.
    ///
    /// Kept out of the view body on purpose: the body expression is large
    /// enough that the Swift type-checker times out ("unable to type-check
    /// this expression in reasonable time") when this closure is inlined.
    /// - Input: `result` — Result<[URL], Error>
    /// - Output: нет
    /// - What: Imports the files chosen in the file picker.
    /// - Dependencies: `FileType.from`, `FileInfo`
    package func handleImportedFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for url in urls {
            let name = url.lastPathComponent
            let ext = url.pathExtension
            let type = FileType.from(ext: ext)
            let path = url.path
            attachmentStore.appendFile(FileInfo(name: name, type: type, path: path))
        }
    }

    /// Empty-chat state with the centered composer.
    ///
    /// Kept as a separate view property so `body` stays within the Swift
    /// type-checker's budget.
    @ViewBuilder
    package var centeredInputState: some View {
        let presentation = ChatLoadingIndicatorLogic.presentation(
            isLoading: messageStore.isLoadingMessages,
            messageCount: messageStore.messages.count
        )
        EmptyChatStateView(
            messageText: $messageText,
            attachmentStore: attachmentStore,
            showFilePicker: $showFilePicker,
            messageQueue: messageQueue,
            expectedTaskStore: appState.environment.expectedTasks,
            onSend: sendMessage,
            onStop: stopGeneration,
            isLoading: visibleSessionIsStreaming,
            isLoadingChat: presentation == .centered,
            onForceSendQueued: forceSendQueued,
            onEditQueued: editQueuedMessage,
            onForceSendExpectedTask: { executeDeferredInline($0) }
        )
        // Centered-композер пустого чата живёт вне ScrollView-ветки, где
        // стоят onChange/loadDraft: без этих модификаторов черновик НОВОГО
        // чата не сохранялся и не восстанавливался вообще.
        .onAppear {
            attachmentStore.onChange = { saveDraftImmediately() }
            installComposerInputObserver()
            loadDraft(for: messageStore.currentSessionID)
        }
        .onDisappear {
            attachmentStore.onChange = nil
            removeComposerInputObserver()
        }
        .onChange(of: messageText) { _, _ in
            saveDraftImmediately()
        }
        .onChange(of: messageStore.currentSessionID) { _, newID in
            loadDraft(for: newID)
        }
    }

    /// The send path must not depend on the user opening the @ picker first.
    /// It uses the already-built index only: the baseline is built once in the
    /// background when a workspace opens, and FSEvents keep it fresh via
    /// `ProjectFileIndexEventUpdater` — the send path never scans.
    /// Должен ли оркестратор сам ответить на этот вопрос (owner directive
    /// 2026-12-06): режим оркестратора и вопрос не критичный.
    ///
    /// - Input: `pending` — запрос вопроса модели.
    /// - Output: true, если вопрос уходит оркестратору, а не пользователю.
    /// - What: effectiveMode уже учитывает наличие внутренней модели;
    ///   критичные (сброс базы/удаление всех данных) сюда не попадают.
    /// - Dependencies: `OrchestratorAutoAnswerLogic`.
    package func orchestratorShouldHandle(_ pending: PendingQuestionRequest) -> Bool {
        OrchestratorAutoAnswerLogic.shouldAutoAnswer(effectiveMode: appState.effectiveContextMode)
            && !OrchestratorAutoAnswerLogic.isCritical(pending)
    }

    /// Видима ли карточка вопроса пользователю.
    ///
    /// - Input: `pending` — запрос вопроса.
    /// - Output: false, пока оркестратор обрабатывает или уже ответил;
    ///   true для обычных режимов, критичных вопросов и провалов оркестратора.
    /// - What: провал внутренней модели возвращает вопрос человеку.
    /// - Dependencies: `OrchestratorQuestionTracker`.
    package func orchestratorQuestionCardVisible(_ pending: PendingQuestionRequest) -> Bool {
        !orchestratorShouldHandle(pending)
            || appState.environment.orchestratorQuestions.isFailed(pending.requestID)
    }

    /// Вставить заметку оркестратора сразу после тула вопроса в его сообщении.
    ///
    /// - Input: `text` — текст заметки; `sessionID` — чат вопроса.
    /// - Output: true, когда заметка вставлена внутрь сообщения ассистента.
    /// - What: ищет с конца последнее сообщение с ask_user-тулом и вставляет
    ///   `.orchestratorNote` сразу после той части; false — вызывающий
    ///   добавляет обычное системное сообщение в конец ленты (фолбэк).
    /// - Dependencies: `OrchestratorAutoAnswerLogic.noteInsertionIndex`, `messageStore.update`.
    package func insertOrchestratorNote(_ text: String, sessionID: String) -> Bool {
        let messages = messageStore.messages(in: sessionID)
        for message in messages.reversed() {
            guard let index = OrchestratorAutoAnswerLogic.noteInsertionIndex(in: message.parts) else { continue }
            let note = MessagePartContent.orchestratorNote(text)
            messageStore.update(id: message.id) { $0.parts.insert(note, at: index) }
            return true
        }
        return false
    }

    /// Заменяет текст заметки оркестратора внутри сообщения ассистента.
    ///
    /// - Input: старый и новый текст заметки, чат.
    /// - Output: true, когда заметка найдена и заменена.
    /// - What: F7 — «думает…» превращается в итог на том же месте ленты.
    /// - Dependencies: `messageStore.update`.
    @discardableResult
    package func replaceOrchestratorNote(_ old: String, with new: String, sessionID: String) -> Bool {
        for message in messageStore.messages(in: sessionID).reversed() {
            guard let index = message.parts.firstIndex(where: { part in
                if case .orchestratorNote(let text) = part { return text == old }
                return false
            }) else { continue }
            messageStore.update(id: message.id) { $0.parts[index] = .orchestratorNote(new) }
            return true
        }
        return false
    }

    /// Автоответ оркестратора на висящий вопрос (вызывается из onChange
    /// pendingQuestionRequest).
    ///
    /// - Input: нет — читает `appState.pendingQuestionRequest`.
    /// - Output: нет.
    /// - What: F7 — сразу показывает в ленте «внутренняя модель думает»
    ///   (с моделью и номером прохода, пока идут повторы и переключения),
    ///   затем на том же месте — итог со спойлером рассуждения модели. При
    ///   провале всех моделей — честная заметка, вопрос уходит пользователю.
    /// - Dependencies: `OrchestratorAutoAnswerService`, `OrchestratorNoteLogic`, `submitQuestionAnswers`.
    package func handleOrchestratorQuestion() {
        guard let pending = appState.pendingQuestionRequest,
              orchestratorShouldHandle(pending) else { return }
        let tracker = appState.environment.orchestratorQuestions
        guard !tracker.isInFlight(pending.requestID),
              !tracker.isFailed(pending.requestID) else { return }
        tracker.markInFlight(pending.requestID)
        let summary = orchestratorContextSummary(sessionID: pending.sessionID)
        let sessionID = pending.sessionID
        let note = OrchestratorNoteHandle(text: L.t(AppLocalizationKey.locOrchestratorThinking))
        if !insertOrchestratorNote(note.text, sessionID: sessionID) {
            messageStore.append(Message(role: .system, content: note.text, isStreaming: false), to: sessionID)
            note.inMessageParts = false
        }
        Task { @MainActor in
            let result = await OrchestratorAutoAnswerService.answerQuestionsTraced(
                pending, contextSummary: summary,
                onAttempt: { ref, round in
                    Task { @MainActor in
                        guard round > 1 || ref != appState.environment.internalModels.models.first else { return }
                        let next = L.t(AppLocalizationKey.locOrchestratorThinkingRetry, ref.modelID, "\(round)")
                        self.updateOrchestratorNote(note, to: next, sessionID: sessionID)
                    }
                },
                onStream: { ref, update in
                    // Живое рассуждение под спойлером «думает» (owner
                    // 2026-12-12), заголовок с индикатором сохраняется.
                    // Не чаще 4 раз в секунду: заметка — не основной стрим.
                    let now = Date()
                    guard now.timeIntervalSince(note.lastStreamUpdate) >= 0.25 else { return }
                    note.lastStreamUpdate = now
                    let header = OrchestratorNoteLogic.parts(note.text).header
                    let live = OrchestratorNoteLogic.streaming(
                        header: header, model: ref,
                        reasoning: update.reasoning, content: update.content)
                    self.updateOrchestratorNote(note, to: live, sessionID: sessionID)
                })
            let answered = result.answers != nil
                && appState.pendingQuestionRequest?.requestID == pending.requestID
            let header = answered
                ? L.t(AppLocalizationKey.locOrchestratorAnswered)
                : L.t(AppLocalizationKey.locOrchestratorNoAnswer)
            let final = OrchestratorNoteLogic.withDetails(
                header: header,
                model: result.completion?.model,
                reasoning: result.completion?.reasoning,
                answer: result.completion?.text)
            updateOrchestratorNote(note, to: final, sessionID: sessionID)
            if answered, let answers = result.answers {
                tracker.clearInFlight(pending.requestID)
                submitQuestionAnswers(answers)
            } else {
                tracker.markFailed(pending.requestID)
            }
        }
    }

    /// - Input: дескриптор заметки, новый текст, чат.
    /// - Output: нет.
    /// - What: меняет заметку в частях сообщения или системное сообщение-фолбэк.
    /// - Dependencies: `replaceOrchestratorNote`, `messageStore`.
    package func updateOrchestratorNote(_ note: OrchestratorNoteHandle, to text: String, sessionID: String) {
        guard note.text != text else { return }
        if note.inMessageParts {
            replaceOrchestratorNote(note.text, with: text, sessionID: sessionID)
        } else if let message = messageStore.messages(in: sessionID).last(where: {
            $0.role == .system && $0.content == note.text
        }) {
            messageStore.update(id: message.id) { $0.content = text }
        }
        note.text = text
    }

    /// Должно ли одобрение инструмента уйти оркестратору.
    ///
    /// - Input: `approval` — запрос одобрения.
    /// - Output: true только в оркестраторе и для некритичных одобрений.
    /// - What: деструктивные команды (флаг эвристики) всегда пользователю.
    /// - Dependencies: `OrchestratorAutoAnswerLogic`.
    package func orchestratorShouldAutoApprove(_ approval: PendingToolApproval) -> Bool {
        OrchestratorAutoAnswerLogic.shouldAutoAnswer(effectiveMode: appState.effectiveContextMode)
            && !OrchestratorAutoAnswerLogic.isCriticalApproval(approval)
    }

    /// Спросить оркестратора об одобрении в фоне; вердикт — в центр одобрений.
    ///
    /// - Input: `approval`, `sessionID` — запрос и его чат.
    /// - Output: нет.
    /// - What: при валидном вердикте резолвит одобрение; при провале
    ///   одобрение остаётся висящим для пользователя.
    /// - Dependencies: `OrchestratorAutoAnswerService`, `ToolApprovalCenter`.
    package func scheduleOrchestratorApproval(_ approval: PendingToolApproval, sessionID: String) {
        let summary = orchestratorContextSummary(sessionID: sessionID)
        Task { @MainActor in
            if let verdict = await OrchestratorAutoAnswerService()
                .decideApproval(approval, contextSummary: summary) {
                appState.environment.approvals.resolve(id: approval.id, approved: verdict)
                return
            }
            // Оркестратор не смог решить — одобрение осталось пользователю,
            // поэтому сигналим о нём как в обычном ручном пути.
            guard appState.environment.approvals.pendingApprovals(in: sessionID)
                .contains(where: { $0.id == approval.id }) else { return }
            let title = appState.sessions.first(where: { $0.id == sessionID })?.title
                ?? appState.selectedSession?.title
                ?? "myCoder"
            appState.notificationService.add(AppNotification(
                id: approval.id,
                title: "Tool approval needed",
                message: "\(approval.tool) is waiting in \(title). Allow or deny it in the chat.",
                type: .info,
                action: nil))
            playLocalApprovalSound()
        }
    }

    /// Последние сообщения чата одной строкой для промптов оркестратора.
    ///
    /// - Input: `sessionID` — чат.
    /// - Output: текст последних ≤6 сообщений (каждое ≤400 символов).
    /// - What: роли выводятся словом; пустой чат даёт пустую строку.
    /// - Dependencies: `MessageStore.messages(in:)`.
    package func orchestratorContextSummary(sessionID: String) -> String {
        let messages = messageStore.messages(in: sessionID)
        return messages.suffix(6).map { message in
            let role: String
            switch message.role {
            case .user: role = "User"
            case .assistant: role = "Assistant"
            case .system: role = "System"
            }
            return "\(role): \(String(message.content.prefix(400)))"
        }.joined(separator: "\n")
    }

    /// Последний завершённый ответ модели текущего чата.
    ///
    /// - Input: нет — читает `messageStore` текущего чата панели.
    /// - Output: текст ответа или пустая строка, если ответа ещё нет.
    /// - What: тот же отбор, что у верификации цели (assistant + finished +
    ///   непустой content) — полный промпт цели показывает реальный ответ.
    /// - Dependencies: `MessageStore.messages(in:)`.
    package var lastFinishedAssistantText: String {
        let messages = messageStore.currentSessionID.flatMap { messageStore.messages(in: $0) } ?? []
        return messages.last(where: { $0.role == .assistant && $0.isFinished && !$0.content.isEmpty })?.content ?? ""
    }

    /// - Input: `projectPath` — путь проекта.
    /// - Output: записи индекса файлов проекта (пусто для пустого пути).
    /// - What: грузит индекс в фоне на utility-приоритете.
    /// - Dependencies: `ProjectFileIndexStore`, `Task.detached`.
    package static func recordsForPointContext(projectPath: String) async -> [FileIndexRecord] {
        guard !projectPath.isEmpty else { return [] }
        return await Task.detached(priority: .utility) {
            ProjectFileIndexStore.load(projectPath: projectPath)
        }.value
    }

    /// One bounded local planning pass (R9). The model sees only the top-K
    /// entities and answers with a JSON plan; a missing local model, an empty
    /// candidate set, a timeout or a rejected answer all become a visible
    /// fallback that the deterministic plan then replaces.

    /// `/remember <text>`: store the fact in the project database and confirm
    /// it in chat. A write failure is reported, never swallowed.
    @MainActor
    /// - Input: `text` — String
    /// - Output: нет
    /// - What: `/remember <text>`: store the fact in the project database and confirm it in chat. A write failure is reported, never swallowed.
    /// - Dependencies: `Message`, `AppLocalizationKey.locMemoryFailed`, `ProjectMemoryExtraction.chunk`, `AppLocalizationKey.locMemoryUsage`, `ProjectDatabaseManager.manager`, `AppLocalizationKey.locMemorySaved`
    package func rememberProjectFact(_ text: String) async {
        let projectPath = appState.selectedWorkspace?.path ?? ""
        guard !projectPath.isEmpty else {
            messageStore.append(Message(
                role: .assistant,
                content: L.t(AppLocalizationKey.locMemoryFailed),
                isFinished: true
            ))
            return
        }
        guard let chunk = ProjectMemoryExtraction.chunk(text: text, projectPath: projectPath) else {
            messageStore.append(Message(
                role: .assistant,
                content: L.t(AppLocalizationKey.locMemoryUsage),
                isFinished: true
            ))
            return
        }

        let saved: Result<Void, Error> = await Task.detached(priority: .utility) {
            do {
                let store = try ProjectDatabaseManager.manager(forProjectPath: projectPath).makeMemoryStore()
                try store.upsert(chunk)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch saved {
        case .success:
            messageStore.append(Message(
                role: .assistant,
                content: "\(L.t(AppLocalizationKey.locMemorySaved)): \(chunk.text)",
                isFinished: true
            ))
        case .failure:
            messageStore.append(Message(
                role: .assistant,
                content: L.t(AppLocalizationKey.locMemoryFailed),
                isFinished: true
            ))
        }
    }

    /// `/goal` → ЦЕЛЬ: applies the goal command (create/start/pause/resume/
    /// delete/list) via GoalStore and replies in chat.
    @MainActor
    /// - Input: `command` — GoalCommand
    /// - Output: нет
    /// - What: `/goal` → ЦЕЛЬ: applies the goal command (create/start/pause/resume/ delete/list) via GoalStore and replies in chat.
    /// - Dependencies: `GoalCommand`, `FileManager.default`, `GoalContextLogic.context`, `GoalActivationLogic.canSetGoal`, `InternalModelStore.shared`, `Message`
    package func runGoalCommand(_ command: GoalCommand) async {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let session = appState.selectedSession
        // Bind the goal to the open chat and its project (user directive
        // 2026-11-08) — `/goal` must not create a global goal that migrates
        // between chats.
        let context = GoalContextLogic.context(
            chatID: messageStore.currentSessionID ?? session?.id,
            sessionDirectory: session?.directory,
            selectedWorkspacePath: appState.selectedWorkspace?.path
        )
        // Цель без внутренней модели не ставится (директива 2026-12-05):
        // оценивать выполнение пунктов адвокатом дьявола после каждого
        // раунда некому. В оркестраторе исключение одно — цель ставит сама
        // внутренняя модель из задачи, поэтому там проверка не нужна.
        let orchestrated = appState.contextMode == .orchestrator
        if !orchestrated,
           !GoalActivationLogic.canSetGoal(
               hasInternalModel: !appState.environment.internalModels.models.isEmpty) {
            messageStore.append(Message(
                role: .assistant,
                content: L.t(AppLocalizationKey.locGoalNeedsInternalModel),
                isFinished: true))
            return
        }

        let reply: String
        var launchedGoalID: UUID?
        do {
            let result = try GoalService.apply(
                command,
                homeDirectory: home,
                language: appState.appLanguage,
                context: context
            )
            // Создание цели сразу запускает её (директива 2026-11-13):
            // start/resume/создание отправляют полный промпт цели в чат как
            // юзер (с контекстом).
            switch command {
            case .create:
                launchedGoalID = result.createdGoalID
            case .start, .resume:
                launchedGoalID = GoalContextLogic.target(in: result.goals, context: context)?.id
            default:
                break
            }
            reply = result.reply.isEmpty ? GoalFeedText.noGoals : result.reply
        } catch {
            reply = GoalFeedText.commandFailed(error.localizedDescription)
        }
        if let launchedGoalID {
            _ = GoalLauncher.launch(
                goalID: launchedGoalID,
                homeDirectory: home,
                language: appState.appLanguage,
                fallbackChatID: context.chatID
            )
        }
        messageStore.append(Message(role: .assistant, content: reply, isFinished: true))
    }

    @ViewBuilder
    package var expandedBrowserPanel: some View {
        if let panelConfig = appState.webBrowserPanelConfig {
            WebProviderBrowserPanel(
                config: panelConfig,
                isExpanded: true,
                onExpand: { webBrowserPanelExpanded = true },
                onCollapseToMini: { webBrowserPanelExpanded = false },
                onHide: { appState.hideWebBrowserPanel() },
                content: { size in
                    SharedCastPanelHost(store: appState.webBrowserCast, config: panelConfig)
                        .frame(width: size.width, height: size.height)
                },
                fillsChat: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }


    /// Открывает локальный файл во внутреннем браузере (пункт меню пути).
    ///
    /// - Input: уведомление с `path` в userInfo.
    /// - Output: none; панель браузера разворачивается и навигирует на файл.
    /// - What: при отсутствии конфига создаёт локальный, активирует каст,
    ///   навигирует мост AntiBrowser на file:// и разворачивает панель.
    /// - Dependencies: `WebBrowserCastStore` (активация и навигация), `WebBrowserPanelConfig`.
    package func handleOpenFileInInternalBrowser(_ notification: Notification) {
        guard let path = notification.userInfo?["path"] as? String else { return }
        let url = URL(fileURLWithPath: path)
        if appState.webBrowserPanelConfig == nil {
            appState.webBrowserPanelConfig = WebBrowserPanelConfig(
                providerID: "local-file",
                providerName: "Local file",
                projectID: appState.selectedWorkspace?.id
                    ?? (appState.selectedSession?.directory ?? ""),
                chatID: appState.selectedSession?.id ?? "local-file")
        }
        if let config = appState.webBrowserPanelConfig {
            let cast = appState.webBrowserCast
            cast.activate(config)
            // Навигация — в ТОТ ЖЕ таб, что показывает каст (мост стора), а
            // ошибка видна на касте и в логе: раньше `try?` её глотал, и
            // панель «Local file» оставалась пустой без объяснения.
            Task { await cast.navigate(to: url, displayName: url.lastPathComponent) }
        }
        webBrowserPanelExpanded = true
    }
}

/// Текущий текст заметки оркестратора, пока модель думает (F7).
@MainActor
package final class OrchestratorNoteHandle {
    package var text: String
    package var inMessageParts = true
    /// Когда заметку последний раз обновлял живой стрим (троттлинг).
    package var lastStreamUpdate = Date.distantPast

    package init(text: String) {
        self.text = text
    }
}
