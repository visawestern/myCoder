import Foundation
import MyCoderCore
import MyCoderStorage

/// Each environment owns its unattended turns. There is no selection or
/// mounted view to consult after dispatch, even when another chat opens.
@MainActor
package final class HeadlessDirectTurns {
    package final class Receipt {
        package let assistantID = UUID().uuidString
        package fileprivate(set) var error: String?
        fileprivate var text = ""
        fileprivate var usage: UsageCapture?
    }

    private var jobs: [String: Task<Void, Never>] = [:]

    /// - Input: Session identifier.
    /// - Output: Whether this session has an outstanding API request.
    /// - What: Prevents a second writer while cancellation drains.
    /// - Dependencies: Task.
    package func isRunning(_ sessionID: String) -> Bool { jobs[sessionID] != nil }

    /// - Input: The chat to stop.
    /// - Output: Whether this service owns the request.
    /// - What: Cancels just that chat and lets the engine drain any pending work.
    /// - Dependencies: Task.
    @discardableResult
    package func stop(_ sessionID: String) -> Bool {
        guard let job = jobs[sessionID] else { return false }
        job.cancel()
        return true
    }

    /// - Input: Immutable chat, prompt and transport selected by the API server.
    /// - Output: Exact assistant identity or nil if the session cannot accept a turn.
    /// - What: Starts one text-only turn without granting tool permissions to a background client.
    /// - Dependencies: DatabaseBridge, ChatHistoryBuilder, TurnPhaseCenter, DirectTurnService.
    package func start(sessionID: String, model: String, message: String, systemPrompt: String?,
                       bridge: DatabaseBridge, phases: TurnPhaseCenter,
                       transport: @MainActor (TurnPhaseCenter.Turn) -> any ChatTransport) -> Receipt? {
        guard !Task.isCancelled, !sessionID.isEmpty, !model.isEmpty, !isRunning(sessionID),
              phases.phase(for: sessionID)?.isActive != true else { return nil }
        let user = Message(role: .user, content: message, isFinished: true)
        let history = bridge.loadMessages(sessionId: sessionID)
        guard !Task.isCancelled, !isRunning(sessionID),
              phases.phase(for: sessionID)?.isActive != true else { return nil }
        let receipt = Receipt()
        let turn = phases.begin(sessionID: sessionID, assistantID: receipt.assistantID)
        // Publishing the phase is synchronous: a subscriber can retire the
        // attempt or cancel this request before its first history write.
        guard phases.isActive(turn), !Task.isCancelled else {
            phases.move(to: .cancelled, for: turn)
            return nil
        }
        guard bridge.saveMessageReportingFailure(user, sessionId: sessionID) else {
            phases.move(to: .failed(reason: "Could not save user message"), for: turn)
            return nil
        }
        let compacted = ConversationCompactionLogic.historyForModel(history + [user])
        let prior = DirectHistorySelectionLogic.priorTurns(from: compacted, currentUserMessageID: user.id)
        let messages = ChatHistoryBuilder.messages(
            systemPrompt: systemPrompt, priorTurns: prior.map {
                ChatHistoryBuilder.Turn(role: $0.role == .assistant ? "assistant" : "user",
                                        content: $0.content, isFinished: $0.isFinished)
            }, userText: message)
        let stream = transport(turn)
        jobs[sessionID] = Task {
            defer { jobs[sessionID] = nil }
            var terminal = TurnPhase.finished
            do {
                try Task.checkCancellation()
                let result = try await DirectTurnService.run(
                    messages: messages, model: model, transport: stream,
                    sessionID: sessionID, phases: phases, turn: turn
                ) { event in
                    await MainActor.run {
                        guard phases.isActive(turn), !Task.isCancelled else { return }
                        if case .finished = event { return }
                        guard phases.receive(event, for: turn) else { return }
                        switch event {
                        case .text(let text): receipt.text = text
                        case .usage(let usage): receipt.usage = usage
                        default: break
                        }
                    }
                }
                try Task.checkCancellation()
                if result != .finalAnswer { receipt.error = "Model did not provide a complete answer" }
            } catch {
                receipt.error = Task.isCancelled || error is CancellationError
                    ? "Turn cancelled" : "Direct API request failed"
            }
            guard phases.isActive(turn) else {
                receipt.error = "Turn no longer active"
                return
            }
            let text = ToolProtocolStripping.visibleText(from: receipt.text)
            if text.isEmpty && receipt.error == nil { receipt.error = "Empty model response" }
            let reply = Message(id: receipt.assistantID, role: .assistant,
                                content: receipt.error ?? text, isFinished: true, usage: receipt.usage)
            if !bridge.saveMessageReportingFailure(reply, sessionId: sessionID) {
                receipt.error = "Could not save assistant response"
            }
            if let error = receipt.error {
                terminal = Task.isCancelled ? .cancelled : .failed(reason: error)
            }
            phases.move(to: terminal, for: turn)
        }
        return receipt
    }
}
