import SwiftUI
import AppKit

extension ChatPanelView {
    /// One turn against a local `opencode serve` instance (OC-3): SSE stream
    /// with a blocking fallback, then persistence of the final text.
    /// - Input: `baseURL` — String, `headers` — [String: String], `providerID` — String, `model` — String, `assistantID` — String, `earlyPreparedSessionID` — String?, `modelText` — String
    /// - Output: нет
    /// - What: One turn against a local `opencode serve` instance (OC-3): SSE stream with a blocking fallback, then persistence of the final text.
    /// - Dependencies: `SendStatusText.waitingForResponse`, `OpenCode`, `OpenCodeServeSessionStore.shared`, `OpenCodeServeClient.retryingTurn`
    package func runOpenCodeServeDirectTurn(
        baseURL: String,
        headers: [String: String],
        providerID: String,
        model: String,
        assistantID: String,
        earlyPreparedSessionID: String?,
        modelText: String
    ) async throws {
            let chatKey = earlyPreparedSessionID ?? assistantID
            await MainActor.run {
                self.messageStore.update(id: assistantID) { msg in
                    msg.content = SendStatusText.waitingForResponse(modelID: model, providerName: "OpenCode")
                }
            }
            let sid = OpenCodeServeSessionStore.shared.sessionID(for: chatKey)
            let retrySessionID = messageStore.currentSessionID
            // Один путь с повторами (книга, п. 1.2): после принятия запроса
            // сервером ответ восстанавливается чтением, а не повторной отправкой.
            let result = try await OpenCodeServeClient.retryingTurn(
                baseURL: baseURL, headers: headers, modelID: model, text: modelText,
                providerID: providerID, sessionID: sid,
                retryNow: retryNowSignal,
                onStatus: { notice in
                    self.publishProviderRetry(notice, sessionID: retrySessionID)
                },
                onProgress: { snapshot, cards, lines in
                    await MainActor.run {
                        if let retrySessionID {
                            for line in lines { GenerationLogStore.shared.log(sessionID: retrySessionID, line) }
                        }
                        self.messageStore.update(id: assistantID) { msg in
                            guard !snapshot.isEmpty || !cards.isEmpty || !msg.toolProgress.cards.isEmpty else { return }
                            msg.content = snapshot
                            msg.toolProgress = StreamingToolProgress(displaying: cards)
                            msg.setStreaming(true)
                        }
                    }
                }
            )
            OpenCodeServeSessionStore.shared.remember(sessionID: result.sessionID, for: chatKey)
            let streamed = result.content
            let finalText = streamed
            await MainActor.run {
                self.appState.isLoading = false
                self.appState.endGeneration(sessionID: messageStore.currentSessionID)
                self.clearProviderRetry(sessionID: retrySessionID)
                self.streamingText = ""
                self.messageStore.update(id: assistantID) { msg in
                    msg.content = finalText
                    msg.isFinished = true
                    msg.setStreaming(false)
                }
                self.currentAssistantMessageID = nil
                // Успешный ответ opencode serve — звук завершения, если нет
                // работающей цели (запрос 2026-11-13).
                self.playCompletionSoundIfIdle()
            }
            return
    }
}
