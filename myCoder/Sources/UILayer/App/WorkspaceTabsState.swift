import Foundation
import Observation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Вкладки и навигация: открытые проекты и чаты, недавно закрытые, история переходов, подагенты текущего чата, панель браузера.
///
/// Свой владелец вместо полей `AppState` (книга, п. 3.2): изменение не будит
/// подписчиков `AppState`, а представление, прочитавшее поле, следит именно
/// за ним (`@Observable`).
@MainActor
@Observable
package final class WorkspaceTabsState {
    /// Открытые вкладки проектов (тонкая полоса над чатом).
    package var openProjectTabIDs: [String] = []
    /// Недавние проекты в порядке использования.
    package var recentProjectTabIDs: [String] = []
    /// Открытые вкладки ЧАТОВ в строке заголовка окна (порядок слева направо).
    package var openChatTabs: [ChatTab] = []
    /// Стек недавно закрытых вкладок для меню «Вернуть закрытую вкладку»
    /// (не больше ChatTabStripLogic.maxRecentlyClosed записей).
    package var recentlyClosedChatTabs: [ChatTab] = []
    /// A queued project load can publish only for the selection that scheduled it.
    @ObservationIgnored package var workspaceSelectionGeneration = UUID()
    package var navigationHistory: [Workspace] = []
    package var navigationIndex: Int = -1
    /// Sub-agent chats of the selected session, shown in the right panel
    /// between the GitHub tools and the plan. Clicking a row navigates into
    /// the child chat transcript.
    package var subagentSessions: [ChatSession] = []
    /// Parent chat when the selected session is a sub-agent. The right panel
    /// keeps a back breadcrumb and lists the child's siblings instead of
    /// emptying itself after navigation.
    package var subagentParentSession: ChatSession? = nil
    // Сеттер не private: запись журнала живёт в AppState+WebPanel (лимит
    // 600 строк основного файла), других мест записи нет.
    package var webBrowserActionJournal: [WebBrowserActionRecord] = WebBrowserActionJournal.load()
    /// User directive 2026-09-09: the web provider's live browser page must be
    /// VISIBLE inside the chat as a mini-preview while a web provider is
    /// selected — no hidden offscreen window. The panel shows the AntiBrowser
    /// cast of the provider's tab, which keeps its login, conversation and
    /// in-flight stream across requests; switching chats points the panel at
    /// that chat's tab, exactly like opening another tab of the same site.
    /// Non-web providers leave the panel untouched (it keeps showing the last
    /// web provider's page).
    package var webBrowserPanelConfig: WebBrowserPanelConfig? = nil
    /// Last web provider whose panel was shown. Hiding the panel clears
    /// `webBrowserPanelConfig` but keeps this id, so the top-bar Browser
    /// button can re-open the same tab (login and stream intact) even when the
    /// composer currently points at a non-web provider.
    package var webBrowserLastProviderID: String? = nil

    /// - Input: нет.
    /// - Output: состояние по умолчанию.
    /// - What: значения задаёт `AppState` и его расширения.
    /// - Dependencies: нет.
    package init() {}
}

/// Прежние имена полей для кода и привязок `$appState.…` (книга, п. 3.2).
extension AppState {
    package var openProjectTabIDs: [String] {
        get { tabs.openProjectTabIDs }
        set { tabs.openProjectTabIDs = newValue }
    }
    package var recentProjectTabIDs: [String] {
        get { tabs.recentProjectTabIDs }
        set { tabs.recentProjectTabIDs = newValue }
    }
    package var openChatTabs: [ChatTab] {
        get { tabs.openChatTabs }
        set { tabs.openChatTabs = newValue }
    }
    package var recentlyClosedChatTabs: [ChatTab] {
        get { tabs.recentlyClosedChatTabs }
        set { tabs.recentlyClosedChatTabs = newValue }
    }
    package var navigationHistory: [Workspace] {
        get { tabs.navigationHistory }
        set { tabs.navigationHistory = newValue }
    }
    package var navigationIndex: Int {
        get { tabs.navigationIndex }
        set { tabs.navigationIndex = newValue }
    }
    package var subagentSessions: [ChatSession] {
        get { tabs.subagentSessions }
        set { tabs.subagentSessions = newValue }
    }
    package var subagentParentSession: ChatSession? {
        get { tabs.subagentParentSession }
        set { tabs.subagentParentSession = newValue }
    }
    package var webBrowserActionJournal: [WebBrowserActionRecord] {
        get { tabs.webBrowserActionJournal }
        set { tabs.webBrowserActionJournal = newValue }
    }
    package var webBrowserPanelConfig: WebBrowserPanelConfig? {
        get { tabs.webBrowserPanelConfig }
        set { tabs.webBrowserPanelConfig = newValue }
    }
    package var webBrowserLastProviderID: String? {
        get { tabs.webBrowserLastProviderID }
        set { tabs.webBrowserLastProviderID = newValue }
    }
}
