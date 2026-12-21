import Foundation

/// Orchestrator intake for expected tasks: assess a directive sent mid-turn,
/// apply the clamped decision, and re-assess deferred ones at a checkpoint.
extension ChatPanelView {

    /// Transport for a parallel worker: the chat's own send route, resolved
    /// through per-role routing when active. Anything that is not a direct
    /// OpenAI-compatible route is an explicit unsupported transport.
    /// - Input: none
    /// - Output: transport
    /// - What: chat route via role resolution, unsupported otherwise
    /// - Dependencies: currentRoute, routedSubagentTransport
    package func expectedTaskTransport() -> SubagentRunner.Transport {
        let fallback: SubagentRunner.Transport
        switch currentRoute() {
        case .openAICompatible(let baseURL, let apiKey, let model):
            if let url = URL(string: baseURL) {
                fallback = .openAICompatible(baseURL: url, apiKey: apiKey ?? "", model: model)
            } else {
                fallback = .unsupported(reason: "invalid base URL for the sub-agent route")
            }
        default:
            fallback = .unsupported(
                reason: "expected-task dispatch requires a direct OpenAI-compatible route")
        }
        return routedSubagentTransport(fallback: fallback)
    }

    /// Child context for one expected task: same project, read-only tools,
    /// orchestrator directives.
    /// - Input: task
    /// - Output: child context
    /// - What: read-only tools and orchestrator directives
    /// - Dependencies: selectedWorkspace, expectedTaskTransport
    package func expectedTaskContext(for task: ExpectedTask) -> SubagentRunner.Context {
        let workspacePath = appState.selectedWorkspace?.path
        return SubagentRunner.Context(
            parentSessionID: task.sessionID,
            projectKey: appState.selectedWorkspace?.id ?? ChatSession.standaloneProjectKey,
            directory: workspacePath ?? ChatSession.standaloneProjectKey,
            projectRoot: workspacePath ?? "",
            transport: expectedTaskTransport(),
            directives: [
                "You are a parallel worker of the orchestrator. Stay read-only: never modify files.",
                "Report concisely: what you checked, what you found, which files are involved.",
            ],
            quotaGate: appState.environment.quotaGate,
            console: appState.environment.console,
            toolServices: appState.environment.toolServices
        )
    }

    /// Current snapshot handed to the orchestrator model.
    /// - Input: task
    /// - Output: work snapshot
    /// - What: collects live chat state
    /// - Dependencies: ChatWorkStateService, messageStore, ToolApprovalCenter
    package func expectedTaskSnapshot(for task: ExpectedTask) -> ChatWorkSnapshot {
        // Каждый чат — отдельный контейнер (owner 14.12): снимок целиком
        // сессионный. Глобальный isLoading/цель/ветка чужого чата раньше
        // уводили «продолжай» в простаивающем чате в defer из-за хода в другом.
        let isVisibleChat = task.sessionID == messageStore.currentSessionID
        let history = WindowChatHistory(database: appState.databaseBridge)
        return ChatWorkStateService.snapshot(
            sessionID: task.sessionID,
            isLoading: appState.streamingSessionIDs.contains(task.sessionID),
            messages: isVisibleChat
                ? messageStore.messages
                : history.messages(sessionID: task.sessionID),
            approvals: appState.environment.approvals.pendingApprovals(in: task.sessionID),
            subagents: appState.subagentSessions.filter { $0.parentSessionID == task.sessionID },
            expectedTasks: appState.environment.expectedTasks.tasks(for: task.sessionID),
            goalTitle: isVisibleChat ? appState.currentSessionGoal : nil,
            gitBranch: isVisibleChat ? appState.gitBranch : nil
        )
    }

