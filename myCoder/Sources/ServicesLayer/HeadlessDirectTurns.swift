import Foundation
import MyCoderCore
import MyCoderStorage

/// Each environment owns its unattended turns. There is no selection or
/// mounted view to consult after dispatch, even when another chat opens.
@MainActor
package final class HeadlessDirectTurns {
    /// Polling can match the immutable row ID off-main; the mutable result
    /// stays on the same actor as event delivery and the database write.
    @MainActor
    package final class Receipt {
        package nonisolated let assistantID = UUID().uuidString
        package fileprivate(set) var error: String?
        fileprivate var text = ""
        fileprivate var usage: UsageCapture?
    }

    private enum Job {
        case preparing(stopRequested: Bool)
        case running(Task<Void, Never>)
    }

    private var jobs: [String: Job] = [:]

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
        switch job {
        case .preparing: jobs[sessionID] = .preparing(stopRequested: true)
        case .running(let task): task.cancel()
        }
        return true
    }

    /// - Input: Immutable chat, prompt and transport selected by the API server.
    /// - Output: Exact assistant identity or nil if the session cannot accept a turn.
    /// - What: Starts one text-only turn without granting tool permissions to a background client.
    /// - Dependencies: DatabaseBridge, ChatHistoryBuilder, TurnPhaseCenter, DirectTurnService.
    package func start(sessionID: String, model: String, message: String, systemPrompt: String?,
                       bridge: DatabaseBridge, phases: TurnPhaseCenter,
                       transport: @MainActor (TurnPhaseCenter.Turn) -> any ChatTransport) -> Receipt? {
        startGuidanceAware(sessionID: sessionID, model: model, message: message, systemPrompt: systemPrompt,
            bridge: bridge, phases: phases, guidanceRoute: nil) { turn, _ in transport(turn) }
    }

    /// - Input: actual API target and optional admitted single direct text-only route identity.
    /// - Output: the existing headless receipt, or refusal before provider dispatch.
    /// - What: bind optional guidance to the actual API-authored user row and real reserved phase.
    /// - Dependencies: bounded headless saved-owner witness and unchanged no-tool engine.
    package func startGuidanceAware(sessionID: String, model: String, message: String, systemPrompt: String?,
        bridge: DatabaseBridge, phases: TurnPhaseCenter, guidanceRoute: TaskGuidanceOwnerReceipt.RouteIdentity?,
        transport: @MainActor (TurnPhaseCenter.Turn, HeadlessTaskGuidance.Prepared?) -> any ChatTransport) -> Receipt? {
        guard !Task.isCancelled, !sessionID.isEmpty, !model.isEmpty, !isRunning(sessionID),
              phases.phase(for: sessionID)?.isActive != true else { return nil }
        let userID = UUID().uuidString
        let pending: HeadlessTaskGuidance.Pending?
        do {
            pending = try guidanceRoute.map { try HeadlessTaskGuidance.capture(bridge: bridge, sessionID: sessionID,
                model: model, userID: userID, prompt: message, route: $0) }
        } catch { return nil }
        let user = Message(id: userID, role: .user, content: message, isFinished: true)
        let history = bridge.loadMessages(sessionId: sessionID)
        guard !Task.isCancelled, !isRunning(sessionID),
              phases.phase(for: sessionID)?.isActive != true else { return nil }
        // Phase observers run synchronously. Reserve this chat first so Stop
        // can reach it and a reentrant start cannot take it before the Task exists.
        jobs[sessionID] = .preparing(stopRequested: false)
        defer {
            if case .preparing = jobs[sessionID] { jobs[sessionID] = nil }
        }
        let receipt = Receipt()
        let turn = phases.begin(sessionID: sessionID, assistantID: receipt.assistantID)
        guard case .preparing(stopRequested: false) = jobs[sessionID],
              phases.isActive(turn), !Task.isCancelled else {
            phases.move(to: .cancelled, for: turn)
            return nil
        }
        let prepared: HeadlessTaskGuidance.Prepared?
        switch saveAndPrepare(user, sessionID: sessionID, pending: pending, bridge: bridge,
                              turn: turn, phases: phases, systemPrompt: systemPrompt) {
        case .ready(let value): prepared = value
        case .cancelled:
            phases.move(to: .cancelled, for: turn)
            return nil
        case .failed(let reason):
            phases.move(to: .failed(reason: reason), for: turn)
            return nil
        }
        let compacted = ConversationCompactionLogic.historyForModel(history + [user])
        let prior = DirectHistorySelectionLogic.priorTurns(from: compacted, currentUserMessageID: user.id)
        let messages = ChatHistoryBuilder.messages(
            systemPrompt: prepared?.systemPrompt ?? systemPrompt, priorTurns: prior.map {
                ChatHistoryBuilder.Turn(role: $0.role == .assistant ? "assistant" : "user",
                                        content: $0.content, isFinished: $0.isFinished)
            }, userText: message)
        let stream = transport(turn, prepared)
        let task = Task {
            defer { jobs[sessionID] = nil }
            await runJob(messages: messages, model: model, stream: stream, sessionID: sessionID,
                receipt: receipt, bridge: bridge, phases: phases, turn: turn, guidance: prepared)
        }
        // The synchronous transport factory can also observe Stop. Preserve
        // the already-written user row and settle via the usual cancellation path.
        if case .preparing(stopRequested: true) = jobs[sessionID] { task.cancel() }
        jobs[sessionID] = .running(task)
        return receipt
    }
    private enum SavedPreparation {
        case ready(HeadlessTaskGuidance.Prepared?)
        case cancelled
        case failed(String)
    }

    /// - Input: actual API user, retained optional no-tool witness and exact live phase.
    /// - Output: the unchanged legacy save or bound genuine headless receipt, or a local failure reason.
    /// - What: prove the saved session before write and original physical human immediately after it.
    /// - Dependencies: existing user persistence and bounded headless observation.
    private func saveAndPrepare(_ user: Message, sessionID: String, pending: HeadlessTaskGuidance.Pending?,
        bridge: DatabaseBridge, turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter, systemPrompt: String?)
        -> SavedPreparation {
        guard !Task.isCancelled, phases.isActive(turn) else { return .cancelled }
        if let pending {
            do {
                return try .ready(pending.saveAndPrepare(bridge: bridge, turn: turn, phases: phases, ownerRules: systemPrompt))
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed("Could not verify headless request")
            }
        }
        guard bridge.saveMessageReportingFailure(user, sessionId: sessionID)
        else { return .failed("Could not save user message") }
        return .ready(nil)
    }

    /// - Input: admitted existing request, no-tool transport and precise output owner.
    /// - Output: one settled response or explicit error.
    /// - What: preserve cancellation and phase reduction; the guided path checks ownership before any transport.
    /// - Dependencies: DirectTurnService, bounded headless source admission and existing phase reducer.
    private func runJob(messages: [DirectChatMessage], model: String, stream: any ChatTransport, sessionID: String,
        receipt: Receipt, bridge: DatabaseBridge, phases: TurnPhaseCenter, turn: TurnPhaseCenter.Turn,
        guidance: HeadlessTaskGuidance.Prepared?) async {
        do {
            try Task.checkCancellation()
            try guidance?.admit(bridge: bridge, turn: turn, phases: phases)
            let result = try await DirectTurnService.run(messages: messages, model: model, transport: stream,
                sessionID: sessionID, phases: phases, turn: turn) { event in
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
        settle(receipt: receipt, bridge: bridge, sessionID: sessionID, phases: phases, turn: turn, guidance: guidance)
    }

    /// - Input: original reply receipt and actual live phase/owner after the existing request.
    /// - Output: ordinary local terminal write and phase, or explicit stale-owner refusal.
    /// - What: a guided stale source cannot write its assistant into a replacement chat; Stop may still settle its current owner.
    /// - Dependencies: exact phase center and DatabaseBridge terminal persistence.
    private func settle(receipt: Receipt, bridge: DatabaseBridge, sessionID: String, phases: TurnPhaseCenter,
        turn: TurnPhaseCenter.Turn, guidance: HeadlessTaskGuidance.Prepared?) {
        guard phases.isActive(turn) else {
            receipt.error = "Turn no longer active"
            return
        }
        let text = ToolProtocolStripping.visibleText(from: receipt.text)
        if text.isEmpty && receipt.error == nil { receipt.error = "Empty model response" }
        let reply = Message(id: receipt.assistantID, role: .assistant,
            content: receipt.error ?? text, isFinished: true, usage: receipt.usage)
        if let guidance {
            do {
                try guidance.commitReply(bridge: bridge, turn: turn, phases: phases, reply: reply)
            } catch {
                receipt.error = "Headless chat changed"
                phases.move(to: Task.isCancelled ? .cancelled : .failed(reason: "Headless chat changed"), for: turn)
                return
            }
        } else if !bridge.saveMessageReportingFailure(reply, sessionId: sessionID) {
            receipt.error = "Could not save assistant response"
        }
        let terminal: TurnPhase
        if let error = receipt.error {
            terminal = Task.isCancelled ? .cancelled : .failed(reason: error)
        } else {
            terminal = .finished
        }
        phases.move(to: terminal, for: turn)
    }

}
