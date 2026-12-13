import SwiftUI

/// Геометрия строки чата в сайдбаре. Отступ ребёнка от родителя равен размеру
/// аватарки плюс mandated зазор — не больше (owner directive 2026-12-03).
enum SidebarChatRowLayout {
    /// Размер аватарки строки чата.
    static let avatarSize: CGFloat = 28
    /// Зазор между аватаркой и текстом.
    static let avatarSpacing: CGFloat = 8
    /// Отступ строки-ребёнка от левого края родителя.
    static var childIndent: CGFloat { avatarSize + avatarSpacing }
}
import AppKit

/// Копирование id чата в буфер обмена из меню чата в сайдбаре
/// (owner directive 2026-12-07).
///
/// - Input: `string` — идентификатор чата.
/// - Output: нет; строка записана в общий буфер.
/// - What: общий путь для меню строк сайдбара.
/// - Dependencies: AppKit `NSPasteboard`.
private func copyChatIDToClipboard(_ string: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(string, forType: .string)
}

struct ProjectlessChatRow: View {
    let node: SidebarProjectlessChatNode
    @EnvironmentObject var appState: AppState
    @State private var isHovered = false
    @State private var needsAttentionNow = false

    private func refreshAttention() {
        needsAttentionNow = SidebarAttentionLogic.chatNeedsAttention(
            sessionID: node.id,
            pendingApprovalCount: ToolApprovalCenter.shared.pendingCount(in: node.id),
            pendingQuestionSessionID: appState.pendingQuestionRequest?.sessionID
        )
    }

    private var isSelected: Bool {
        SidebarSelectionLogic.isSelected(sessionID: node.id, selectedSessionID: appState.selectedSession?.id)
    }

