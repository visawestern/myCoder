import SwiftUI
import AppKit

import MyCoderServices

extension ChatPanelView {
    /// One non-streaming ACP turn. Returns `true` when an ACP client handled
    /// the request, `false` when the turn must continue down the serve path.
    /// - Input: маршрут, провайдеры, id сообщения, текст, вложения, режим и таймлайн композитора.
    /// - Output: Bool
    /// - What: One non-streaming ACP turn. Returns `true` when an ACP client handled the request, `false` when the turn must continue down the serve path.
    /// - Dependencies: `SendRoute`, `LocalProviderConfig`, `FileInfo`, `ClipboardImage`, `AgentMode`, `ExternalAgentReply.acp`, `runExternalAgentTurn`
    package func runACPDirectTurn(
        route: SendRoute,
        localProviders: [LocalProviderConfig],
        assistantID: String,
        turn: TurnPhaseCenter.Turn,
        modelText: String,
        files: [FileInfo],
        images: [ClipboardImage],
        agentModeOverride: AgentMode?,
        text: String,
        userTimeline: TurnTimeline
    ) async throws -> Bool {
        // ── ACP provider branch ──────────────────────────────
        // Custom ACP providers (custom.type == .acp) and auto-detected
        // local ACP providers both land here via the resolver's `.acp`
        // route. The old code only handled the custom case, so a detected
        // ACP provider fell through into the serve branch and never sent.
        let acpClient: ACPClient?
        if case .acp = route,
           let local = localProviders.first(where: { $0.id == appState.selectedProviderID && $0.isEnabled }) {
            acpClient = ACPClient(baseURLString: local.apiBaseURL)
        } else {
            acpClient = appState.isSelectedACPProvider ? appState.acpClient : nil
        }
        if let acpClient = acpClient {
            // Build ACP request messages from user text + files
            let acpMessages = buildACPMessages(text: modelText, files: files, images: images)
            let acpAgent = SessionSendLogic.sendMode(for: agentModeOverride ?? appState.agentMode)
            let acpVariant = appState.selectedVariant.isEmpty ? nil : appState.selectedVariant

            // Non-streaming send via ACP client (E06: parameters must
            // actually reach the ACP model, they used to be dropped).
            // Empty responses are transient: retry before surfacing.
            // Ход идёт через общий движок (книга, п. 2.2): здесь только
            // протокол ACP — запрос и перевод ответа в `ExternalAgentReply`.
            let retrySessionID = turn.sessionID
            let retrySignal = appState.environment.turnPhases.retrySignal(for: turn)
            let providerID = appState.selectedProviderID.isEmpty ? "acp" : appState.selectedProviderID
            let result: (reply: ExternalAgentReply, state: DirectTurnEngineState)
            do {
                result = try await runExternalAgentTurn(
                    assistantID: assistantID, sessionID: retrySessionID, turn: turn, userTimeline: userTimeline
                ) { [self] in
                    try await ExternalAgentReply.acp(
                        client: acpClient, messages: acpMessages, model: appState.selectedModel,
                        agent: acpAgent, variant: acpVariant,
                        parameters: ModelParameterResolver.parameters(for: appState.effectiveSelectedModel()),
                        providerID: providerID, retryNow: retrySignal,
                        onRetry: { notice in self.publishProviderRetry(notice, sessionID: retrySessionID) })
                }
            } catch {
                // The engine recorded the interrupted stage. The existing caller
                // still handles the error UI, with the same scoped turn identity.
                await recordDirectTiming(userTimeline, sessionID: retrySessionID, completed: false)
                throw error
            }
            let (reply, engineState) = result

            userTimeline.beginDelivery()
            let committed = await MainActor.run { () -> Bool in
                let phases = self.appState.environment.turnPhases
                let appliedReply = self.messageStore.deliverTerminalAssistantReply(
                    for: turn, phases: phases, finish: { self.appState.endGeneration($0) }
                ) { msg in
                    msg.content = reply.text
                    // Итоговые части без reasoning: он хранится отдельным полем.
                    msg.parts = self.mergedDisplayParts(existing: msg.parts, into: AssistantTurnPartsLogic.directTimelineParts(
                        timeline: engineState.timelineParts, answer: reply.text))
                    msg.reasoning = reply.reasoning ?? ""
                    msg.usage = reply.usage
                }
                // A terminal observer can synchronously start another attempt.
                // Cleanup for the old one must not clear the successor's presentation.
                guard phases.turn(for: turn.sessionID, assistantID: turn.assistantID) == turn,
                      !phases.isActive(turn) else { return appliedReply }
                if self.currentAssistantTurn == turn {
                    self.streamingText = ""
                    self.currentAssistantMessageID = nil
                    self.currentAssistantTurn = nil
                    self.appState.isLoading = false
                }
                // Preserve the partial answer without announcing a completed task.
                guard appliedReply, !reply.wasCutByOutputLimit else { return appliedReply }
                // No session for ACP — task complete is still useful
                self.appState.notificationService.taskCompleted(
                    sessionTitle: String(text.prefix(50)),
                    sessionID: assistantID
                )
                // Успешный ответ ACP — звук завершения, если нет работающей
                // цели (запрос 2026-11-13).
                self.recordCompletion(turn)
                return appliedReply
            }
            await recordDirectTiming(userTimeline, sessionID: retrySessionID, completed: committed)
            return true
        }
        return false
    }
}
