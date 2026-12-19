import SwiftUI
import AppKit

extension ChatPanelView {
    /// One non-streaming ACP turn. Returns `true` when an ACP client handled
    /// the request, `false` when the turn must continue down the serve path.
    /// - Input: `route` — SendRoute, `localProviders` — [LocalProviderConfig], `assistantID` — String, `modelText` — String, `files` — [FileInfo], `images` — [ClipboardImage], `agentModeOverride` — AgentMode?, `text` — String
    /// - Output: Bool
    /// - What: One non-streaming ACP turn. Returns `true` when an ACP client handled the request, `false` when the turn must continue down the serve path.
    /// - Dependencies: `SendRoute`, `LocalProviderConfig`, `FileInfo`, `ClipboardImage`, `AgentMode`, `ACPClient`, `runExternalAgentTurn`
    package func runACPDirectTurn(
        route: SendRoute,
        localProviders: [LocalProviderConfig],
        assistantID: String,
        modelText: String,
        files: [FileInfo],
        images: [ClipboardImage],
        agentModeOverride: AgentMode?,
        text: String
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
            let retrySessionID = messageStore.currentSessionID
            let providerID = appState.selectedProviderID.isEmpty ? "acp" : appState.selectedProviderID
            let (reply, engineState) = try await runExternalAgentTurn(
                assistantID: assistantID, sessionID: retrySessionID
            ) {
                let response = try await ACPClient.retryingCompletion(
                    retryNow: retryNowSignal,
                    onStatus: { notice in
                        self.publishProviderRetry(notice, sessionID: retrySessionID)
                    },
                    onCountdown: { notice in
                        self.publishProviderRetry(notice, sessionID: retrySessionID)
                    }
                ) {
                    try await acpClient.sendChatCompletion(
                        messages: acpMessages,
                        model: appState.selectedModel,
                        agent: acpAgent,
                        variant: acpVariant,
                        parameters: ModelParameterResolver.parameters(for: appState.effectiveSelectedModel()),
                        stream: false
                    )
                }
                // Пустой ответ сюда не доходит: `retryingCompletion` повторяет
                // его и в конце бросает `ACPError.emptyResponse`.
                return ExternalAgentReply(
                    text: response.choices.first?.message.content ?? "",
                    reasoning: response.choices.first?.message.reasoning,
                    usage: response.usage.map {
                        UsageCapture(acpUsage: $0, modelID: response.model, providerID: providerID)
                    })
            }

            await MainActor.run {
                self.appState.isLoading = false
                self.appState.endGeneration(sessionID: messageStore.currentSessionID)
                self.clearProviderRetry(sessionID: retrySessionID)
                self.streamingText = ""
                self.messageStore.update(id: assistantID) { msg in
                    msg.content = reply.text
                    // Итоговые части без reasoning: он хранится отдельным полем.
                    msg.parts = self.mergedDisplayParts(existing: msg.parts, into: AssistantTurnPartsLogic.directTimelineParts(
                        timeline: engineState.timelineParts, answer: reply.text))
                    msg.reasoning = reply.reasoning ?? ""
                    msg.usage = reply.usage
                    msg.isFinished = true
                    msg.setStreaming(false)
                }
                self.currentAssistantMessageID = nil
                // No session for ACP — task complete is still useful
                self.appState.notificationService.taskCompleted(
                    sessionTitle: String(text.prefix(50)),
                    sessionID: assistantID
                )
                // Успешный ответ ACP — звук завершения, если нет работающей
                // цели (запрос 2026-11-13).
                self.playCompletionSoundIfIdle()
            }
            return true
        }
        return false
    }
}