    private var timeBadge: String {
        let interval = Date().timeIntervalSince(node.session.updatedAt)
        if interval < 60 { return "now" }
        if interval < 3600 { return "\(Int(interval / 60))m" }
        if interval < 86400 { return "\(Int(interval / 3600))h" }
        return "\(Int(interval / 86400))d"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            chatRow
            SubagentDisclosure(parentSessionID: node.id, children: node.children)
        }
    }

    /// The row itself, kept out of `body` so the sub-agent disclosure can sit
    /// under it without touching the row layout.
    private var chatRow: some View {
        // Вся строка — единый VListItem: аватарка внутри кнопки выбора,
        // кнопка пина — оверлей поверх (owner report 2026-12-06).
        ZStack(alignment: .trailing) {
            Button(action: { appState.selectSession(node.session) }) {
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(Color.mimo.cyan.opacity(0.2))
                            .frame(width: 28, height: 28)
                        Image(systemName: "bubble.left")
                            .interfaceFont(size: 12)
                            .foregroundColor(Color.mimo.cyan)
                    }
                    HStack(spacing: 6) {
                    if appState.streamingSessionIDs.contains(node.id) {
                        BackgroundActivityIndicator()
                    }
                    if needsAttentionNow {
                        AttentionBlinkDot()
                    }
                    Text(node.title)
                        .interfaceFont(size: 12, weight: .medium)
                        .foregroundColor(isSelected ? Color.mimo.textPrimary : Color.mimo.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(isSelected ? L.t(AppLocalizationKey.locNow) : timeBadge)
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.textMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 14)
                .padding(.trailing, (node.isPinned || isHovered) ? 58 : 14)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .accessibilityIdentifier("sidebar.projectlessChat")

            if node.isPinned || isHovered {
                HStack(spacing: 2) {
                    Menu {
                        Button(L.t("Copy chat ID")) {
                            copyChatIDToClipboard(node.id)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityIdentifier("sidebar.projectlessChatMenu")

                    Button(action: { appState.toggleSidebarPin(id: SidebarPinID.chat(node.id)) }) {
                        Image(systemName: node.isPinned ? "pin.fill" : "pin")
                            .interfaceFont(size: 11)
                            .foregroundColor(node.isPinned ? Color.mimo.brand : Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(node.isPinned ? "Unpin chat" : "Pin chat to top")
                    .accessibilityIdentifier("sidebar.pinChat")
                }
                .padding(.trailing, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .background(
            isSelected
                ? Color.mimo.textPrimary.opacity(0.06)
                : (isHovered ? Color.mimo.surfaceHover : Color.clear)
        )
        .cornerRadius(6)
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onAppear(perform: refreshAttention)
        .onReceive(NotificationCenter.default.publisher(for: SidebarAttentionNotification.changed)) { _ in
            refreshAttention()
        }
        .onReceive(appState.$pendingQuestionRequest) { _ in
            refreshAttention()
        }
        .onHover { hovering in isHovered = hovering }
    }
}

struct SessionTaskRow: View {
    let session: ChatSession
    let workspace: Workspace
    let groupColor: Color
    var isHovered: Bool = false
    @EnvironmentObject var appState: AppState
    @State private var isRenaming = false
    @FocusState private var isRenameFocused: Bool
    @State private var showingDeleteConfirm = false
    @State private var renameText = ""
    @State private var needsAttentionNow = false
    @State private var isRowHovered = false

    /// «Звоночек»: чат ждёт решения пользователя (одобрение инструмента или
    /// вопрос) — строка моргает подсветкой.
    private func refreshAttention() {
        needsAttentionNow = SidebarAttentionLogic.chatNeedsAttention(
            sessionID: session.id,
            pendingApprovalCount: ToolApprovalCenter.shared.pendingCount(in: session.id),
            pendingQuestionSessionID: appState.pendingQuestionRequest?.sessionID
        )
    }

    private func commitRename() {
        isRenaming = false
        appState.renameSessionInDatabaseUI(id: session.id, title: renameText)
    }
    
    var isSelected: Bool {
        SidebarSelectionLogic.isSelected(sessionID: session.id, selectedSessionID: appState.selectedSession?.id)
    }

    /// Действия строки видны при наведении в любом месте строки: внешнее
    /// значение от списка ИЛИ собственный ховер строки.
    private var showsHoverActions: Bool {
        isHovered || isRowHovered
    }
    
    private var timeBadge: String {
        let interval = Date().timeIntervalSince(session.updatedAt)
        if interval < 60 { return "now" }
        if interval < 3600 { return "\(Int(interval / 60))m" }
        if interval < 86400 { return "\(Int(interval / 3600))h" }
        return "\(Int(interval / 86400))d"
    }
    
    var body: some View {
        // Вся строка — единый VListItem: одна кнопка под полосой, текстом,
        // паддингами и пустым местом; действия при наведении — оверлей
        // поверх неё, а не сосед в потоке (owner report 2026-12-06).
        ZStack(alignment: .trailing) {
            if isRenaming {
                HStack(spacing: 6) {
                    TextField(L.t("Chat title"), text: $renameText)
                        .textFieldStyle(.plain)
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.textPrimary)
                        .focused($isRenameFocused)
                        .onAppear { isRenameFocused = true }
                        .onSubmit(commitRename)
                        .onChange(of: isRenameFocused) { _, focused in
                            if !focused, isRenaming { commitRename() }
                        }
                        .onExitCommand { isRenaming = false }

                    Button(action: commitRename) {
                        Image(systemName: "checkmark")
                            .interfaceFont(size: 10, weight: .semibold)
                            .foregroundColor(Color.mimo.cyan)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(L.t("Save title"))

                    Button(action: { isRenaming = false }) {
                        Image(systemName: "xmark")
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(L.t("Cancel rename"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, SidebarChatRowLayout.childIndent)
                .padding(.trailing, 14)
                .padding(.vertical, 5)
            } else {
                Button(action: { appState.selectSession(session) }) {
                    HStack(spacing: 8) {
                        // Color indicator strip (only for selected) — внутри
                        // кнопки, чтобы клик по полосе тоже выбирал чат.
                        if isSelected {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(groupColor)
                                .frame(width: 2)
                        } else {
                            Color.clear
                                .frame(width: 2)
                        }
                        HStack(spacing: 6) {
                        if appState.streamingSessionIDs.contains(session.id) {
                            BackgroundActivityIndicator()
                        }
                        if needsAttentionNow {
                            AttentionBlinkDot()
                        }
                        Text(session.title)
                            .interfaceFont(size: 12)
                            .foregroundColor(isSelected ? Color.mimo.textPrimary : Color.mimo.textSecondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if isSelected {
                            // "now" badge
                            Text(L.t(AppLocalizationKey.locNow))
                                .interfaceFont(size: 9, weight: .medium)
                                .foregroundColor(Color.mimo.textPrimary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.mimo.textPrimary.opacity(0.12))
                                .cornerRadius(4)
                        } else {
                            // Time badge
                            Text(timeBadge)
                                .interfaceFont(size: 10)
                                .foregroundColor(Color.mimo.textMuted)
                        }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, SidebarChatRowLayout.childIndent)
                    .padding(.trailing, showsHoverActions ? 54 : 14)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HandCursorButtonStyle())
            }
            
            if showsHoverActions, !isRenaming {
                HStack(spacing: 4) {
                    Button(action: { appState.startNewTask(in: workspace) }) {
                        Image(systemName: "plus")
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    
                    Menu {
                        Button(L.t("Rename…")) {
                            renameText = session.title
                            isRenaming = true
                        }
                        // Стенограмма строится только по нажатию: ShareLink(item:)
                        // читал всю историю чата на каждую перерисовку строки.
                        Button(L.t("Share transcript")) {
                            appState.shareSessionTranscript(sessionId: session.id)
                        }
                        Button(L.t("Copy chat ID")) {
                            copyChatIDToClipboard(session.id)
                        }
                        Button(L.t("Export transcript…")) {
                            Task { _ = await appState.exportSessionTranscript(sessionId: session.id) }
                        }
                        Divider()
                        if SessionRowActions.showInFinderURL(session: session, workspace: workspace) != nil {
                            Button(L.t(AppLocalizationKey.locShowInFinder)) {
                                appState.openFolderInFinder(session.directory.isEmpty ? workspace.path : session.directory)
                            }
                        }
                        Button(L.t(AppLocalizationKey.locNewTaskSidebar)) {
                            appState.startNewTask(in: workspace)
                        }
                        Button(L.t(AppLocalizationKey.locArchive)) {
                            appState.archiveSessionInDatabaseUI(id: session.id)
                        }
                        Divider()
                        Button(L.t("Delete…"), role: .destructive) {
                            showingDeleteConfirm = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.vertical")
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                .padding(.trailing, 6)
            }
        }
        // Отступ ребёнка от родителя (28 pt аватарка + 8 pt зазор, owner
        // directive 2026-12-03) живёт внутри кнопки строки, а не снаружи:
        // иначе полоса отступа не кликабельна и ховер по ней не срабатывал.
        // Frame на всю ширину обязателен: без него ZStack в ведущем
        // VStack shrink-wrapper'ится к тексту — пустая зона строки
        // оставалась мёртвой (найдено живой проверкой по REST API).
        .frame(maxWidth: .infinity)
        .background(
            isSelected
                ? Color.mimo.textPrimary.opacity(0.06)
                : (showsHoverActions ? Color.mimo.surfaceHover : Color.clear)
        )
        .cornerRadius(6)
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onHover { hovering in isRowHovered = hovering }
        .onAppear(perform: refreshAttention)
        .onReceive(NotificationCenter.default.publisher(for: SidebarAttentionNotification.changed)) { _ in
            refreshAttention()
        }
        .onReceive(appState.$pendingQuestionRequest) { _ in
            refreshAttention()
        }
        .alert(L.t("Delete this chat?"), isPresented: $showingDeleteConfirm) {
            Button(L.t(AppLocalizationKey.locDelete), role: .destructive) {
                appState.deleteSessionInDatabaseUI(id: session.id)
            }
            Button(L.t(AppLocalizationKey.locCancel), role: .cancel) {}
        } message: {
            Text(L.t("This permanently removes the chat and its messages from the local database. It cannot be undone."))
        }
    }
}

/// Sidebar group for standalone chats — conversations that do not belong to
/// any project (audit 2026-09-08, user directive: such chats used to disappear
/// because nothing listed them). Persisted in the global DB; synthetic
/// workspace keeps SessionTaskRow happy.

// MARK: - Sub-agent chats nested under their parent

/// Disclosure row under a chat that spawned sub-agents: chevron + count.
/// Collapsed by default; the expanded set lives in `AppState` and survives
/// relaunches through `SidebarChatExpansionStore`.
struct SubagentDisclosure: View {
    let parentSessionID: String
    let children: [ChatSession]
    @EnvironmentObject var appState: AppState

    private var isExpanded: Bool {
        appState.expandedSidebarChatIDs.contains(parentSessionID)
    }

    var body: some View {
        if !children.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        appState.toggleSidebarChatExpansion(parentSessionID)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .interfaceFont(size: 8, weight: .semibold)
                        Image(systemName: "person.2")
                            .interfaceFont(size: 9)
                        Text("\(children.count)")
                            .interfaceFont(size: 10)
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(Color.mimo.textMuted)
                    .padding(.leading, SidebarChatRowLayout.childIndent + 12)
                    .padding(.trailing, 14)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t("Sub-agent chats"))

                if isExpanded {
                    ForEach(children) { child in
                        SubagentSidebarRow(session: child)
                    }
                }
            }
        }
    }
}

/// One sub-agent chat in the sidebar. It opens the transcript read-only:
/// the child is driven by its parent agent, so the composer is disabled.
struct SubagentSidebarRow: View {
    let session: ChatSession
    @EnvironmentObject var appState: AppState
    @State private var isHovered = false

    private var isSelected: Bool {
        SidebarSelectionLogic.isSelected(
            sessionID: session.id,
            selectedSessionID: appState.selectedSession?.id
        )
    }

    private var statusColor: Color {
        switch session.subagentStatus {
        case SubagentRunner.statusRunning: return Color.mimo.warning
        case SubagentRunner.statusFailed: return Color.mimo.error
        default: return Color.mimo.success
        }
    }

    private var statusIcon: String {
        switch session.subagentStatus {
        case SubagentRunner.statusRunning: return RightPanelLayout.subagentRunningIcon
        case SubagentRunner.statusFailed: return RightPanelLayout.subagentFailedIcon
        default: return RightPanelLayout.subagentDoneIcon
        }
    }

    var body: some View {
        Button(action: { appState.selectSession(session) }) {
            HStack(spacing: 6) {
                Image(systemName: statusIcon)
                    .interfaceFont(size: 9, weight: .semibold)
                    .foregroundColor(statusColor)
                    .frame(width: 10, alignment: .center)
                Text(session.title)
                    .interfaceFont(size: 11)
                    .foregroundColor(isSelected ? Color.mimo.textPrimary : Color.mimo.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "lock.fill")
                    .interfaceFont(size: 8)
                    .foregroundColor(Color.mimo.textMuted)
                Text(session.durationLabel)
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.textMuted)
            }
            .padding(.leading, SidebarChatRowLayout.childIndent + 22)
            .padding(.trailing, 14)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? Color.mimo.brand.opacity(0.14)
                    : (isHovered ? Color.mimo.surfaceHover : Color.clear)
            )
            .cornerRadius(5)
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
        .onHover { isHovered = $0 }
        .help(L.t(AppLocalizationKey.locSubagentChatReadOnly))
    }
}
