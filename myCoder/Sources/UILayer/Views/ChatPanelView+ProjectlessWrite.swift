import SwiftUI
import AppKit

/// UI side of the project-less write gate.
///
/// Input: a suggested project folder name and the chat that attempted the
/// write. Output: the persisted project root, or nil when no binding was made.
///
/// Purpose: a chat without a project must not write into the home folder. The
/// user is asked to select a project folder; the current chat is bound in
/// place only when storage commits. `ProjectlessWriteLogic` owns the refusal
/// text if the binding cannot be made.
///
/// Dependencies: `AppState` (project creation + chat selection), `MessageStore`
/// (notice), `TurnNoticeBuilder` and `SheetModalSupport`.
extension ChatPanelView {

    /// Сколько ждём ответа пользователя на промпт создания проекта.
    /// Раньше стоял `runModal()` без таймаута: висящий диалог останавливал
    /// главный поток и все API-вызовы (owner 2026-12-08, скриншот зависания).
    package static let projectlessPromptTimeoutSeconds: TimeInterval = 180

    /// Asks for a project folder and binds the CURRENT chat to it — the chat
    /// is upgraded in place (same model, history, title), never replaced by a
    /// new chat. The model sees the notice and continues working there.
    ///
    /// Презентация — неблокирующий sheet с таймаутом и отменой по Stop:
    /// главный поток (а значит API и остальные чаты) не останавливается,
    /// пока окно открыто.
    ///
    /// - Parameters:
    ///   - suggestedName: folder name derived from the requested file.
    ///   - sessionID: chat whose turn triggered the write and must still be selected.
    /// - Returns: the persisted project root, or nil on cancellation, timeout, stale selection, or refusal.
    @MainActor
    /// - Input: `suggestedName` — String, `sessionID` — String?
    /// - Output: String?
    /// - What: Asks for a project folder and binds the CURRENT chat to it — the chat is upgraded in place (same model, history, title), never replaced by a new chat. The model sees the notice and continues working there.
    /// - Dependencies: `NSAlert`, `AppLocalizationKey.locProjectlessWriteTitle`, `AppLocalizationKey.locProjectlessWriteBody`, `AppLocalizationKey.locProjectlessWriteCreate`, `AppLocalizationKey.locCancel`, `SheetModalSupport.alert`
    package func promptCreateProjectForFileWrite(suggestedName: String,
                                         sessionID: String?) async -> String? {
        guard let sessionID, appState.selectedSession?.id == sessionID, !Task.isCancelled else { return nil }
        let generation = appState.presentation.projectlessBindingSelectionGeneration
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L.t(AppLocalizationKey.locProjectlessWriteTitle)
        alert.informativeText = L.t(AppLocalizationKey.locProjectlessWriteBody)
        alert.addButton(withTitle: L.t(AppLocalizationKey.locProjectlessWriteCreate))
        alert.addButton(withTitle: L.t(AppLocalizationKey.locCancel))
        guard await SheetModalSupport.alert(
            alert, timeoutSeconds: Self.projectlessPromptTimeoutSeconds) == .alertFirstButtonReturn,
              appState.isCurrentProjectlessBindingSelection(sessionID: sessionID, generation: generation) else { return nil }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L.t(AppLocalizationKey.locProjectlessWriteCreate)
        panel.message = L.t(AppLocalizationKey.locProjectlessWriteFolder)
        panel.nameFieldStringValue = suggestedName
        guard await SheetModalSupport.panel(
            panel, timeoutSeconds: Self.projectlessPromptTimeoutSeconds) == .OK, let url = panel.url,
              appState.isCurrentProjectlessBindingSelection(sessionID: sessionID, generation: generation) else { return nil }

        guard let path = appState.bindProjectlessSessionToProject(
            sessionID: sessionID, path: url.path, generation: generation
        ) else {
            guard appState.isCurrentProjectlessBindingSelection(sessionID: sessionID, generation: generation) else { return nil }
            let error = L.t("Could not save this chat’s project binding. Try again.")
            messageStore.append(TurnNoticeBuilder.warningNotice(error), to: sessionID)
            return nil
        }
        let notice = L.t(AppLocalizationKey.locProjectReboundNotice, path)
        messageStore.append(TurnNoticeBuilder.warningNotice(notice), to: sessionID)
        return path
    }
}
