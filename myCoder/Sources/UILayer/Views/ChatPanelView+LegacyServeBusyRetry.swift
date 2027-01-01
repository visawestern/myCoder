import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Internal retry transport seam: the same owner must pass all admissions.
@MainActor
package struct LegacyServeRetryIO {
    let abort: (MimoServeClient, String) async throws -> Void
    let wait: () async throws -> Void
    let submit: (SessionBusyRetryLogic.RetryPlan, LegacyServeRetryOwner) async -> Void
}

extension ChatPanelView {
    /// - Input: actual busy result's retained owner and original logical request.
    /// - Output: true if the retry was submitted, retired or already superseded.
    /// - What: no retry from current global selection; deny before abort, after await, and before real preparation.
    /// - Dependencies: exact phase, saved owner, original Serve transport and existing retry limit.
    @MainActor func handleOwnedServeBusy(owner: LegacyServeRetryOwner, retryCount: Int, messageID: String,
        agentModeOverride: AgentMode?, text: String, files: [FileInfo], images: [ClipboardImage],
        userTimeline: TurnTimeline?, retryIO: LegacyServeRetryIO?) async -> Bool {
        let turn = owner.turn
        let phases = appState.environment.turnPhases
        guard phases.isActive(turn), let id = turn.sessionID, let assistant = turn.assistantID else { return true }
        let plan = SessionBusyRetryLogic.RetryPlan(retryCount: retryCount, sessionID: id,
            assistantMessageID: assistant, messageID: messageID)
        guard let next = SessionBusyRetryLogic.nextPlan(from: plan, isCancelled: Task.isCancelled) else { return false }
        guard owner.admits(next, panel: self, agentModeOverride: agentModeOverride) else {
            return retireLegacyBusyOwner(turn)
        }
        phases.move(to: .retrying(attempt: retryCount + 2, at: Date().addingTimeInterval(0.5)), for: turn)
        guard messageStore.updateLiveAssistantReply(for: turn, phases: phases, fill: {
            $0.content = "Session busy, aborting and retrying..."
        }), owner.admits(next, panel: self, agentModeOverride: agentModeOverride) else {
            return retireLegacyBusyOwner(turn)
        }
        appState.notificationService.sessionBusy()
        guard owner.admits(next, panel: self, agentModeOverride: agentModeOverride) else {
            return retireLegacyBusyOwner(turn)
        }
        do {
            if let retryIO { try await retryIO.abort(owner.source.client, id) }
            else { try await owner.source.client.abortSession(id: id) }
        } catch {
            // Existing policy treats abort as best-effort, but cancellation invalidates the retry.
            if Task.isCancelled {
                return retireLegacyBusyOwner(turn)
            }
        }
        guard owner.admits(next, panel: self, agentModeOverride: agentModeOverride) else {
            return retireLegacyBusyOwner(turn)
        }
        do {
            if let retryIO { try await retryIO.wait() }
            else { try await Task.sleep(for: .milliseconds(500)) }
        } catch {
            return retireLegacyBusyOwner(turn)
        }
        guard owner.admits(next, panel: self, agentModeOverride: agentModeOverride) else {
            return retireLegacyBusyOwner(turn)
        }
        await LegacyServeRetryOwner.$current.withValue(owner) {
            if let retryIO { await retryIO.submit(next, owner) }
            else {
                await sendDirectly(text: text, files: files, images: images, agentModeOverride: agentModeOverride,
                    retryCount: next.retryCount, retryPlan: next, retryTurn: turn, sessionID: id,
                    retryTimeline: userTimeline, capturedPredecessor: owner.scope, predecessorWasCaptured: true)
            }
        }
        // If preparation refused the exact retry, do not leave an old active shell.
        if phases.isActive(turn) { retireLegacyBusyOwner(turn) }
        return true
    }

    /// - Input: original active busy turn.
    /// - Output: only that turn's terminal local refusal.
    /// - What: never mutate another chat or invent a new human after selection/route change.
    /// - Dependencies: existing exact terminal and presentation paths.
    @MainActor @discardableResult func retireLegacyBusyOwner(_ turn: TurnPhaseCenter.Turn) -> Bool {
        let reason = "Session busy retry stopped: the original route is no longer available."
        let phase: TurnPhase = Task.isCancelled ? .cancelled : .failed(reason: reason)
        let phases = appState.environment.turnPhases
        _ = messageStore.deliverTerminalAssistantReply(for: turn, phases: phases,
            finish: { appState.endGeneration($0, phase: phase) }) {
                $0.content = reason
                $0.parts = [.text(reason)]
            }

        clearOpenAIDirectPresentation(for: turn)
        return true
    }

    /// - Input: immutable Serve source, original saved scope and exact phase owner.
    /// - Output: the same physical authorization for the initial POST and every continuation.
    /// - What: the visible chat may change, but the original storage/connection/phase cannot.
    /// - Dependencies: captured connection epoch, OrdinarySuccessorAdmission and TurnPhaseCenter.
    @MainActor func legacyServePhysicalAuthorization(source: LegacyServeRetrySource,
        turn: TurnPhaseCenter.Turn, storedOwner: LegacyServeStoredDispatchOwner) -> DirectRequestDispatch.Authorization {
        let phases = appState.environment.turnPhases
        return {
            try Task.checkCancellation()
            guard phases.isActive(turn), self.appState.environment.turnPhases === phases else {
                throw CancellationError()
            }
            guard let id = turn.sessionID, source.physicalCurrent(self.appState),
                  storedOwner.bridge === self.appState.databaseBridge, storedOwner.current(),
                  self.isSettledOrdinaryPredecessorCurrent(storedOwner.scope, sessionID: id) else {
                throw DirectRouteInvalidated()
            }
        }
    }

    /// - Input: the original prepared Serve source and active assistant.
    /// - Output: true after the exact attempt still owns the physical start.
    /// - What: setup SSE on the retained original client, not a later selected model.
    /// - Dependencies: TurnPhaseCenter, exact retry selection and notification reducer.
    @MainActor func prepareLegacyServePhysicalAttempt(source: LegacyServeRetrySource,
        turn: TurnPhaseCenter.Turn, timeline: TurnTimeline, requiresRetryOwner: Bool,
        agentModeOverride: AgentMode?, serverTurn: SessionModelTurn,
        authorize: DirectRequestDispatch.Authorization) async -> Bool {
        guard let id = turn.sessionID else { return false }
        let phases = appState.environment.turnPhases
        do { try authorize() } catch { return false }
        if requiresRetryOwner, LegacyServeRetryOwner.current?.selectionCurrent(self,
                agentModeOverride: agentModeOverride) != true { return false }
        observeUserTurnTiming(timeline, for: turn)
        messageStore.setServeThinkingPlaceholder(modelID: source.model, for: turn, phases: phases)
        await appState.environment.console.record(id, "send start model=\(source.model)")
        do { try authorize() } catch { return false }
        if requiresRetryOwner, LegacyServeRetryOwner.current?.selectionCurrent(self,
                agentModeOverride: agentModeOverride) != true { return false }
        do {
            try serverTurn.connectEvents(using: sseClient) { type, payload in
                self.handleSSEEvent(type: type, payload: payload, turn: turn, userTimeline: timeline)
            }
        } catch { return false }
        do { try authorize() } catch { return false }
        // The physical Serve caller retains this exact client until completion.
        // Explicit Stop may use it once, never the current UI-selected server.
        return phases.bindLegacyServeStopClient(source.client, for: turn)
    }
}
