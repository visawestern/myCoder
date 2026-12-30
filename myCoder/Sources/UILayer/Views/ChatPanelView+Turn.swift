import SwiftUI
import AppKit

import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension ChatPanelView {
    /// - Input: текст, файлы, изображения, режим, retry-параметры, id, время очереди и глубина quality gate.
    /// - Output: нет.
    /// - What: готовит и запускает прямой ход отправки сообщения.
    /// - Dependencies: `AgentMode`, `SessionBusyRetryLogic.RetryPlan`, `ClipboardImage`, `FileInfo`.
    package func sendDirectly(
        text: String,
        files: [FileInfo],
        images: [ClipboardImage] = [],
        agentModeOverride: AgentMode? = nil,
        retryCount: Int = 0,
        retryPlan: SessionBusyRetryLogic.RetryPlan? = nil,
        retryTurn: TurnPhaseCenter.Turn? = nil,
        existingUserMessageID: String? = nil,
        sessionID explicitSessionID: String? = nil,
        qualityGateDepth: Int = 0,
        goalVerifyDepth: Int = 0,
        queuedSince: TurnTimeline.QueueStart? = nil,
        retryTimeline: TurnTimeline? = nil,
        includeGuide: Bool? = nil,
        queuedAdmission: QueuedDirectUserAdmission? = nil,
        capturedPredecessor: OrdinaryStoredHistoryScope? = nil, predecessorWasCaptured: Bool = false,
        composerGuidance: ComposerTaskGuidanceCapture? = nil
    ) async {
        guard !Task.isCancelled else { return }
        let gateSessionID = predecessorWasCaptured ? explicitSessionID
            : explicitSessionID ?? retryPlan?.sessionID ?? messageStore.currentSessionID ?? appState.selectedSession?.id
        let activity = appState.environment.workspaceActivity
        guard appState.canModifyWorkspaceChat(gateSessionID),
              let reservation = activity.reserve(gateSessionID, for: appState.environment.turnPhases) else { return }
        let predecessor: OrdinaryStoredHistoryScope?
        do {
            if predecessorWasCaptured {
                guard isSettledOrdinaryPredecessorCurrent(capturedPredecessor, sessionID: gateSessionID)
                else { throw OrdinarySuccessorAdmission.Hold.unresolved }
                predecessor = capturedPredecessor
            } else { predecessor = try captureSettledOrdinaryPredecessor(sessionID: gateSessionID) }
        }
        catch {
            activity.release(gateSessionID, token: reservation)
            reportHeldOrdinaryPredecessor(error)
            return
        }
        defer {
            activity.release(gateSessionID, token: reservation)
            if !appState.isLoading, isSettledOrdinaryPredecessorCurrent(predecessor, sessionID: gateSessionID) {
                messageQueue.processNext()
            }
        }
        guard !Task.isCancelled else { return }
        if AnswerQualityGate.userOrderedNoStop(in: text) {
            NoStopOrderStore.setOrdered(sessionID: gateSessionID ?? "")
        }
        var queuedWasAdmitted = queuedAdmission == nil
        let markQueuedAdmission: QueuedDirectUserAdmission?
        if let queuedAdmission {
            markQueuedAdmission = { message, scope in
                guard queuedAdmission(message, scope) else { return false }
                queuedWasAdmitted = true
                return true
            }
        } else { markQueuedAdmission = nil }
        let initialComposerGuidance = retryPlan == nil && retryTurn == nil && retryCount == 0
            && existingUserMessageID == nil && queuedAdmission == nil && queuedSince == nil
            && retryTimeline == nil && agentModeOverride == nil && qualityGateDepth == 0 && goalVerifyDepth == 0
            ? composerGuidance : nil
        let reviewContextMode = predecessor.flatMap { captureLegacyQualityContextMode(predecessor: $0) }
        let reviewAgentMode = appState.agentMode
        let reviewBridge = ObjectIdentifier(appState.databaseBridge)
        let candidate = ChatCompletionCandidate()
        await ChatCompletionCandidate.$current.withValue(candidate) {
            await performDirectSend(
                text: text, files: files, images: images,
                agentModeOverride: agentModeOverride,
                retryCount: retryCount,
                retryPlan: retryPlan,
                retryTurn: retryTurn,
                existingUserMessageID: existingUserMessageID,
                sessionID: gateSessionID,
                queuedSince: queuedSince,
                retryTimeline: retryTimeline,
                includeGuide: includeGuide, capturedPredecessor: predecessor, queuedAdmission: markQueuedAdmission,
                composerGuidance: initialComposerGuidance
            )
        }
        // Цель в оркестраторе создаётся только по явному запросу в задаче
        // (owner report 2026-12-07): обычное задание цель не плодит. План
        // существующей активной цели при этом достраивается при пустом плане.
        guard !Task.isCancelled, queuedWasAdmitted else { return }
        await persistOrdinaryCompletionLineage(candidate)
        if candidate.dispatchedGuidance == nil { await ensureOrchestratorGoal(sessionID: gateSessionID, request: text) }
        // Одна цепочка продолжений на ход (оркестрация, 2026-12-15): если
        // приёмщик вернул работу на доработку, вложенный ход уже прошёл и
        // приёмку, и проверку цели по своему итоговому ответу. Повторная
        // проверка цели здесь судила бы тот же ответ второй раз и слала
        // второе, параллельное продолжение со сброшенным счётчиком.
        let gateContinued = await runAnswerQualityGate(
            sessionID: gateSessionID, request: text, depth: qualityGateDepth,
            goalVerifyDepth: goalVerifyDepth, completedTurn: candidate.turn, predecessor: predecessor,
            contextMode: reviewContextMode, agentMode: reviewAgentMode, bridge: reviewBridge,
            dispatchedGuidance: candidate.dispatchedGuidance)
        guard !gateContinued else { return }
        if let turn = candidate.turn, appState.environment.turnPhases.turn(for: turn.sessionID) == turn {
            announceCompletion(sessionID: turn.sessionID)
        }
        if candidate.dispatchedGuidance == nil { await runGoalVerification(sessionID: gateSessionID, noProgressCount: goalVerifyDepth) }
    }

    /// Создаёт цель оркестратора, если её ещё нет.
    ///
    /// - Input: `sessionID` — чат хода; `request` — текст задачи.
    /// - Output: нет — при условиях создаёт активную цель, привязанную к
    ///   этому чату и проекту, и пишет строку в чат.
    /// - What: работает только в режиме оркестратора; явная цель пользователя
    ///   (активная в этом чате) не перезаписывается. Декомпозиция — порт
    ///   `OrchestratorGoalPlanner`.
    /// - Dependencies: `OrchestratorGoalLogic.shouldAutoCreate`,
    ///   `OrchestratorGoalPlanService`, `GoalStore`, `GoalContextLogic`.
    package func ensureOrchestratorGoal(sessionID: String?, request: String) async {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let decision = await MainActor.run { () -> (mode: ContextMode, context: GoalContext, hasActive: Bool, emptyPlanGoal: UserGoal?)? in
            guard let sessionID, !sessionID.isEmpty else { return nil }
            let session = appState.sessions.first(where: { $0.id == sessionID })
            let context = GoalContextLogic.context(
                chatID: sessionID,
                sessionDirectory: session?.directory,
                selectedWorkspacePath: appState.selectedWorkspace?.path)
            let visible = GoalContextLogic.visibleGoals(
                GoalStore.load(homeDirectory: home), context: context)
            let activeGoal = visible.first { $0.state == .active }
            let hasActive = activeGoal != nil
            let emptyPlanGoal = activeGoal.flatMap { $0.plan.isEmpty ? $0 : nil }
            return (appState.effectiveContextMode, context, hasActive, emptyPlanGoal)
        }
        guard let decision else { return }

        // Уже стоящая активная цель с пустым планом — данные есть (сама
        // задача), но панель показывает «план пуст»; в оркестраторе план
        // достраивается из декомпозиции, заголовок и состояние не трогаются.
        if let emptyPlanGoal = decision.emptyPlanGoal,
           OrchestratorGoalLogic.shouldHealPlan(
               mode: decision.mode,
               hasActiveGoal: decision.hasActive,
               activePlanIsEmpty: emptyPlanGoal.plan.isEmpty,
               request: emptyPlanGoal.title) {
            if await OrchestratorGoalPlanService.healEmptyPlan(
                of: emptyPlanGoal,
                language: appState.appLanguage,
                homeDirectory: home) {
                GoalService.notifyChanged()
            }
            return
        }

        guard OrchestratorGoalLogic.shouldAutoCreate(
            mode: decision.mode,
            hasActiveGoal: decision.hasActive,
            request: request)
        else { return }

        var plan = await OrchestratorGoalPlanner.planSteps(
            request: request, language: appState.appLanguage)
        guard !plan.isEmpty else { return }
        let goalTitle = OrchestratorGoalLogic.title(for: request)
        // Ленивый подплан первого пункта — сразу при создании цели, чтобы
        // стартовый ход уже шёл по конкретным подшагам выполнения.
        if var first = plan.first {
            let subRequest = OrchestratorGoalPlanService.subplanRequest(
                goalTitle: goalTitle, itemTitle: first.title, language: appState.appLanguage)
            let subtasks = await OrchestratorGoalPlanner.planSteps(
                request: subRequest, language: appState.appLanguage)
                .filter {
                    $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        != first.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                }
            if !subtasks.isEmpty {
                first.subtasks = subtasks
                plan[0] = first
            }
        }
        let goal = UserGoal(
            title: goalTitle,
            plan: plan,
            state: .active,
            projectPath: decision.context.projectPath,
            chatID: decision.context.chatID)
        guard (try? GoalStore.upsert(goal, homeDirectory: home)) != nil else { return }
        GoalService.notifyChanged()
        if let sessionID {
            await MainActor.run {
                messageStore.append(
                    Message(id: UUID().uuidString, role: .system,
                            content: OrchestratorGoalPlanService.goalCreatedNote(
                                title: goal.title, stepCount: plan.count,
                                language: appState.appLanguage),
                            isFinished: true),
                    to: sessionID)
            }
        }
    }

    /// Post-turn ЦЕЛЬ auto-verification. After the assistant's answer is
    /// complete, an internal model acts as devil's advocate and checks whether
    /// the active goal's plan steps are REALLY done. When not complete, a
    /// continuation prompt («продолжай по плану, обнови прогресс») is injected
    /// and the turn auto-continues. When complete, the goal is marked done.
    /// Honest by construction: no active goal, an unfinished turn, or a
    /// missing internal model all skip quietly instead of inventing a verdict.
    ///
    /// `noProgressCount` — число БЕЗРЕЗУЛЬТАТНЫХ продолжений подряд (после
    /// них план не изменился: модель буксует). Лимит применяется только к
    /// ним; пока план движется (появляются done-шаги), счётчик сбрасывается
    /// и авто-цикл идёт до выполнения (директива 2026-11-09).
    /// - Input: `sessionID` — String?, `noProgressCount` — Int
    /// - Output: нет
    /// - What: Post-turn ЦЕЛЬ auto-verification. After the assistant's answer is complete, an internal model acts as devil's advocate and checks whether the active goal's plan steps are REALLY done. When not complete, a continuation prompt («продолжай по плану, обнови прогресс») is injected and the turn auto-continues. When complete, the goal is marked done. Honest by construction: no active goal, an unfinished turn, or a missing internal model all skip quietly instead of inventing a verdict.
    /// - Dependencies: `FileManager.default`, `DatabaseBridge.shared`, `GoalContextLogic.context`, `GoalContextLogic.visibleGoals`, `GoalStore.load`, `GoalCyclePolicy.chatMissingReason`
    package func runGoalVerification(sessionID: String?, noProgressCount: Int) async {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // Чат, в котором работает цель, удалён (например, через API), но
        // цель осталась активной: без этой проверки авто-продолжение
        // мололо бы вхолостую, а сообщения писались бы в несуществующий чат
        // (инцидент 2026-12-07). Цель ставится на паузу с причиной.
        if let sessionID,
           DatabaseBridge.shared.sessionExistence(id: sessionID) == false {
            let context = GoalContextLogic.context(
                chatID: sessionID, sessionDirectory: nil,
                selectedWorkspacePath: appState.selectedWorkspace?.path)
            let orphanGoals = GoalContextLogic.visibleGoals(
                GoalStore.load(homeDirectory: home), context: context)
            await pauseGoalForStall(
                sessionID: sessionID, goals: orphanGoals, home: home,
                reason: GoalCyclePolicy.chatMissingReason,
                announceInChat: false)
            return
        }
        let session = await MainActor.run { () -> ChatSession? in
            guard let sessionID,
                  let session = appState.sessions.first(where: { $0.id == sessionID }) else {
                return nil
            }
            return session
        }
        let context = await MainActor.run {
            GoalContextLogic.context(
                chatID: sessionID,
                sessionDirectory: session?.directory,
                selectedWorkspacePath: appState.selectedWorkspace?.path
            )
        }
        let goals = GoalContextLogic.visibleGoals(
            GoalStore.load(homeDirectory: home),
            context: context
        )

        // The turn must be fully finished: an unfinished turn has no final
        // answer to verify.
        let turn = await MainActor.run { () -> (answer: String, isError: Bool, isStopped: Bool)? in
            guard !appState.isStreaming,
                  appState.pendingQuestionRequest?.sessionID != sessionID else { return nil }
            let messages = sessionID.flatMap { messageStore.messages(in: $0) } ?? []
            guard let last = messages.last(where: {
                $0.role == .assistant && $0.isFinished && !$0.content.isEmpty
            }) else { return nil }
            let phases = appState.environment.turnPhases
            let phase = phases.turn(for: sessionID)?.assistantID == last.id ? phases.phase(for: sessionID) : nil
            let evidence = TurnToolEvidence.evidenceText(parts: last.parts, fallbackContent: last.content)
            switch phase {
            case .cancelled: return (evidence, false, true)
            case .failed: return (evidence, true, false)
            default:
                return (evidence, GoalCyclePolicy.isFailedTurn(answer: last.content),
                        GoalCyclePolicy.isStoppedTurn(answer: last.content))
            }
        }
        guard let turn else { return }

        // Пользовательский Stop — пауза сразу, без продолжений и вердикта:
        // раньше такой ход считался «ошибкой» и цикл дожигал 5 продолжений
        // «Продолжай по плану» (live 2026-12-08, чат N3).
        if turn.isStopped {
            await pauseGoalForStall(
                sessionID: sessionID, goals: goals, home: home,
                reason: GoalCyclePolicy.userStoppedReason)
            return
        }

        // Ошибочный ответ модели (503/401 и т.п.) — единственная
        // «безрезультатная попытка», к которой применяется лимит 5
        // (директива 2026-11-09). Нормальный ответ модели никогда не
        // приближает к остановке — даже если план не изменился.
        if turn.isError {
            let next = GoalCyclePolicy.failure(afterFailureCount: noProgressCount)
            if GoalCyclePolicy.shouldStopAfterNoProgress(failureCount: next) {
                await pauseGoalForStall(sessionID: sessionID, goals: goals, home: home)
            } else {
                await sendDirectly(
                    text: GoalVerificationPromptBuilder.continuationMessage(language: appState.appLanguage),
                    files: [],
                    agentModeOverride: nil,
                    sessionID: sessionID,
                    goalVerifyDepth: next
                )
            }
            return
        }

        guard let goal = goals.first(where: { $0.state == .active }) else { return }
        // План целиком выполнен (например, пришёл из todo-sync) — закрываем
        // цель тем же путём, что и вердикт complete: иначе она навсегда
        // остаётся active, а единственная запись `done` недостижима.
        if GoalCyclePolicy.verificationDecision(
            hasActiveGoal: true,
            planIsComplete: GoalPlanStatusLogic.isComplete(goal.plan)) == .closeGoal {
            await finishGoal(goal, sessionID: sessionID, home: home)
            return
        }

        let outcome = await TurnSupportModels.live.goalVerifier.verify(
            goal: goal, lastAssistantText: turn.answer, language: appState.appLanguage)

        // Помечаем прогресс: план обновляется по вердикту (done для
        // подтверждённых шагов, in_progress для текущих).
        let updatedPlan = GoalRunner.updatedPlan(goal.plan, verdict: outcome.verdict)
        let progressed = GoalCyclePolicy.progressed(from: goal.plan, to: updatedPlan)
        _ = try? GoalStore.updatePlan(id: goal.id, plan: updatedPlan, homeDirectory: home)
        // Панель чата не должна отставать от панели цели: тот же план,
        // те же статусы (дефект рассинхрона 2026-12-09).
        projectGoalPlanToChat(goalID: goal.id, home: home)
        NotificationCenter.default.post(name: Notification.Name("myCoderGoalStoreChanged"), object: nil)

        // Вердикт complete закрывает цель ВСЕГДА — независимо от счётчика
        // безрезультатных попыток: последнее слово за моделью, а не за
        // лимитом. Именно этот путь молча убивался старым guard'ом в начале
        // функции (live-дефект 2026-11-09: dflash-анализ завершился вердиктом
        // complete, но цель встала на паузу «лимит исчерпан»).
        if outcome.verdict.complete {
            await finishGoal(goal, sessionID: sessionID, home: home)
            return
        }

        // Not complete → status note + auto-continue with the continuation prompt.
        guard let continuation = outcome.continuation else { return }
        await MainActor.run {
            if let sessionID {
                messageStore.append(
                    Message(id: UUID().uuidString, role: .system,
                            content: "🎯 \(goal.title): \(outcome.verdict.reason)",
                            isStreaming: false),
                    to: sessionID)
            }
        }
        // Нормальный ответ модели — не «безрезультатная попытка»: счётчик
        // сбрасывается при прогрессе, иначе остаётся как есть. Лимит НЕ
        // растёт из-за того, что план не изменился (модель может работать
        // напрямую, без todo_шагов).
        let nextCount = progressed
            ? GoalCyclePolicy.success(afterFailureCount: noProgressCount)
            : noProgressCount
        // Ленивый подплан активного пункта: при его старте внутренняя модель
        // декомпозирует пункт в подшаги выполнения, и они уходят модели в
        // продолжении как конкретная работа на этот ход.
        var continuationText = continuation
        let activeItem = updatedPlan.first(where: { $0.status == .inProgress })
            ?? updatedPlan.first(where: { $0.status == .todo })
        if let activeItem,
           let subtasks = await OrchestratorGoalPlanService.ensureSubplan(
               goalID: goal.id, itemTitle: activeItem.title, goalTitle: goal.title,
               language: appState.appLanguage, homeDirectory: home),
           !subtasks.isEmpty {
            GoalService.notifyChanged()
            projectGoalPlanToChat(goalID: goal.id, home: home)
            let subLines = subtasks.enumerated().map {
                "  \($0.offset + 1). [\($0.element.status.rawValue)] \($0.element.title)"
            }.joined(separator: "\n")
            let heading = OrchestratorGoalPlanService.subplanHeading(
                itemTitle: activeItem.title, language: appState.appLanguage)
            continuationText += "\n\n\(heading)\n\(subLines)"
        }
        await sendDirectly(
            text: continuationText,
            files: [],
            agentModeOverride: nil,
            sessionID: sessionID,
            goalVerifyDepth: nextCount
        )
    }

    /// Закрыть выполненную цель: `.done`, финализация или полная остановка.
    ///
    /// - Input: `goal` — цель с выполненным планом; `sessionID` — чат хода;
    ///   `home` — каталог стора.
    /// - Output: нет.
    /// - What: единый путь для вердикта complete и для плана, ставшего
    ///   complete через todo-sync: помечает цель done, уведомляет UI и
    ///   запускает итоговую проверку (или останавливает всё для итоговой).
    /// - Dependencies: `GoalStore`, `GoalFinalizationLogic`, `GoalLauncher`.
    package func finishGoal(_ goal: UserGoal, sessionID: String?, home: URL) async {
        // Оркестратор-адвокат: перед закрытием — сводный отчёт с оценкой по
        // каждому пункту. Ниже 95/100 — цель не закрывается, пункты уходят
        // на исправление (подробности — GoalCompletionReportLogic).
        if await assessGoalCompletionBeforeFinish(goal: goal, sessionID: sessionID) == false {
            return
        }
        guard !Task.isCancelled,
              (try? GoalStore.settleActive(id: goal.id, reason: nil, homeDirectory: home)) == true else { return }
        // UI обязан увидеть новое состояние сразу: иначе кнопки
        // паузы/стопа остаются «зависшими» у завершённой цели.
        GoalService.notifyChanged()

        // The same tested action list drives both branches; adding a new
        // finalization step must update the pure coordinator first.
        let finalizationSteps = GoalFinalizationLogic.actions(for: goal)
        if finalizationSteps.contains(.startFinal) {
            // Последнее действие выполненной цели — автоматически
            // создать и запустить итоговую проверку плана
            // (директива 2026-11-14).
            let finalGoal = GoalFinalizationLogic.finalGoal(
                for: goal,
                context: appState.goalContext(for: sessionID)
            )
            _ = try? GoalStore.upsert(finalGoal, homeDirectory: home)
            _ = appState.environment.launchWorkspaceGoal(
                goalID: finalGoal.id,
                homeDirectory: home,
                language: appState.appLanguage,
                fallbackChatID: sessionID
            )
            await MainActor.run {
                if let sessionID {
                    messageStore.append(
                        Message(id: UUID().uuidString, role: .system,
                                content: GoalFeedText.goalAchieved(title: goal.title),
                                isStreaming: false),
                        to: sessionID)
                }
            }
        } else {
            // Итоговая цель выполнена → полная остановка целей:
            // статусы уже обновлены, добавляем «звоночек».
            await MainActor.run {
                if let sessionID {
                    messageStore.append(
                        Message(id: UUID().uuidString, role: .system,
                                content: GoalFeedText.planVerified,
                                isStreaming: false),
                        to: sessionID)
                }
            }
            announceCompletion(sessionID: goal.chatID ?? sessionID, terminalID: goal.id)
        }
    }

    /// Перепроецировать план цели в чат-панель (todos.json + steps).
    ///
    /// - Input: `goalID`; `home` — каталог стора.
    /// - Output: нет.
    /// - What: перечитывает цель после записи плана и обновляет шаги её чата,
    ///   чтобы панель цели и панель чата не расходились.
    /// - Dependencies: `GoalStore.load`, `GoalPlanSyncService.projectToChat`.
    package func projectGoalPlanToChat(goalID: UUID, home: URL) {
        guard let goal = GoalStore.load(homeDirectory: home).first(where: { $0.id == goalID }),
              let chatID = goal.chatID, !chatID.isEmpty else { return }
        let steps = GoalPlanSyncService.projectToChat(goal: goal, homeDirectory: home)
        appState.setSteps(steps, for: chatID)
    }

    /// Поставить активную цель на паузу с причиной стагнации (лимит 5
    /// безрезультатных попыток подряд — ошибочные/пустые ответы модели —
    /// исчерпан). `reason` позволяет закрывать и чат-удалённые цели;
    /// `announceInChat` выключается для удалённого чата (писать в него незачем).
    /// - Input: `sessionID` — String?, `goals` — [UserGoal], `home` — URL, `reason` — String, `announceInChat` — Bool
    /// - Output: нет
    /// - What: Поставить активную цель на паузу с причиной стагнации (лимит 5 безрезультатных попыток подряд — ошибочные/пустые ответы модели — исчерпан). `reason` позволяет закрывать и чат-удалённые цели; `announceInChat` выключается для удалённого чата (писать в него незачем).
    /// - Dependencies: `UserGoal`, `GoalCyclePolicy.stallReason`, `GoalStore.setState`, `GoalStore.setLastError`, `Message`
    package func pauseGoalForStall(sessionID: String?, goals: [UserGoal], home: URL,
                           reason: String = GoalCyclePolicy.stallReason,
                           announceInChat: Bool = true) async {
        guard let goal = goals.first(where: { $0.state == .active }) else { return }
        guard (try? GoalStore.settleActive(id: goal.id, reason: reason, homeDirectory: home)) == true else { return }
        GoalService.notifyChanged()
        if reason != GoalCyclePolicy.userStoppedReason {
            announceCompletion(sessionID: goal.chatID ?? sessionID, terminalID: goal.id)
        }
        let chatID = goal.chatID ?? sessionID
        guard announceInChat else { return }
        await MainActor.run {
            if let chatID {
                messageStore.append(
                    Message(id: UUID().uuidString, role: .system,
                            content: "🎯 \(goal.title): \(reason)",
                            isStreaming: false),
                    to: chatID)
            }
        }
    }

    /// One assistant message can have several gated calls. They are all
    /// registered and rendered before the loop starts awaiting them, so the
    /// user sees the full queue instead of one modal at a time.

    /// M1: executes the whole per-role route graph for one send and writes the
    /// honest outcome into the assistant message: final text per status, node
    /// journal, aggregated usage, per-node route chips and raw responses.
    ///
    /// Вход: id assistant-сообщения, id чата, собранный запрос, вложения, режим.
    /// Выход: нет (обновляет messageStore/appState; прогресс каждого узла виден
    /// в пузыре сообщения, отмена родительского хода отменяет все узлы).
    /// Зависимости: `buildRoutedTurnSnapshot`, `RoutedTurnExecutor`,
    /// `AppState.recordRouteJournalEntry`, `MessageStore.deliverRoutedTextReply`.
    /// - Input: `assistantID` — String, `sendSessionID` — String?, `request` — String, `files` — [FileInfo], `images` — [ClipboardImage], `agentMode` — AgentMode
    /// - Output: нет
    /// - What: M1: executes the whole per-role route graph for one send and writes the honest outcome into the assistant message: final text per status, node journal, aggregated usage, per-node route chips and raw responses.
    /// - Dependencies: `FileInfo`, `ClipboardImage`, `AgentMode`, `AppEnvironment.console`, `RoutedTurnExecutor.run`, `MessageStore.deliverRoutedTextReply`
    package func runRoutedTurn(
        assistantID: String,
        sendSessionID: String?,
        turn: TurnPhaseCenter.Turn,
        request: String,
        files: [FileInfo],
        images: [ClipboardImage],
        agentMode: AgentMode
    ) async {
        if let sid = sendSessionID ?? messageStore.currentSessionID {
            appState.environment.console.store.log(sessionID: sid, "routed turn start")
        }
        let snapshot = await MainActor.run {
            buildRoutedTurnSnapshot(
                sessionID: sendSessionID,
                request: request,
                agentMode: agentMode,
                files: files,
                images: images
            )
        }
        // The graph runs inside this Task: cancelling the turn (Stop) cancels
        // the task and therefore every pending node — the runner checks
        // cancellation before and after each role.
        let outcome = await RoutedTurnExecutor.run(snapshot: snapshot) { role, assignment in
            Task { @MainActor in
                let phases = self.appState.environment.turnPhases
                guard turn.assistantID == assistantID, phases.isActive(turn) else { return }
                let line = "⚙️ \(role.displayName) → \(assignment.providerID)/\(assignment.modelID)…"
                if let sid = turn.sessionID {
                    appState.environment.console.store.log(sessionID: sid, "node \(line)")
                }
                let applied = self.messageStore.updateLiveAssistantReply(for: turn, phases: phases) {
                    $0.content = line
                }
                if applied, self.currentAssistantTurn == turn { self.streamingText = line }
            }
        }
        await MainActor.run {
            if let sid = turn.sessionID {
                let statusText: String
                switch outcome.status {
                case .completed: statusText = "completed"
                case .reviewLimitReached: statusText = "reviewLimitReached"
                case .cancelled: statusText = "cancelled"
                case .failed(let m): statusText = "failed: \(m.prefix(80))"
                }
                appState.environment.console.store.log(sessionID: sid, "routed turn finish \(statusText)")
            }
            // The journal records EVERY node that ran — including failed and
            // cancelled ones — before the message shows the final state.
            for entry in outcome.entries {
                appState.recordRouteJournalEntry(entry)
            }
            let phases = appState.environment.turnPhases
            guard turn.assistantID == assistantID else { return }
            let streamedText = currentAssistantTurn == turn ? streamingText : ""
            messageStore.deliverRoutedTextReply(
                outcome, for: turn, phases: phases, streamedText: streamedText,
                stoppedPlaceholder: L.t(AppLocalizationKey.locGenerationStopped),
                finish: { appState.endGeneration($0, phase: $1) })
            guard currentAssistantTurn == turn,
                  phases.turn(for: turn.sessionID) == turn, !phases.isActive(turn) else { return }
            streamingText = ""
            currentAssistantMessageID = nil
            currentAssistantTurn = nil
            appState.isLoading = false
        }
    }
}
