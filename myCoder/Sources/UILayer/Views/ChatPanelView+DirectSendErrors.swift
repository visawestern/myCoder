import SwiftUI
import AppKit

import MyCoderServices

extension ChatPanelView {
    /// Handles a failed direct turn: busy-session retry, transport-failure
    /// bookkeeping and the user-facing error bubble. Extracted from
    /// `performDirectSend` to keep that function inside the module budget.
    /// - Input: `error` — Error, `assistantID` — String, `retryCount` — Int, `sendSessionID` — String?, `selectedID` — String?, `messageID` — String, `text` — String, `files` — [FileInfo], `images` — [ClipboardImage], `agentModeOverride` — AgentMode?, `route` — SendRoute
    /// - Output: нет
    /// - What: Handles a failed direct turn: busy-session retry, transport-failure bookkeeping and the user-facing error bubble. Extracted from `performDirectSend` to keep that function inside the module budget.
    /// - Dependencies: `FileInfo`, `ClipboardImage`, `AgentMode`, `SendRoute`, `MimoServeError.sessionBusy`, `Session`
    package func handleDirectSendError(
        _ error: Error,
        assistantID: String,
        retryCount: Int,
        turn: TurnPhaseCenter.Turn,
        sendSessionID: String?,
        selectedID: String?,
        messageID: String,
        text: String,
        files: [FileInfo],
        images: [ClipboardImage],
        agentModeOverride: AgentMode?,
        route: SendRoute,
        userTimeline: TurnTimeline? = nil, legacyServeOwner: LegacyServeRetryOwner? = nil,
        retryIO: LegacyServeRetryIO? = nil
    ) async {
        guard turn.assistantID == assistantID, turn.sessionID == sendSessionID else { return }
        if case MimoServeError.sessionBusy = error, route == .mimoServe, let owner = legacyServeOwner, owner.turn == turn {
            let handled = await handleOwnedServeBusy(owner: owner, retryCount: retryCount,
                messageID: messageID, agentModeOverride: agentModeOverride, text: text, files: files,
                images: images, userTimeline: userTimeline, retryIO: retryIO)
            if handled { return }
        }

        if ServeTransportFailureLogic.isCancellation(error) || Task.isCancelled {
            await MainActor.run {
                _ = self.commitOpenAIDirectReply(for: turn, terminal: .cancelled) { _ in }
                self.clearOpenAIDirectPresentation(for: turn)
            }
            return
        }
        let serveDisconnected = ServeTransportFailureLogic.shouldMarkServerDisconnected(
            isServeRoute: route == .mimoServe, error: error)
        let userFacingError = serveDisconnected
            ? ServeTransportFailureLogic.disconnectedMessage : "Error: \(error.localizedDescription)"
        await MainActor.run {
            let delivered = self.commitOpenAIDirectReply(for: turn, terminal: .failed(reason: userFacingError)) {
                $0.content = userFacingError
                $0.parts = [.text(userFacingError)]
            }
            guard delivered else { return }
            if self.currentAssistantTurn == turn {
                self.sseClient.disconnect()
                self.clearOpenAIDirectPresentation(for: turn)
            }
            if serveDisconnected, let client = legacyServeOwner?.source.client, self.appState.mimoClient === client {
                self.appState.serverConnected = false
                self.appState.notificationService.serverDisconnected()
            }
            self.appState.scheduleGitRefresh(sessionID: sendSessionID)
        }
    }

    /// Бросить ход, отменённый кнопкой Stop во время сборки контекста.
    ///
    /// - Input: `sendSessionID` — чат хода.
    /// - Output: `true`, если задача хода отменена: сборка контекста
    ///   закрыта, в чат добавлена заметка об остановке, вызывать модель
    ///   не нужно; иначе `false` без побочных эффектов.
    /// - What: C7 (ревью 2026-12-13). Stop во время сборки контекста
    ///   отменял задачу, но `performDirectSend` не проверял отмену: потом
    ///   добавлялся пустой пузырь ответа, снова включалась «загрузка» и
    ///   запрос всё равно уходил модели.
    /// - Dependencies: `appState`, `messageStore`, `L`.
    package func abandonCancelledTurnIfNeeded(sendSessionID: String?) async -> Bool {
        guard Task.isCancelled else { return false }
        await MainActor.run {
            appState.endContextCompilation(sessionID: sendSessionID)
            messageStore.append(
                Message(role: .system,
                        content: L.t(AppLocalizationKey.locGenerationStopped),
                        isFinished: true),
                to: sendSessionID
            )
        }
        return true
    }
}
