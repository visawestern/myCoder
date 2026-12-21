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
        userTimeline: TurnTimeline? = nil
    ) async {
            if case MimoServeError.sessionBusy = error {
                let continuing = await MainActor.run {
                    guard self.appState.environment.turnPhases.isActive(turn) else { return false }
                    if retryCount < 3 {
                        self.appState.environment.turnPhases.move(
                            to: .retrying(attempt: retryCount + 2, at: Date().addingTimeInterval(0.5)), for: turn)
                    }
                    self.messageStore.update(id: assistantID) { msg in
                        msg.content = retryCount < 3 ? "Session busy, aborting and retrying..." : "Session busy after \(retryCount + 1) attempts, giving up."
                    }
                    self.appState.notificationService.sessionBusy()
                    return true
                }
                guard continuing else { return }
                if let sessionID = sendSessionID ?? selectedID,
                   !sessionID.isEmpty {
                    let currentPlan = SessionBusyRetryLogic.RetryPlan(
                        retryCount: retryCount,
                        sessionID: sessionID,
                        assistantMessageID: assistantID,
                        messageID: messageID
                    )
                    if let nextPlan = SessionBusyRetryLogic.nextPlan(
                        from: currentPlan,
                        isCancelled: Task.isCancelled
                    ) {
                        guard !Task.isCancelled else { return }
                        try? await appState.mimoClient.abortSession(id: sessionID)
                        guard !Task.isCancelled else { return }
                        do {
                            try await Task.sleep(nanoseconds: 500_000_000)
                        } catch {
                            return
                        }
                        guard !Task.isCancelled else { return }
                        await sendDirectly(
                            text: text,
                            files: files,
                            images: images,
                            agentModeOverride: agentModeOverride,
                            retryCount: nextPlan.retryCount,
                            retryPlan: nextPlan,
                            retryTurn: turn,
                            retryTimeline: userTimeline
                        )
                        return
                    }
                }
            }
            // P4 (ревью 2026-12-13): Stop отменяет задачу хода, и запрос к
            // Serve падает с URLError.cancelled. Это не обрыв связи: Stop уже
            // закрыл пузырь и сбросил флаги, а force-send мог начать новый
            // ход — здесь ничего не трогаем.
            if ServeTransportFailureLogic.isCancellation(error) || Task.isCancelled {
                await MainActor.run {
                    guard appState.endGeneration(turn, phase: .cancelled) else { return }
                    messageStore.setFinished(id: assistantID)
                    if currentAssistantMessageID == assistantID {
                        appState.isLoading = false
                        currentAssistantMessageID = nil
                    }
                }
                return
            }
            let isServeRoute: Bool
            if case .mimoServe = route {
                isServeRoute = true
            } else {
                isServeRoute = false
            }
            let serveDisconnected = ServeTransportFailureLogic.shouldMarkServerDisconnected(
                isServeRoute: isServeRoute,
                error: error
            )
            let userFacingError = serveDisconnected
                ? ServeTransportFailureLogic.disconnectedMessage
                : "Error: \(error.localizedDescription)"
            await MainActor.run {
                guard self.appState.endGeneration(turn, phase: .failed(reason: userFacingError)) else { return }
                if self.currentAssistantMessageID == assistantID {
                    self.appState.isLoading = false
                    self.sseClient.disconnect()
                    self.currentAssistantMessageID = nil
                }
                if serveDisconnected {
                    self.appState.serverConnected = false
                    self.appState.notificationService.serverDisconnected()
                }
                self.messageStore.update(id: assistantID) { msg in
                    msg.content = userFacingError
                    msg.isFinished = true
                    msg.setStreaming(false)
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
