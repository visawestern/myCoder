import SwiftUI
import AppKit

extension ChatPanelView {
    /// - Input: сессия оцениваемого ответа.
    /// - Output: политика повторов для проверки качества и оценки цели.
    /// - What: связывает кнопку немедленного повтора и обратный отсчёт с исходным чатом.
    /// - Dependencies: RetryNowSignal, publishProviderRetry.
    package func reviewRetries(sessionID: String?, turn: TurnPhaseCenter.Turn? = nil) -> InternalReviewRetries {
        let phases = appState.environment.turnPhases
        let activeSignal: RetryNowSignal?
        if let sessionID, let turn, turn.sessionID?.utf8.elementsEqual(sessionID.utf8) == true {
            activeSignal = phases.retrySignal(for: turn)
        } else {
            activeSignal = nil
        }
        // Reviews outside an active turn keep their private polling signal;
        // no other chat's visible button may interrupt them.
        return InternalReviewRetries(retryNow: activeSignal ?? RetryNowSignal()) { notice in
            self.publishProviderRetry(notice, sessionID: sessionID)
        }
    }

    /// - Input: сессия проверки.
    /// - Output: нет.
    /// - What: снимает статус ожидания, если новый ход ещё не начался.
    /// - Dependencies: GenerationLogStore.
    package func clearReviewStatus(sessionID: String?) {
        guard let sessionID, !appState.isStreaming else { return }
        appState.environment.console.store.setStatus(sessionID: sessionID, nil)
    }

