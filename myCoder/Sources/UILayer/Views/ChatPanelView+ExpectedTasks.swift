import Foundation
import MyCoderStorage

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

    /// - Input: original assessment owner and its immutable worker destination.
    /// - Output: exact worker context, or nil for an unsupported direct route.
    /// - What: never build a child with another chat's project, provider, database or credentials.
    /// - Dependencies: captured worker route and explicit child persistence.
    private func expectedTaskContext(for admission: ExpectedTaskOwnerAdmission) -> SubagentRunner.Context? {
        guard let worker = admission.worker else { return nil }
        let owner = admission.scope.owner
        let standalone = owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
        var context = SubagentRunner.Context(
            parentSessionID: owner.sessionID, projectKey: owner.storedProjectID, directory: owner.storedDirectory,
            projectRoot: standalone ? "" : owner.storedDirectory,
            transport: .openAICompatible(baseURL: worker.url, apiKey: worker.key, model: worker.model),
            directives: [
                "You are a parallel worker of the orchestrator. Stay read-only: never modify files.",
                "Report concisely: what you checked, what you found, which files are involved.",
            ],
            allowedTools: standalone ? [] : SubagentRunner.readOnlyTools,
            quotaGate: appState.environment.quotaGate, console: appState.environment.console,
            toolServices: appState.environment.toolServices)
        context.requestProviderID = worker.providerID
        context.requestDatabase = admission.bridge
        context.expectedTaskChildOwner = admission.persistedTaskOwner
        context.requestAuthorization = {
            guard admission.workerCurrent() else { throw CancellationError() }
        }
        context.requestDomain = worker.requestDomain
        context.requestQuotaProviders = worker.quotaProviders
        return context
    }

    /// - Input: directive without a current original owner.
    /// - Output: none; retain it in its persisted queue.
    /// - What: defer without failure or a foreign route.
    /// - Dependencies: ExpectedTaskStore, deferUntilVisibleOwner.
    private func holdExpectedTaskForVisibleOwner(_ task: ExpectedTask, admission: ExpectedTaskOwnerAdmission? = nil) {
        let store = appState.environment.expectedTasks
        guard !store.ownsAssessment(task.id) || admission?.ownsClaim == true, let saved = store.tasks(for: task.sessionID).first(where: { $0.id == task.id }),
              saved.sessionID.utf8.elementsEqual(task.sessionID.utf8),
              saved.text.utf8.elementsEqual(task.text.utf8),
              !ExpectedTaskIntakeLogic.waitsForVisibleOwner(saved) else { return }
        store.update(id: task.id, sessionID: task.sessionID) { stored in
            _ = ExpectedTaskIntakeLogic.deferUntilVisibleOwner(&stored)
        }
    }

    /// - Input: a retired captured assessment.
    /// - Output: none; hold the task and retry only after a different same-owner visit.
    /// - What: A→B→A before a late result must not permanently miss the return checkpoint.
    /// - Dependencies: captured visit, current exact owner snapshot and the synchronous assessment claim.
    private func holdRetiredExpectedTask(_ admission: ExpectedTaskOwnerAdmission) {
        guard admission.ownsClaim else { return }
        let task = admission.task
        holdExpectedTaskForVisibleOwner(task, admission: admission)
        admission.finish()
        guard appState.workspaceSceneBackendVisit != admission.visit,
              let held = appState.environment.expectedTasks.tasks(for: task.sessionID)
                .first(where: { $0.id == task.id }),
              ExpectedTaskIntakeLogic.waitsForVisibleOwner(held),
              let fresh = expectedTaskOwnerSnapshot(task: held, status: .deferred),
              fresh.scope.owner == admission.scope.owner, fresh.persisted == admission.persisted else { return }
        assessExpectedTask(held)
    }

    /// - Input: newly installed chat.
    /// - Output: none; retry only explicit owner-held tasks.
    /// - What: resume safe assessment without refiring other checkpoints.
    /// - Dependencies: ExpectedTaskStore, assessExpectedTask.
    func resumeExpectedTasksForCurrentOwner(sessionID: String) {
        guard appState.selectedSession?.id.utf8.elementsEqual(sessionID.utf8) == true,
              messageStore.currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true else { return }
        let tasks = appState.environment.expectedTasks.tasks(for: sessionID)
        restoreOwnedExpectedTaskQueue(tasks, sessionID: sessionID)
        for task in tasks where ExpectedTaskIntakeLogic.waitsForVisibleOwner(task) { assessExpectedTask(task) }
    }

    /// - Input: tasks from the same addressed session.
    /// - Output: recover lost inline entries only after current exact owner admission.
    /// - What: each queue item retains the original admitted mode; no hidden route borrowing.
    /// - Dependencies: expectedTaskOwnerSnapshot and MessageQueue.restoreInline.
    private func restoreOwnedExpectedTaskQueue(_ tasks: [ExpectedTask], sessionID: String) {
        var restored = false
        for task in tasks where task.status == .queuedInline {
            guard task.sessionID.utf8.elementsEqual(sessionID.utf8),
                  let owner = expectedTaskOwnerSnapshot(task: task, status: .queuedInline) else { continue }
            restored = messageQueue.restoreInline([task], type: MessageType(from: owner.mode)) || restored
        }
        if restored, !appState.streamingSessionIDs.contains(sessionID) { messageQueue.processNext() }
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
        let isVisibleChat = messageStore.currentSessionID?.utf8.elementsEqual(task.sessionID.utf8) == true
            && appState.selectedSession?.id.utf8.elementsEqual(task.sessionID.utf8) == true
        let history = WindowChatHistory(database: appState.databaseBridge)
        return ChatWorkStateService.snapshot(
            sessionID: task.sessionID,
            isLoading: appState.streamingSessionIDs.contains(task.sessionID),
            messages: isVisibleChat
                ? messageStore.messages
                : history.messages(sessionID: task.sessionID),
            approvals: appState.environment.approvals.pendingApprovals(in: task.sessionID),
            subagents: appState.subagentSessions.filter { $0.parentSessionID?.utf8.elementsEqual(task.sessionID.utf8) == true },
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
    package func assessExpectedTask(_ proposed: ExpectedTask) {
        let store = appState.environment.expectedTasks
        guard let task = store.tasks(for: proposed.sessionID).first(where: { $0.id == proposed.id }),
              task.sessionID.utf8.elementsEqual(proposed.sessionID.utf8),
              task.text.utf8.elementsEqual(proposed.text.utf8),
              !store.ownsAssessment(task.id),
              ExpectedTaskStatusLogic.canTransition(from: task.status, to: .assessing) else { return }
        guard let admission = ExpectedTaskOwnerAdmission.capture(view: self, task: task, status: task.status) else {
            holdExpectedTaskForVisibleOwner(task)
            return
        }
        let snapshot = expectedTaskSnapshot(for: task)
        // Claim synchronously before any await; retain it until actual dispatch/settlement.
        guard admission.begin(),
              let assessing = store.tasks(for: task.sessionID).first(where: { $0.id == task.id && $0.status == .assessing })
        else {
            admission.finish()
            return
        }
        let research = OrchestratorWorkOrder.challengesApproach(task.text)
        let priorRequest = research ? messageStore.messages(in: task.sessionID).last {
            $0.role == .user && !OrchestratorWorkOrder.challengesApproach($0.content)
                && OrchestratorWorkOrder.isImplementationBrief($0.content)
        }?.content : nil
        let workerContext = expectedTaskContext(for: admission)
        let stored = admission.scope.owner
        let projectRoot = stored.storedProjectID == ChatSession.standaloneProjectKey ? "" : stored.storedDirectory
        let language = appState.appLanguage
        let pointEnabled = appState.isPointContextEnabled
        let maxParallel = appState.environment.expectedTaskDispatcher.limits.maxParallel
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
            defer { admission.finish() }
            guard admission.current(.assessing) else {
                holdRetiredExpectedTask(admission)
                return
            }
            // Файлы директивы — ДО вердикта оркестратора (owner 14.12).
            // Только детерминированный ранжир по индексу: полный сбор
            // контекста хода здесь помечал чат «собирается контекст» без
            // снятия метки (отправка молча блокировалась), писал шаги в
            // панель идущего хода и гонял модель-планировщик впустую.
            var pointContextSummary: String?
            if pointEnabled, !projectRoot.isEmpty {
                let records = await Self.recordsForPointContext(projectPath: projectRoot, database: admission.bridge.db)
                guard admission.current(.assessing) else {
                    holdRetiredExpectedTask(admission)
                    return
                }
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
            guard admission.current(.assessing) else {
                holdRetiredExpectedTask(admission)
                return
            }
            var proposal = await OrchestratorIntakePlanner.assess(
                task: task,
                snapshot: snapshot,
                language: language,
                projectRoot: projectRoot,
                maxParallelTasks: maxParallel,
                worktreeMode: worktreeMode,
                pointContextSummary: pointContextSummary,
                complete: { messages in try await admission.complete(messages) }
            )
            guard admission.current(.assessing) else {
                holdRetiredExpectedTask(admission)
                return
            }
            if research, proposal.disposition == .parallel {
                proposal.parallelPrompt = OrchestratorWorkOrder.compose(task.text, plan: nil, priorRequirements: priorRequest)
            }
            // Пока работал планировщик, задачу могли отменить: отменённую
            // директиву не пишем в стор и не диспатчим (F-GO-2).
            guard let current = appState.environment.expectedTasks.tasks(for: task.sessionID)
                .first(where: { $0.id == task.id }),
                  !ExpectedTaskStatusLogic.isTerminal(current.status) else { return }
            guard store.update(id: task.id, sessionID: task.sessionID, expected: assessing,
                owner: admission.persistedTaskOwner, { stored in
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .deferred)
                    stored.disposition = proposal.disposition
                    stored.reason = proposal.reason
                    stored.deferTrigger = proposal.deferTrigger
                    stored.targetFiles = proposal.targetFiles
                    stored.conflictFiles = proposal.conflictFiles
                }) else { return }

            guard admission.current(.deferred),
                  let deferred = store.tasks(for: task.sessionID).first(where: { $0.id == task.id && $0.status == .deferred })
            else {
                holdRetiredExpectedTask(admission)
                return
            }
            switch proposal.disposition {
            case .parallel:
                guard let workerContext else {
                    // An unsupported direct worker is not permission to use a
                    // different provider. Keep the main-flow task.
                    guard store.update(id: task.id, sessionID: task.sessionID, expected: deferred,
                        owner: admission.persistedTaskOwner, { stored in
                            stored.disposition = .deferToCheckpoint
                            stored.deferTrigger = .afterMainTurn
                            stored.reason = "The assigned worker route is unavailable; waiting for the main turn."
                        }) else { return }
                    if let stored = appState.environment.expectedTasks.task(id: task.id),
                       OrchestratorIntakeLogic.shouldExecuteNow(stored, snapshot: expectedTaskSnapshot(for: task)) {
                        executeDeferredInline(stored, admission: admission)
                    }
                    return
                }
                if !OrchestratorWorkOrder.challengesApproach(task.text),
                   WorktreeWorkerSettingsLogic.resolved(
                    enabled: appState.settings.workerWorktreesEnabled),
                   !projectRoot.isEmpty {
                    await runWorktreeWorker(for: task, proposal: proposal, repoRoot: projectRoot,
                                      context: workerContext, admission: admission)
                } else {
                    let handle = appState.environment.expectedTaskDispatcher.enqueue(
                        taskID: task.id, sessionID: task.sessionID, context: workerContext,
                        prompt: proposal.parallelPrompt ?? OrchestratorWorkOrder.compose(task.text, plan: nil),
                        originalAssessmentClaim: admission.strategyAssessmentClaim,
                        originalAcceptanceAuthorization: {
                            guard admission.strategyAcceptanceCurrent() else { throw CancellationError() }
                        })
                    await handle?.value
                }
            case .inline:
                executeDeferredInline(task, admission: admission)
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
                    executeDeferredInline(stored, admission: admission)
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
                guard store.update(id: task.id, sessionID: task.sessionID, expected: deferred,
                    owner: admission.persistedTaskOwner, { stored in stored.deferTrigger = .afterMainTurn })
                else { return }
                if let stored = appState.environment.expectedTasks.task(id: task.id),
                   OrchestratorIntakeLogic.shouldExecuteNow(
                       stored, snapshot: expectedTaskSnapshot(for: task)) {
                    executeDeferredInline(stored, admission: admission)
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
    private func runWorktreeWorker(for task: ExpectedTask, proposal: IntakeProposal, repoRoot: String,
                                   context: SubagentRunner.Context, admission: ExpectedTaskOwnerAdmission) async {
        guard admission.current(.deferred) else {
            holdRetiredExpectedTask(admission)
            return
        }
        let store = appState.environment.expectedTasks
        guard let deferred = store.tasks(for: task.sessionID).first(where: { $0.id == task.id && $0.status == .deferred }),
              store.update(id: task.id, sessionID: task.sessionID, expected: deferred,
                owner: admission.persistedTaskOwner, { stored in
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .assessing)
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .runningParallel)
                }),
              let running = store.tasks(for: task.sessionID).first(where: { $0.id == task.id && $0.status == .runningParallel }),
              admission.workerCurrent() else { return }
        let outcome = await appState.environment.worktreeWorkers.run(
            task: task,
            repoRoot: URL(fileURLWithPath: repoRoot),
            context: context,
            workerPrompt: proposal.parallelPrompt ?? task.text
        )
        guard admission.workerCurrent() else { return }
        _ = store.update(id: task.id, sessionID: task.sessionID, expected: running,
            owner: admission.persistedTaskOwner) { stored in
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

    /// Called when a turn finishes: every deferred directive is assessed again
    /// against the now-idle chat, so nothing waits forever.
    /// - Input: none
    /// - Output: none
    /// - What: re-assesses deferred directives at a checkpoint
    /// - Dependencies: messageStore, ExpectedTaskStore, assessExpectedTask
    package func reevaluateDeferredExpectedTasks() {
        let sessionID = messageStore.currentSessionID ?? appState.selectedSession?.id ?? ""
        appState.environment.expectedTasks.reevaluateDeferred(
            in: sessionID,
            snapshot: expectedTaskSnapshot(for:),
            executeInline: executeDeferredInline,
            assess: assessExpectedTask,
            restoreQueue: { tasks in
                restoreOwnedExpectedTaskQueue(tasks, sessionID: sessionID)
            }
        )
    }

    /// Исполнение отложенной по условию директивы без перепланирования:
    /// условие (after_main_turn) уже наступило — чат свободен, директива
    /// уходит в очередь основного потока из своей очереди, а не снимается.
    /// - Input: задача с пометкой условия.
    /// - Output: none.
    /// - What: enqueue с expectedTaskID; задача → queuedInline (триггер снят).
    /// - Dependencies: `messageQueue`, `ExpectedTaskStore`, `ExpectedTaskStatusLogic`.
    package func executeDeferredInline(_ proposed: ExpectedTask) {
        executeDeferredInline(proposed, admission: nil)
    }

    /// - Input: deferred directive and optional current assessment claim.
    /// - Output: queued inline only for the same admitted owner.
    /// - What: do not let a reentrant checkpoint borrow an assessor or the visible agent mode.
    /// - Dependencies: current persisted owner and queue identity.
    private func executeDeferredInline(_ proposed: ExpectedTask, admission: ExpectedTaskOwnerAdmission?) {
        let store = appState.environment.expectedTasks
        guard !store.ownsAssessment(proposed.id) || admission?.ownsClaim == true, let task = store.tasks(for: proposed.sessionID).first(where: { $0.id == proposed.id }),
              task.sessionID.utf8.elementsEqual(proposed.sessionID.utf8),
              task.text.utf8.elementsEqual(proposed.text.utf8),
              [.deferred, .interrupted].contains(task.status),
              !messageQueue.pendingMessages.contains(where: { $0.expectedTaskID == task.id }) else { return }
        guard let owner = expectedTaskOwnerSnapshot(task: task, status: task.status) else {
            // A hidden completion is not authority to capture the visible chat's mode/route.
            holdExpectedTaskForVisibleOwner(task, admission: admission)
            return
        }
        let persistedOwner = ExpectedTaskChildOwner(scope: owner.scope, persisted: owner.persisted,
            taskID: task.id, authoredText: task.text, createdAtSeconds: Int64(task.createdAt.timeIntervalSince1970),
            route: owner.route)
        guard store.update(id: task.id, sessionID: task.sessionID, expected: task, owner: persistedOwner, { stored in
            if stored.status == .interrupted {
                _ = ExpectedTaskStatusLogic.transition(&stored, to: .assessing)
            }
            _ = ExpectedTaskStatusLogic.transition(&stored, to: .queuedInline)
            stored.deferTrigger = nil
        }), expectedTaskOwnerSnapshot(task: task, status: .queuedInline) != nil else { return }
        messageQueue.enqueue(text: task.text, files: task.files, images: task.images,
            type: MessageType(from: owner.mode), sessionID: task.sessionID, expectedTaskID: task.id)
        if !appState.streamingSessionIDs.contains(task.sessionID) { messageQueue.processNext() }
    }
}