    /// Asks the orchestrator what to do with a directive sent mid-turn and
    /// applies the answer: parallel dispatch, inline handoff, or keep deferred.
    /// - Input: task
    /// - Output: none
    /// - What: plans, clamps, stores and dispatches or queues the directive
    /// - Dependencies: OrchestratorIntakePlanner, ExpectedTaskStore, ExpectedTaskDispatcher, messageQueue
    package func assessExpectedTask(_ task: ExpectedTask) {
        let snapshot = expectedTaskSnapshot(for: task)
        let projectRoot = appState.selectedWorkspace?.path ?? ""
        let language = appState.appLanguage
        // Worktree-изоляция разрешена и есть свободный слот: флаг уходит в
        // clamp оценки (F-WT-2 — раньше не передавался, и мутационные
        // директивы вечно откладывались при включённых воркерах).
        let runningWorkers = appState.environment.expectedTasks.tasks(for: task.sessionID)
            .filter { $0.status == .runningParallel || $0.status == .verifying }
            .count
        let worktreeMode = WorktreeWorkerSettingsLogic.canLaunch(
            enabled: appState.settings.workerWorktreesEnabled,
            maxParallel: appState.environment.expectedTaskDispatcher.limits.maxParallel,
            runningWorkers: runningWorkers)
        Task {
            appState.environment.expectedTasks.update(id: task.id, sessionID: task.sessionID) { stored in
                _ = ExpectedTaskStatusLogic.transition(&stored, to: .assessing)
            }
            // Файлы директивы — ДО вердикта оркестратора (owner 14.12).
            // Только детерминированный ранжир по индексу: полный сбор
            // контекста хода здесь помечал чат «собирается контекст» без
            // снятия метки (отправка молча блокировалась), писал шаги в
            // панель идущего хода и гонял модель-планировщик впустую.
            var pointContextSummary: String?
            if appState.isPointContextEnabled, !projectRoot.isEmpty {
                let records = await Self.recordsForPointContext(projectPath: projectRoot)
                let directive = task.text
                pointContextSummary = await Task.detached(priority: .utility) {
                    IntakeContextSummaryLogic.summary(
                        board: ContextBoardBuilder.build(projectPath: projectRoot, records: records),
                        query: directive)
                }.value
                appState.environment.console.store.log(
                    sessionID: task.sessionID,
                    "intake context before verdict: \(pointContextSummary == nil ? "no index match" : "ranked files")")
            }
            let proposal = await OrchestratorIntakePlanner.assess(
                task: task,
                snapshot: snapshot,
                language: language,
                projectRoot: projectRoot,
                maxParallelTasks: appState.environment.expectedTaskDispatcher.limits.maxParallel,
                worktreeMode: worktreeMode,
                pointContextSummary: pointContextSummary
            )
            // Пока работал планировщик, задачу могли отменить: отменённую
            // директиву не пишем в стор и не диспатчим (F-GO-2).
            guard let current = appState.environment.expectedTasks.tasks(for: task.sessionID)
                .first(where: { $0.id == task.id }),
                  !ExpectedTaskStatusLogic.isTerminal(current.status) else { return }
            appState.environment.expectedTasks.update(id: task.id, sessionID: task.sessionID) { stored in
                if stored.status == .assessing {
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .deferred)
                }
                stored.disposition = proposal.disposition
                stored.reason = proposal.reason
                stored.deferTrigger = proposal.deferTrigger
                stored.targetFiles = proposal.targetFiles
                stored.conflictFiles = proposal.conflictFiles
            }

            switch proposal.disposition {
            case .parallel:
                if WorktreeWorkerSettingsLogic.resolved(
                    enabled: appState.settings.workerWorktreesEnabled),
                   let repoPath = appState.selectedWorkspace?.path, !repoPath.isEmpty {
                    runWorktreeWorker(for: task, proposal: proposal, repoRoot: repoPath)
                } else {
                    appState.environment.expectedTaskDispatcher.enqueue(
                        taskID: task.id,
                        sessionID: task.sessionID,
                        context: expectedTaskContext(for: task),
                        prompt: proposal.parallelPrompt ?? task.text
                    )
                }
            case .inline:
                messageQueue.enqueue(
                    text: task.text,
                    files: task.files,
                    images: task.images,
                    type: MessageType(from: appState.agentMode),
                    sessionID: task.sessionID,
                    expectedTaskID: task.id
                )
                appState.environment.expectedTasks.update(id: task.id, sessionID: task.sessionID) { stored in
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .queuedInline)
                }
                if !appState.streamingSessionIDs.contains(task.sessionID) { messageQueue.processNext() }
            case .deferToCheckpoint:
                // Планировщик мог ответить уже после того, как ход
                // закончился: чекпоинт к этому моменту прошёл, и директива
                // ждала бы следующего хода, хотя условие уже наступило
                // (owner 2026-12-13). Исполняем сразу — детерминированно,
                // без повторного планирования.
                if let stored = appState.environment.expectedTasks.tasks(for: task.sessionID)
                    .first(where: { $0.id == task.id }),
                   OrchestratorIntakeLogic.shouldExecuteNow(
                       stored, snapshot: expectedTaskSnapshot(for: task)) {
                    executeDeferredInline(stored)
                }
            case .noteOnly, .none, .askUser:
                // P5 (ревью 2026-12-13): «заметка» и непонятый ответ
                // планировщика никто не исполнял — директива висела
                // отложенной, а каждый чекпоинт снова звал планировщик.
                // Пустую директиву снимаем; остальное уходит в основной
                // поток, когда ход закончится. `.askUser` — старые задачи,
                // сохранённые до 2026-12-13: их тоже решает оркестратор.
                if task.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appState.environment.expectedTasks.cancel(id: task.id, sessionID: task.sessionID)
                    return
                }
                appState.environment.expectedTasks.update(id: task.id, sessionID: task.sessionID) { stored in
                    stored.deferTrigger = .afterMainTurn
                }
                if let stored = appState.environment.expectedTasks.task(id: task.id),
                   OrchestratorIntakeLogic.shouldExecuteNow(
                       stored, snapshot: expectedTaskSnapshot(for: task)) {
                    executeDeferredInline(stored)
                }
            }
        }
    }

    /// Worktree pipeline for one directive: the task is marked running, the
    /// coordinator edits/verifies/merges in isolation, the card gets the result.
    /// Only reached when `workerWorktreesEnabled` is on (checked at launch).
    /// - Input: task, proposal, repoRoot
    /// - Output: none
    /// - What: runs the worktree pipeline and stores the result
    /// - Dependencies: WorktreeWorkerCoordinator, ExpectedTaskStore
    package func runWorktreeWorker(for task: ExpectedTask, proposal: IntakeProposal, repoRoot: String) {
        let context = expectedTaskContext(for: task)
        Task {
            appState.environment.expectedTasks.update(id: task.id, sessionID: task.sessionID) { stored in
                if stored.status == .deferred || stored.status == .pending {
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .assessing)
                }
                _ = ExpectedTaskStatusLogic.transition(&stored, to: .runningParallel)
            }
            let outcome = await appState.environment.worktreeWorkers.run(
                task: task,
                repoRoot: URL(fileURLWithPath: repoRoot),
                context: context,
                workerPrompt: proposal.parallelPrompt ?? task.text
            )
            appState.environment.expectedTasks.update(id: task.id, sessionID: task.sessionID) { stored in
                switch outcome {
                case .merged:
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .verifying)
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .done)
                    stored.reason = nil
                case .mergedWithoutTests(let note):
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .verifying)
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .done)
                    stored.reason = note
                case .notMerged(let reason):
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .failed)
                    stored.reason = reason
                }
            }
        }
    }

    /// Called when a turn finishes: every deferred directive is assessed again
    /// against the now-idle chat, so nothing waits forever.
    /// - Input: none
    /// - Output: none
    /// - What: re-assesses deferred directives at a checkpoint
    /// - Dependencies: messageStore, ExpectedTaskStore, assessExpectedTask
    package func reevaluateDeferredExpectedTasks() {
        let sessionID = messageStore.currentSessionID ?? appState.selectedSession?.id ?? ""
        // P5 (ревью 2026-12-13): ход мог закончиться в другом, невидимом
        // чате — его директивы с условием «после хода» тоже исполняются,
        // детерминированно и без вызова планировщика.
        for task in appState.environment.expectedTasks.allActiveTasks()
        where task.sessionID != sessionID && task.status == .deferred
            && OrchestratorIntakeLogic.shouldExecuteNow(task, snapshot: expectedTaskSnapshot(for: task)) {
            executeDeferredInline(task)
        }
        guard !sessionID.isEmpty else { return }
        // Interrupted — то же, что deferred: директива ждёт переоценки
        // после краха (F-ET-3, страховка на случай прямой загрузки в обход стора).
        let tasks = appState.environment.expectedTasks.tasks(for: sessionID)
        for task in tasks where task.status == .deferred || task.status == .interrupted {
            // Директива владельца (2026-12-11): помеченная условием задача
            // исполняется детерминированно при наступлении условия (чат
            // свободен) — без перепланирования моделью на каждом чекпоинте.
            // Остаётся новая причина в карточке не перетирается.
            if OrchestratorIntakeLogic.shouldExecuteNow(task, snapshot: expectedTaskSnapshot(for: task)) {
                executeDeferredInline(task)
            } else {
                assessExpectedTask(task)
            }
        }
        // F-ET-5: очередь in-memory, после рестарта queuedInline-директивы
        // потеряны из очереди, но живы в БД — переоцениваем в очередь
        // (дубль не плодим: уже стоящая в очереди не переоценивается).
        var requeued = false
        for task in tasks where task.status == .queuedInline {
            guard !messageQueue.pendingMessages.contains(where: { $0.expectedTaskID == task.id }) else { continue }
            messageQueue.enqueue(
                text: task.text,
                files: task.files,
                images: task.images,
                type: MessageType(from: appState.agentMode),
                sessionID: task.sessionID,
                expectedTaskID: task.id
            )
            requeued = true
        }
        if requeued, !appState.streamingSessionIDs.contains(sessionID) { messageQueue.processNext() }
    }

    /// Исполнение отложенной по условию директивы без перепланирования:
    /// условие (after_main_turn) уже наступило — чат свободен, директива
    /// уходит в очередь основного потока из своей очереди, а не снимается.
    /// - Input: задача с пометкой условия.
    /// - Output: none.
    /// - What: enqueue с expectedTaskID; задача → queuedInline (триггер снят).
    /// - Dependencies: `messageQueue`, `ExpectedTaskStore`, `ExpectedTaskStatusLogic`.
    package func executeDeferredInline(_ task: ExpectedTask) {
        // Уже стоит в очереди (повторная переоценка) — не дублируем.
        guard !messageQueue.pendingMessages.contains(where: { $0.expectedTaskID == task.id }) else { return }
        messageQueue.enqueue(
            text: task.text,
            files: task.files,
            images: task.images,
            type: MessageType(from: appState.agentMode),
            sessionID: task.sessionID,
            expectedTaskID: task.id
        )
        appState.environment.expectedTasks.update(id: task.id, sessionID: task.sessionID) { stored in
            stored.deferTrigger = nil
            if stored.status == .interrupted {
                _ = ExpectedTaskStatusLogic.transition(&stored, to: .assessing)
            }
            _ = ExpectedTaskStatusLogic.transition(&stored, to: .queuedInline)
        }
        if !appState.streamingSessionIDs.contains(task.sessionID) { messageQueue.processNext() }
    }

    // MARK: - Goal waves (Stage 4)

    /// Home of the goal store, same as the goal panel uses.
    private var goalStoreHome: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    /// The active goal scoped to this chat/project, if any.
    /// - Input: none
    /// - Output: goal or nil
    /// - What: active goal scoped to this chat
    /// - Dependencies: GoalStore, GoalContextLogic
    package func currentActiveGoal() -> UserGoal? {
        let context = GoalContextLogic.context(
            chatID: appState.selectedSession?.id,
            sessionDirectory: appState.selectedSession?.directory,
            selectedWorkspacePath: appState.selectedWorkspace?.path
        )
        let goals = GoalStore.load(homeDirectory: goalStoreHome)
        guard let goal = GoalContextLogic.target(in: goals, context: context),
              goal.state == .active else { return nil }
        return goal
    }

    /// At a checkpoint in orchestrator mode, works the next wave of the
    /// active goal's plan: each step is analysed and verified read-only, then
    /// the plan is updated. A no-op outside orchestrator mode or without a
    /// scoped active goal.
    /// - Input: none
    /// - Output: none
    /// - What: orchestrator-only wave dispatch at a checkpoint
    /// - Dependencies: OrchestratorGoalDispatcher, currentActiveGoal
    package func runOrchestratorGoalWaveIfNeeded() {
        guard appState.effectiveContextMode == .orchestrator,
              !appState.isLoading,
              let goal = currentActiveGoal() else { return }
        let home = goalStoreHome
        let dispatcher = appState.environment.goalDispatcher
        dispatcher.runStep = { [self] goal, waveItem in
            await assessGoalStep(goal: goal, item: waveItem)
        }
        Task {
            await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home)
            dispatcher.runStep = nil
            // The plan changed on disk: refresh the goal panel.
            GoalService.notifyChanged()
        }
    }

    /// Analyses one plan step with a read-only sub-agent, then verifies the
    /// claim with a second one. `done` requires both signals.
    /// - Input: goal, item
    /// - Output: verified outcome
    /// - What: read-only analysis plus independent verification
    /// - Dependencies: subagentLauncher, GoalStepVerificationLogic
    package func assessGoalStep(goal: UserGoal,
                        item: UserGoal.PlanItem) async -> OrchestratorGoalDispatcher.Outcome {
        let launcher = subagentLauncher(
            projectRoot: appState.selectedWorkspace?.path ?? "",
            transport: expectedTaskTransport(),
            sessionID: appState.selectedSession?.id
        )
        let workerText = await launcher(
            "Plan step: \(item.title)",
            GoalStepVerificationLogic.workerPrompt(goalTitle: goal.title, stepTitle: item.title)
        )
        let verifierText = await launcher(
            "Verify: \(item.title)",
            GoalStepVerificationLogic.verifierPrompt(
                goalTitle: goal.title, stepTitle: item.title, workerReport: workerText)
        )
        switch GoalStepVerificationLogic.decision(
            workerText: workerText, verifierText: verifierText) {
        case .stepDone(let note):
            return .init(verified: true, summary: note)
        case .keepOpen(let note):
            return .init(verified: false, summary: note)
        }
    }

    /// Закрыть ожидаемую задачу, чья директива ушла из очереди.
    ///
    /// - Input: снятое сообщение очереди; итоговый статус (`.done` — ушло
    ///   на отправку вне очереди, `.cancelled` — снято или перенесено в
    ///   редактор).
    /// - Output: нет.
    /// - What: P1 (ревью 2026-12-13). Force-send, крестик, Stop и
    ///   «Редактировать» убирали директиву из очереди, но задача оставалась
    ///   `queuedInline`; `reevaluateDeferredExpectedTasks` (он вызывается и
    ///   из Stop) ставил её в очередь снова — директива уходила второй раз.
    /// - Dependencies: `ExpectedTaskStore`, `ExpectedTaskStatusLogic`.
    @MainActor
    package func settleQueuedDirective(_ queued: QueuedMessage, as status: ExpectedTask.Status) {
        guard let taskID = queued.expectedTaskID,
              let sessionID = queued.sessionID
                ?? appState.environment.expectedTasks.task(id: taskID)?.sessionID else { return }
        appState.environment.expectedTasks.update(id: taskID, sessionID: sessionID) { stored in
            _ = ExpectedTaskStatusLogic.transition(&stored, to: status)
        }
    }
}
