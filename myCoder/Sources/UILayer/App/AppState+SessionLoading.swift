import Foundation
import SwiftUI
import AppKit

/// Загрузка, фокус и регистрация чатов, открытие настроек.
extension AppState {
    /// Ask the chat panel to scroll to one concrete message. The token makes
    /// repeated taps on the same notification trigger a fresh scroll.
    @MainActor
    /// - Input: `sessionID` — String, `messageID` — String
    /// - Output: нет
    /// - What: Ask the chat panel to scroll to one concrete message. The token makes repeated taps on the same notification trigger a fresh scroll.
    /// - Dependencies: `MessageFocusRequest`
    package func requestMessageFocus(sessionID: String, messageID: String) {
        messageFocusRequest = MessageFocusRequest(
            sessionID: sessionID,
            messageID: messageID
        )
    }

    /// Consume a focus request once the chat panel applied it.
    @MainActor
    /// - Input: `id` — UUID
    /// - Output: нет
    /// - What: Consume a focus request once the chat panel applied it.
    /// - Dependencies: нет
    package func clearMessageFocus(id: UUID) {
        guard messageFocusRequest?.id == id else { return }
        messageFocusRequest = nil
    }

    /// Merge persisted standalone chats into the in-memory list at startup
    /// (audit 2026-09-08 — they used to vanish after every restart).
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Merge persisted standalone chats into the in-memory list at startup (audit 2026-09-08 — they used to vanish after every restart).
    /// - Dependencies: `MyCoderAPIServer.appendLog`
    package func loadStandaloneSessionsIntoState() {
        let stored = databaseBridge.loadStandaloneSessions()
        guard !stored.isEmpty else { return }
        let existing = Set(sessions.map(\.id))
        let missing = stored.filter { !existing.contains($0.id) }
        guard !missing.isEmpty else { return }
        sessions.append(contentsOf: missing)
        updateSidebarProjectlessSessions(stored)
        MyCoderAPIServer.appendLog("📝 loadStandaloneSessionsIntoState: +\(missing.count) standalone chats")
    }

    /// Materialize one persisted session into state by id (audit 2026-09-09):
    /// API/UI requests arriving during startup (or addressing a chat that was
    /// never merged into memory) must resolve to the STORED chat instead of
    /// spawning a duplicate. Returns the session when found in memory or in
    /// the standalone store.
    @MainActor
    @discardableResult
    /// - Input: `id` — String
    /// - Output: ChatSession?
    /// - What: Materialize one persisted session into state by id (audit 2026-09-09): API/UI requests arriving during startup (or addressing a chat that was never merged into memory) must resolve to the STORED chat instead of spawning a duplicate. Returns the session when found in memory or in the standalone store.
    /// - Dependencies: `ChatSession`, `MyCoderAPIServer.appendLog`
    package func materializeSessionFromDatabase(id: String) -> ChatSession? {
        if let existing = sessions.first(where: { $0.id == id }) {
            return existing
        }
        if let stored = databaseBridge.loadStandaloneSessions().first(where: { $0.id == id }) {
            sessions.insert(stored, at: 0)
            registerSessionInSidebar(stored)
            MyCoderAPIServer.appendLog("📝 materializeSessionFromDatabase: +\(id)")
            return stored
        }
        return nil
    }

    @MainActor
    /// - Input: заголовок.
    /// - Output: id существующей или созданной локальной сессии.
    /// - What: переиспользует выбранную сессию, иначе создаёт.
    /// - Dependencies: `createLocalSessionForSend`.
    package func prepareLocalSessionForSend(title: String) -> String? {
        if let selectedID = selectedSession?.id {
            return selectedID
        }
        return createLocalSessionForSend(title: title)
    }

    /// Always creates a fresh chat in the selected workspace (or a standalone
    /// chat when none is selected). Used by spec-node coding, which must not
    /// reuse whatever chat happened to be open.
    @MainActor
    /// - Input: `title` — String
    /// - Output: String?
    /// - What: Always creates a fresh chat in the selected workspace (or a standalone chat when none is selected). Used by spec-node coding, which must not reuse whatever chat happened to be open.
    /// - Dependencies: `ChatTitleLogic.title`, `ChatSession`
    package func createLocalSessionForSend(title: String) -> String? {
        // Audit 2026-09-08: a chat started with NO workspace selected is a
        // standalone chat — it must persist and stay visible in the sidebar's
        // Chats group (user directive: standalone chats kept disappearing).
        guard let workspace = selectedWorkspace else {
            let session = createStandaloneSession(title: title)
            return session.id
        }
        let sessionID = UUID().uuidString
        let sessionTitle = ChatTitleLogic.title(for: title, existingTitles: sessions.map(\.title))
        databaseBridge.createSession(
            id: sessionID,
            projectId: workspace.path,
            title: sessionTitle,
            directory: workspace.path,
            branch: workspace.branch,
            agentMode: agentMode.rawValue,
            modelId: selectedModel.isEmpty ? nil : selectedModel,
            providerId: selectedProviderID.isEmpty ? nil : selectedProviderID
        )
        databaseBridge.setSessionContextMode(sessionId: sessionID, modeRaw: contextMode.rawValue)
        let session = ChatSession(
            id: sessionID,
            title: sessionTitle,
            directory: workspace.path,
            branch: workspace.branch,
            modelID: selectedModel.isEmpty ? nil : selectedModel,
            providerID: selectedProviderID.isEmpty ? nil : selectedProviderID,
            contextModeRaw: contextMode.rawValue
        )
        if !sessions.contains(where: { $0.id == sessionID }) {
            sessions.insert(session, at: 0)
        }
        registerSessionInSidebar(session)
        return sessionID
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: открывает настройки на вкладке навыков.
    /// - Dependencies: `settingsTab`, `showSettings`.
    package func openSkillsSettings() {
        settingsTab = .skills
        showSettings = true
    }

    /// Открыть папку в Finder. Идёт через единый шов
    /// `ChatFileOpenLogic.openFolder`, чтобы тесты могли подменить открытие
    /// рекордером и не открывать Finder на машине владельца.
    ///
    /// - Input: `path` — путь папки.
    /// - Output: нет.
    /// - Dependencies: `ChatFileOpenLogic.openFolder`.
    package func openFolderInFinder(_ path: String) {
        folderOpener(URL(fileURLWithPath: path))
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: открывает экран настроек.
    /// - Dependencies: `showSettings`.
    package func openSettings() {
        showSettings = true
    }

    @MainActor
    /// - Input: `session`.
    /// - Output: нет.
    /// - What: заменяет по id или вставляет в начало.
    /// - Dependencies: `sessions`.
    package func upsertSession(_ session: ChatSession) {
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
        } else {
            sessions.insert(session, at: 0)
        }
        registerSessionInSidebar(session)
        selectedSession = session
        MyCoderAPIServer.appendLog("📝 upsertSession: id=\(session.id), sessions=\(sessions.count), selected=\(selectedSession?.id ?? "nil")")
    }

    @MainActor
    /// - Input: поля сессии и флаг выбора.
    /// - Output: нет.
    /// - What: создаёт ChatSession, добавляет и при select выбирает.
    /// - Dependencies: `ChatSession`, `upsertSession`, `selectSession`.
    package func registerSessionFromServer(id: String, title: String, directory: String, select: Bool = true) {
        let session = ChatSession(
            id: id,
            title: title,
            directory: directory,
            branch: selectedWorkspace?.branch
        )
        if select {
            upsertSession(session)
        } else if !sessions.contains(where: { $0.id == id }) {
            sessions.insert(session, at: 0)
        }
        registerSessionInSidebar(session)
    }
}
