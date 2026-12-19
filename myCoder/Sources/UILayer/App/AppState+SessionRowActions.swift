import Foundation
import AppKit
import UniformTypeIdentifiers

/// Действия над строкой чата: переименование, удаление, экспорт расшифровки.
extension AppState {
    /// Rename a chat from the sidebar or a tab's context menu. Updates the
    /// owning store first and every in-memory cache only after the DB write
    /// succeeds, so the UI can never show a title that was not persisted.
    @MainActor
    /// - Input: `id` — String, `title` — String
    /// - Output: нет
    /// - What: Rename a chat from the sidebar or a tab's context menu. Updates the owning store first and every in-memory cache only after the DB write succeeds, so the UI can never show a title that was not persisted.
    /// - Dependencies: `Could`, `SidebarSessionRenameLogic.renaming`
    package func renameSessionInDatabaseUI(id: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard db.renameSession(id: id, title: trimmed) else {
            shellActionNotice = "Could not rename the chat — it is no longer in the database."
            shellActionNoticeTone = .error
            return
        }
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index].title = trimmed
        }
        if selectedSession?.id == id {
            selectedSession?.title = trimmed
        }
        // Заголовок виден и вне текущего проекта: сайдбар держит свои кэши,
        // а вкладки в строке заголовка — свои копии заголовка.
        sidebarProjectSessions = SidebarSessionRenameLogic.renaming(
            id: id, title: trimmed, in: sidebarProjectSessions)
        sidebarProjectlessSessions = SidebarSessionRenameLogic.renaming(
            id: id, title: trimmed, in: sidebarProjectlessSessions)
        if let index = openChatTabs.firstIndex(where: { $0.id == id }),
           openChatTabs[index].title != trimmed {
            openChatTabs[index].title = trimmed
            persistChatTabs()
        }
    }

    /// Hard-delete a chat from the sidebar. Dependent rows (messages, parts,
    /// tool calls) are removed explicitly in the DB; the in-memory list is
    /// updated only after a successful delete.
    @MainActor
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Hard-delete a chat from the sidebar. Dependent rows (messages, parts, tool calls) are removed explicitly in the DB; the in-memory list is updated only after a successful delete.
    /// - Dependencies: `ModelRouteJournalStore`, `ModelRoutingStore`, `ProjectTodoStore.dropSessionTable`
    package func deleteSessionInDatabaseUI(id: String) {
        guard db.deleteSession(id: id) else { return }
        // The sidebar tree renders its own caches, so removing the chat from
        // `sessions` alone left a dead row that opened an empty chat.
        removeSessionFromInMemoryState(id: id)
        // M1: the deleted chat's routing evidence and chat-level override must
        // not outlive it — clear both, and drop the panel's journal view if it
        // was showing exactly this chat's nodes.
        ModelRouteJournalStore().clear(sessionID: id)
        ModelRoutingStore().clearChat(sessionID: id)
        // Чеклист чата без проекта живёт в своей таблице `session:<id>`.
        ProjectTodoStore.dropSessionTable(sessionID: id)
        if modelRouteJournal.contains(where: { $0.sessionID == id }) {
            modelRouteJournal = []
        }
    }

    /// Title for a chat that may live outside the currently loaded project:
    /// in-memory list first, then the sidebar caches, then nil.
    /// - Input: `sessionId` — String
    /// - Output: String?
    /// - What: Title for a chat that may live outside the currently loaded project: in-memory list first, then the sidebar caches, then nil.
    /// - Dependencies: нет
    private func transcriptTitle(for sessionId: String) -> String? {
        if let session = sessions.first(where: { $0.id == sessionId }) { return session.title }
        if let session = sidebarKnownSessions.first(where: { $0.id == sessionId }) { return session.title }
        return nil
    }

    /// Full transcript (Markdown) for Share/Export, read from the store that
    /// owns the session. Uses the FULL message load (with tool results), so
    /// exported transcripts contain complete tool outputs.
    ///
    /// Чаты из других проектов, которых нет в памяти, тоже экспортируются:
    /// заголовок берётся из кэшей сайдбара либо из сохранённого заголовка
    /// вкладки (`fallbackTitle`).
    /// - Input: `sessionId` — String, `fallbackTitle` — String?
    /// - Output: String?
    /// - What: Full transcript (Markdown) for Share/Export, read from the store that owns the session. Uses the FULL message load (with tool results), so exported transcripts contain complete tool outputs.
    /// - Dependencies: `SessionTranscriptLogic.markdown`, `Chat`
    package func sessionTranscriptMarkdown(sessionId: String, fallbackTitle: String? = nil) -> String? {
        let knownTitle = transcriptTitle(for: sessionId)
            ?? fallbackTitle
            ?? openChatTabs.first(where: { $0.id == sessionId })?.title
        let messages = databaseBridge.loadMessageTailFull(sessionId: sessionId, take: nil)
        // Чат не найден ни в одном кэше и сообщений нет — экспортировать нечего.
        if knownTitle == nil && messages.isEmpty { return nil }
        return SessionTranscriptLogic.markdown(title: knownTitle ?? "Chat", messages: messages)
    }

    /// Save the transcript through a real save panel. Returns nil when the
    /// user cancels or the write fails.
    @MainActor
    @discardableResult
    /// - Input: `sessionId` — String, `fallbackTitle` — String?
    /// - Output: URL?
    /// - What: Save the transcript through a real save panel. Returns nil when the user cancels or the write fails.
    /// - Dependencies: `Chat`, `NSSavePanel`, `UTType`, `SessionTranscriptLogic.fileName`, `Export`, `SheetModalSupport.panel`
    package func exportSessionTranscript(sessionId: String, fallbackTitle: String? = nil) async -> URL? {
        guard let markdown = sessionTranscriptMarkdown(sessionId: sessionId, fallbackTitle: fallbackTitle) else { return nil }
        let title = transcriptTitle(for: sessionId)
            ?? fallbackTitle
            ?? openChatTabs.first(where: { $0.id == sessionId })?.title
            ?? "Chat"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = SessionTranscriptLogic.fileName(title: title)
        panel.canCreateDirectories = true
        panel.prompt = L.t("Export")
        guard await SheetModalSupport.panel(panel) == .OK, let url = panel.url else { return nil }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            shellActionNotice = "Could not export transcript: \(error.localizedDescription)"
            shellActionNoticeTone = .error
            return nil
        }
    }
}
