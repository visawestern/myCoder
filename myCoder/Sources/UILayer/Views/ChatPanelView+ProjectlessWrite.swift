import SwiftUI
import AppKit
import MyCoderStorage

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
@MainActor
package final class PendingProjectSelection {
    var path: String?
    var generation: UUID?
    var storageGeneration: DatabaseStartupReadReceipt?
    private(set) var firstWrittenFile: URL?

    /// - Input: actual file URL returned by the exclusive write.
    /// - Output: none; retains only the first file in the selected root.
    /// - What: distinguish selecting a folder from successfully creating a file there.
    /// - Dependencies: URL, exact selected root.
    func recordFirstWrite(_ url: URL) {
        guard firstWrittenFile == nil, let path,
              url.deletingLastPathComponent().path.utf8.elementsEqual(path.utf8) else { return }
        firstWrittenFile = url
    }
}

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
    /// - Returns: the selected, not yet bound project root, or nil on refusal.
    @MainActor
    /// - Input: suggested root name, original session and pending selection.
    /// - Output: selected root or nil.
    /// - What: obtain a current folder selection without binding or claiming a write.
    /// - Dependencies: `NSAlert`, `AppLocalizationKey.locProjectlessWriteTitle`, `AppLocalizationKey.locProjectlessWriteBody`, `AppLocalizationKey.locProjectlessWriteCreate`, `AppLocalizationKey.locCancel`, `SheetModalSupport.alert`
    package func promptCreateProjectForFileWrite(suggestedName: String,
                                         sessionID: String?, pending: PendingProjectSelection) async -> String? {
        guard let sessionID, let storage = appState.databaseBridge.db.startupReadReceipt else { return nil }
        let generation = appState.presentation.projectlessBindingSelectionGeneration
        guard appState.isCurrentProjectlessBindingSelection(sessionID: sessionID, generation: generation) else {
            return nil
        }
        if let path = pending.path {
            return isCurrentProjectlessWriteSelection(sessionID: sessionID, root: path, pending: pending) ? path : nil
        }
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

        pending.path = url.resolvingSymlinksInPath().path
        pending.generation = generation
        pending.storageGeneration = storage
        guard let path = pending.path,
              isCurrentProjectlessWriteSelection(sessionID: sessionID, root: path, pending: pending) else { return nil }
        return path
    }

    /// - Input: original chat, selected root and picker visit.
    /// - Output: true only while UI selection and exact persisted standalone ownership agree.
    /// - What: permits the caller's synchronous physical write or a later guarded binding.
    /// - Dependencies: app selection generation, DatabaseManager.readOrdinaryHistoryScope.
    @MainActor func isCurrentProjectlessWriteSelection(sessionID: String?, root: String,
                                                     pending: PendingProjectSelection) -> Bool {
        guard let sessionID, let generation = pending.generation, let storage = pending.storageGeneration,
              pending.path?.utf8.elementsEqual(root.utf8) == true,
              appState.isCurrentProjectlessBindingSelection(sessionID: sessionID, generation: generation),
              let selected = appState.selectedSession else { return false }
        do {
            let scope = try appState.databaseBridge.db.readOrdinaryHistoryScope(
                sessionID: sessionID, expectedDirectory: selected.directory, expectedGeneration: storage)
            return scope.owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
        } catch { return false }
    }

    /// - Input: original session, selected directory and selection generation.
    /// - Output: registered path or nil.
    /// - What: bind only after the current wire receipt has been settled.
    /// - Dependencies: AppState, MessageStore.
    @MainActor @discardableResult
    func commitSelectedProject(_ sessionID: String, url: URL, generation: UUID) -> String? {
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
