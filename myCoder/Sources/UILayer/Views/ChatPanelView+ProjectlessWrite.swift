import SwiftUI
import AppKit

/// UI side of the project-less write gate.
///
/// Input: a suggested project folder name and the chat that attempted the
/// write. Output: the created project root, or nil when the user declined.
///
/// Purpose: a chat without a project must not write into the home folder. The
/// user is asked to create a project in a separate folder; on confirmation the
/// project is registered, a new chat is opened there, and the current turn
/// stops with a visible notice. The tool itself is never executed by the old
/// chat — `ProjectlessWriteLogic` owns the refusal text.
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
    ///   - sessionID: chat whose turn triggered the write; the notice is
    ///     written there even if the user already switched chats.
    /// - Returns: the project root, or nil when the user cancelled/timed out.
    @MainActor
    /// - Input: `suggestedName` — String, `sessionID` — String?
    /// - Output: String?
    /// - What: Asks for a project folder and binds the CURRENT chat to it — the chat is upgraded in place (same model, history, title), never replaced by a new chat. The model sees the notice and continues working there.
    /// - Dependencies: `NSAlert`, `AppLocalizationKey.locProjectlessWriteTitle`, `AppLocalizationKey.locProjectlessWriteBody`, `AppLocalizationKey.locProjectlessWriteCreate`, `AppLocalizationKey.locCancel`, `SheetModalSupport.alert`
    package func promptCreateProjectForFileWrite(suggestedName: String,
                                         sessionID: String?) async -> String? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L.t(AppLocalizationKey.locProjectlessWriteTitle)
        alert.informativeText = L.t(AppLocalizationKey.locProjectlessWriteBody)
        alert.addButton(withTitle: L.t(AppLocalizationKey.locProjectlessWriteCreate))
        alert.addButton(withTitle: L.t(AppLocalizationKey.locCancel))
        guard await SheetModalSupport.alert(
            alert, timeoutSeconds: Self.projectlessPromptTimeoutSeconds) == .alertFirstButtonReturn else { return nil }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L.t(AppLocalizationKey.locProjectlessWriteCreate)
        panel.message = L.t(AppLocalizationKey.locProjectlessWriteFolder)
        panel.nameFieldStringValue = suggestedName
        guard await SheetModalSupport.panel(
            panel, timeoutSeconds: Self.projectlessPromptTimeoutSeconds) == .OK, let url = panel.url else { return nil }

        let path = url.path
        // Апгрейд текущего чата до проекта: тот же чат продолжает работать в
        // папке проекта (директива 2026-11-13).
        appState.bindSessionToProject(sessionID: sessionID, path: path)
        let notice = L.t(AppLocalizationKey.locProjectReboundNotice, path)
        messageStore.append(TurnNoticeBuilder.warningNotice(notice), to: sessionID)
        return path
    }
}
