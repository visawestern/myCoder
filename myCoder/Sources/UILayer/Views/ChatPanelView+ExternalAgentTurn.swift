import Foundation

import MyCoderCore
import MyCoderServices

/// Исполнитель для хода внешнего агента: локально ничего не исполняет.
/// Транспорт вызовов не отдаёт, так что это страховка, а не путь.
private struct NoLocalToolsExecutor: TurnToolExecuting {
    /// - Input: вызов инструмента.
    /// - Output: отказ с причиной для модели.
    /// - What: инструменты внешнего агента исполняет сам агент.
    /// - Dependencies: нет.
    func execute(_ call: WebToolCall) async -> String {
        "error: \(call.name) is executed by the external agent, not locally."
    }
}

/// Гейт для хода внешнего агента: локальных вызовов нет, поэтому отказ.
private struct NoLocalToolsApproval: TurnApprovalGate {
    /// - Input: имя инструмента и аргументы.
    /// - Output: отказ.
    /// - What: локальные инструменты в ходе внешнего агента не исполняются.
    /// - Dependencies: нет.
    func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
        .deny(reason: "\(tool) is executed by the external agent, not locally.")
    }
}

extension ChatPanelView {
    /// Ход внешнего агента (ACP) через общий `TurnEngine`
    /// (книга, п. 2.2): фаза хода, время по этапам, текст и учёт токенов
    /// идут тем же движком и редьюсером, что и у прямого хода; в адаптере
    /// остаётся только протокол агента.
    ///
    /// - Input: id сообщения, сессия для фазы и консоли, таймлайн композитора, запрос к агенту.
    /// - Output: ответ агента и состояние хода (таймлайн для итоговых частей).
    /// - What: строит движок над `ExternalAgentTransport`, прогоняет один шаг
    ///   и применяет события; ошибку и отмену отмечает в фазе и пробрасывает.
    /// - Dependencies: `ExternalAgentTransport`, `TurnEngine`,
    ///   `reduceEngineEvent`, `TurnPhaseCenter`.
    package func runExternalAgentTurn(assistantID: String,
                                      sessionID: String?,
                                      turn: TurnPhaseCenter.Turn, model: String,
                                      userTimeline: TurnTimeline,
                                      authorizeDispatch: @escaping DirectRequestDispatch.Authorization,
                                      fetch: @escaping () async throws -> ExternalAgentReply)
        async throws -> (reply: ExternalAgentReply, state: DirectTurnEngineState) {
        let state = DirectTurnEngineState()
        let received = ExternalAgentReplyBox()
        let engine = TurnEngine(
            transport: ExternalAgentTransport {
                let reply = try await fetch()
                await MainActor.run { received.reply = reply }
                return reply
            },
            executor: NoLocalToolsExecutor(), approvals: NoLocalToolsApproval())
        // Корень проекта нужен редьюсеру только для синхронизации плана
        // после локального инструмента, а их в этом ходе нет.
        try await engine.run(
            TurnRequest(messages: [], model: model, toolMessageStyle: .text),
            maxIterations: ExternalAgentTransport.maxIterations,
            userTimeline: userTimeline
        ) { event in
            await self.reduceExternalAgentEvent(event, assistantID: assistantID, sessionID: sessionID,
                state: state, turn: turn, authorizeDispatch: authorizeDispatch)
        }
        try authorizeDispatch()
        guard let reply = received.reply else { throw CancellationError() }
        return (reply, state)
    }

    /// - Input: event and the exact still-active external request owner.
    /// - Output: existing reducer updates only while that owner remains authorized.
    /// - What: a late stale response may not become chat text or tool activity.
    /// - Dependencies: shared reducer and physical request authorization.
    @MainActor private func reduceExternalAgentEvent(_ event: TurnEvent, assistantID: String,
        sessionID: String?, state: DirectTurnEngineState, turn: TurnPhaseCenter.Turn,
        authorizeDispatch: DirectRequestDispatch.Authorization) async {
        do { try authorizeDispatch() } catch { return }
        await reduceEngineEvent(event, assistantID: assistantID, sessionID: sessionID,
            projectRoot: "", isProjectless: true, state: state, turn: turn)
    }
}

/// Ответ агента, сохранённый транспортом для итоговых полей сообщения
/// (reasoning агент отдаёт целиком, в поток событий он не идёт).
@MainActor
private final class ExternalAgentReplyBox {
    var reply: ExternalAgentReply?
}