    /// The post-turn devil's-advocate review. Honest by construction: an
    /// unfinished turn, a finished plan, a missing internal model or an
    /// unparsable verdict all SKIP the gate instead of inventing a score.
    /// - Input: сессия, запрос пользователя, глубина авто-продолжений.
    /// - Output: none (заметка в чат и при необходимости авто-продолжение).
    /// - What: гейт качества по всей сессии; недоступность локальной модели
    ///   после повторов пишется в чат пользователю.
    /// - Dependencies: `AnswerQualityGateRunner`, `TurnToolEvidence`, `messageStore`.
    /// - Output: true, если гейт сам отправил продолжение: его цепочка уже
    ///   прошла собственную проверку цели, и внешний ход её не повторяет.
    @discardableResult
    package func runAnswerQualityGate(sessionID: String?, request: String, depth: Int,
                                      goalVerifyDepth: Int = 0) async -> Bool {
        guard depth < AnswerQualityGate.maxAutoContinues else { return false }
        guard let sessionID, !sessionID.isEmpty else { return false }
        // The turn must be fully finished: streaming or an unanswered plan
        // question is an unfinished turn, the gate has nothing to review.
        let turn = await MainActor.run { () -> (answer: String, toolEvidence: String, alreadyDone: String, effectiveRequest: String, acceptance: [String], projectRoot: String?)? in
            guard !appState.isStreaming,
                  appState.pendingQuestionRequest?.sessionID != sessionID else { return nil }
            let messages = messageStore.messages(in: sessionID)
            // Свежий ход обязан быть настоящим ответом (не Error:/стоп):
            // иначе гейт разбирал бы прошлую работу повторно.
            guard let lastRaw = messages.last(where: {
                $0.role == .assistant && $0.isFinished && !$0.content.isEmpty
            }), !lastRaw.content.hasPrefix("Error:"),
                  !GoalCyclePolicy.isStoppedTurn(answer: lastRaw.content) else { return nil }
            // Оценка — по всей сессии (директива владельца 2026-12-11): все
            // завершённые ответы и исполненные инструменты, не только последний.
            let finished = messages.filter {
                $0.role == .assistant && $0.isFinished && !$0.content.isEmpty
                    && !$0.content.hasPrefix("Error:")
                    && !GoalCyclePolicy.isStoppedTurn(answer: $0.content)
            }
            guard !finished.isEmpty else { return nil }
            let aggregated = AnswerQualityGate.aggregateWork(turns: finished.map { message in
                (answer: message.content,
                 evidence: TurnToolEvidence.toolsSection(parts: message.parts),
                 alreadyDone: TurnToolEvidence.successfulCallsSummary(parts: message.parts))
            })
            // Задача пользователя — первый user-ход сессии; текущий запрос —
            // последнее сообщение ЧЕЛОВЕКА. Служебное продолжение (разбор
            // прошлого раунда, «продолжай по плану») запросом не считается:
            // иначе ревьюер судил работу по собственному прошлому разбору.
            let humanMessages = messages.filter {
                $0.role == .user && !$0.content.isEmpty
                    && !AnswerQualityGate.isAutomaticContinuation($0.content)
            }
            let firstUser = humanMessages.first?.content ?? ""
            let currentHuman = humanMessages.last
            let effectiveRequest = AnswerQualityGate.effectiveRequest(
                firstUser: firstUser, current: currentHuman?.content ?? request)
            // Критерии приёмки — те, что внутренняя модель задала ДО работы
            // по этому запросу (секция пака его хода).
            let acceptance = currentHuman?.parts.flatMap { part -> [String] in
                guard case .compiledContext(let audit) = part else { return [] }
                return TurnContextCompiler.acceptanceCriteria(inAudit: audit)
            } ?? []
            return (aggregated.answer, aggregated.evidence, aggregated.alreadyDone,
                    effectiveRequest, acceptance, appState.selectedWorkspace?.path)
        }
        guard let turn else { return false }
        let planItems = turn.projectRoot.map { PlanTodoBridge.planItems(projectPath: $0) } ?? []
        // Оркестратор (режим контекста 2026-12-05) разбирает КАЖДЫЙ ответ,
        // даже когда плана в проекте нет: проверять надо само задание, а не
        // только пункты чек-листа. Обычный ход по-прежнему пропускает гейт
        // при закрытом/пустом плане.
        let orchestrated = await MainActor.run { appState.runsDevilsAdvocate }
        guard orchestrated || !AnswerQualityGate.planIsComplete(items: planItems) else { return false }

        // В оркестраторе внутренняя модель сама ведёт ход до выполнения
        // задания: отдельной команды «не останавливайся» не требуется.
        let noStopOrdered = NoStopOrderStore.isOrdered(sessionID: sessionID) || orchestrated
        let outcome = await AnswerQualityGateRunner.evaluate(
            request: turn.effectiveRequest,
            answer: turn.answer,
            planItems: planItems,
            noStopOrdered: noStopOrdered,
            reviewWithoutPlan: orchestrated,
            toolEvidence: turn.toolEvidence,
            alreadyDone: turn.alreadyDone,
            acceptance: turn.acceptance,
            previousScore: QualityGateRoundStore.previousScore(sessionID: sessionID, depth: depth),
            retries: reviewRetries(sessionID: sessionID)
        )
        clearReviewStatus(sessionID: sessionID)
        guard !Task.isCancelled else { return true }
        // Локальная модель молчала все повторы: честно пишем в чат
        // пользователю (не модели) — оценки не было, работа не оценивалась.
        if outcome.localModelUnavailable {
            await MainActor.run {
                let note = AnswerQualityGate.localModelUnavailableNote()
                appState.environment.console.store.log(sessionID: sessionID, note)
                messageStore.append(
                    Message(id: UUID().uuidString, role: .system,
                            content: note,
                            isStreaming: false),
                    to: sessionID
                )
            }
        }
        if let verdict = outcome.verdict {
            QualityGateRoundStore.record(score: verdict.score, sessionID: sessionID)
            let note = AnswerQualityGate.note(for: verdict, decision: outcome.decision)
            await MainActor.run {
                messageStore.append(
                    Message(id: UUID().uuidString, role: .system, content: note, isStreaming: false),
                    to: sessionID
                )
            }
        }
        if case .continueTurn(let feedback) = outcome.decision {
            await sendDirectly(
                text: feedback,
                files: [],
                agentModeOverride: nil,
                sessionID: sessionID,
                qualityGateDepth: depth + 1,
                goalVerifyDepth: goalVerifyDepth
            )
            return true
        }
        return false
    }
}
