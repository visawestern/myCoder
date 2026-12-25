import SwiftUI

/// Геометрия строки чата в сайдбаре. Отступ ребёнка от родителя равен размеру
/// аватарки плюс mandated зазор — не больше (owner directive 2026-12-03).
package enum SidebarChatRowLayout {
    /// Размер аватарки строки чата.
    package static let avatarSize: CGFloat = 28
    /// Зазор между аватаркой и текстом.
    package static let avatarSpacing: CGFloat = 8
    /// Отступ строки-ребёнка от левого края родителя.
    package static var childIndent: CGFloat { avatarSize + avatarSpacing }
}
import AppKit

/// Копирование id чата в буфер обмена из меню чата в сайдбаре
/// (owner directive 2026-12-07).
///
/// - Input: `string` — идентификатор чата.
/// - Output: нет; строка записана в общий буфер.
/// - What: общий путь для меню строк сайдбара.
/// - Dependencies: AppKit `NSPasteboard`.
package struct ProjectlessChatRow: View {
    package let node: SidebarProjectlessChatNode
    @EnvironmentObject package var appState: AppState
    private var scene = WorkspaceSidebarSceneAccess()
    @State private var isHovered = false
    @State private var needsAttentionNow = false
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var renameAdmission: (() -> Bool)?
    @State private var renameTargetID: String?

    package init(node: SidebarProjectlessChatNode) {
        self.node = node
    }

    /// - Input: `renameText`.
    /// - Output: none.
    /// - What: закрывает поле и сохраняет новое название чата.
    /// - Dependencies: `AppState.renameSessionInDatabaseUI`.
    private func commitRename() {
        isRenaming = false
        let admit = renameAdmission
        let target = renameTargetID
        renameAdmission = nil
        renameTargetID = nil
        guard admit?() == true, target?.utf8.elementsEqual(node.id.utf8) == true else { return }
        appState.renameSessionInDatabaseUI(id: node.id, title: renameText)
    }

    /// Полное меню правого клика: у чата без проекта нет workspace, но
    /// rename/share/export/archive/delete/pin применимы по id сессии.
    private var menuActions: ChatRowMenuActions {
        let admit = scene.captureAdmission()
        var finderAction: (() -> Void)?
        if let url = SessionRowActions.showInFinderURL(directory: node.session.directory) {
            finderAction = { appState.openFolderInFinder(url.path) }
        }
        return ChatRowMenuActions(
            copyID: .projectless(node),
            title: node.title,
            isPinned: node.isPinned,
            onShare: { appState.shareSessionTranscript(sessionId: node.id) },
            onExport: { Task { if admit() { _ = await appState.exportSessionTranscript(sessionId: node.id) } } },
            onShowInFinder: finderAction,
            onNewTask: nil,
            onArchive: { appState.archiveSessionInDatabaseUI(id: node.id) },
            onDelete: { appState.deleteSessionInDatabaseUI(id: node.id) },
            onTogglePin: { appState.toggleSidebarPin(id: SidebarPinID.chat(node.id)) },
            visible: scene.activeVisible, admit: admit, onBeginRename: {
                renameAdmission = admit
                renameTargetID = node.id
            }
        )
    }

    /// - Input: ожидающие одобрения и вопрос.
    /// - Output: обновляет `needsAttentionNow`.
    /// - What: строка моргает, пока чат ждёт решения.
    /// - Dependencies: `SidebarAttentionLogic`, `ToolApprovalCenter`.
    private func refreshAttention() {
        needsAttentionNow = SidebarAttentionLogic.chatNeedsAttention(
            sessionID: node.id,
            pendingApprovalCount: appState.environment.approvals.pendingCount(in: node.id),
            pendingQuestionSessionID: appState.pendingQuestionRequest?.sessionID
        )
    }

    private var isSelected: Bool {
        scene.isChatSelected(node.session, workspace: nil, isStandalone: true)
    }

    private var timeBadge: String {
        let interval = Date().timeIntervalSince(node.session.updatedAt)
        if interval < 60 { return "now" }
        if interval < 3600 { return "\(Int(interval / 60))m" }
        if interval < 86400 { return "\(Int(interval / 3600))h" }
        return "\(Int(interval / 86400))d"
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isRenaming && scene.activeVisible {
                ChatRowRenameField(
                    text: $renameText,
                    leadingPadding: 14,
                    isRenaming: isRenaming,
                    onCommit: commitRename,
                    onCancel: {
                        isRenaming = false
                        renameAdmission = nil
                        renameTargetID = nil
                    }
                )
            } else {
                chatRow
            }
            SubagentDisclosure(parentSessionID: node.id, children: node.children, isStandalone: true)
        }
    }

    /// The row itself, kept out of `body` so the sub-agent disclosure can sit
    /// under it without touching the row layout.
    private var chatRow: some View {
        // Вся строка — единый VListItem: аватарка внутри кнопки выбора,
        // кнопка пина — оверлей поверх (owner report 2026-12-06).
        ZStack(alignment: .trailing) {
            WorkspaceSidebarSelectionButton(selection: scene.chatSelectionAction(node.session, workspace: nil, isStandalone: true)) {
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
                .padding(.trailing, scene.activeVisible && (node.isPinned || isHovered) ? 36 : 14)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .accessibilityIdentifier("sidebar.projectlessChat")

            if scene.activeVisible && (node.isPinned || isHovered) {
                HStack(spacing: 2) {
                    Button(action: {
                        guard scene.activeAdmitted else { return }
                        appState.toggleSidebarPin(id: SidebarPinID.chat(node.id))
                    }) {
                        Image(systemName: node.isPinned ? "pin.fill" : "pin")
                            .interfaceFont(size: 11)
                            .foregroundColor(node.isPinned ? Color.mimo.brand : Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(L.t(node.isPinned ? "Unpin chat" : "Pin chat to top"))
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
        // Действия строки — правый клик (директива владельца 2026-12-13:
        // без кнопки меню в строке названия чата). Owner report 2026-12-14:
        // меню должно быть полным, с удалением, как у проектного чата.
        .chatRowContextMenu(menuActions, isRenaming: $isRenaming, renameText: $renameText)
        .onChange(of: scene.activeVisible) { _, allowed in
            if !allowed {
                isRenaming = false
                renameAdmission = nil
                renameTargetID = nil
            }
        }
        .onAppear(perform: refreshAttention)
        .onReceive(NotificationCenter.default.publisher(for: SidebarAttentionNotification.changed)) { _ in
            refreshAttention()
        }
        .onReceive(appState.generation.questionChanges) { _ in
            refreshAttention()
        }
        .onHover { hovering in isHovered = hovering }
    }
}

package struct SessionTaskRow: View {
    package let session: ChatSession
    package let workspace: Workspace
    package let groupColor: Color
    package var isHovered: Bool = false
    @EnvironmentObject package var appState: AppState
    private var scene = WorkspaceSidebarSceneAccess()
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var renameAdmission: (() -> Bool)?
    @State private var renameTargetID: String?
    @State private var needsAttentionNow = false
    @State private var isRowHovered = false

    package init(session: ChatSession, workspace: Workspace, groupColor: Color, isHovered: Bool = false) {
        self.session = session
        self.workspace = workspace
        self.groupColor = groupColor
        self.isHovered = isHovered
    }

    /// «Звоночек»: чат ждёт решения пользователя (одобрение инструмента или
    /// вопрос) — строка моргает подсветкой.
    /// - Input: ожидающие одобрения и вопрос.
    /// - Output: обновляет `needsAttentionNow`.
    /// - What: строка моргает, пока чат ждёт решения.
    /// - Dependencies: `SidebarAttentionLogic`, `ToolApprovalCenter`.
    private func refreshAttention() {
        needsAttentionNow = SidebarAttentionLogic.chatNeedsAttention(
            sessionID: session.id,
            pendingApprovalCount: appState.environment.approvals.pendingCount(in: session.id),
            pendingQuestionSessionID: appState.pendingQuestionRequest?.sessionID
        )
    }

    /// - Input: `renameText`.
    /// - Output: none.
    /// - What: закрывает поле и сохраняет новое название чата.
    /// - Dependencies: `AppState.renameSessionInDatabaseUI`.
    private func commitRename() {
        isRenaming = false
        let admit = renameAdmission
        let target = renameTargetID
        renameAdmission = nil
        renameTargetID = nil
        guard admit?() == true, target?.utf8.elementsEqual(session.id.utf8) == true else { return }
        appState.renameSessionInDatabaseUI(id: session.id, title: renameText)
    }
    
    package var isSelected: Bool {
        scene.isChatSelected(session, workspace: workspace)
    }

    /// Действия строки видны при наведении в любом месте строки: внешнее
    /// значение от списка ИЛИ собственный ховер строки.
    private var showsHoverActions: Bool {
        isHovered || isRowHovered
    }

    /// Полное меню правого клика. «Show in Finder» и «New task» зависят от
    /// workspace: у сессии без каталога пункт Finder скрыт.
    private var menuActions: ChatRowMenuActions {
        let admit = scene.captureAdmission()
        var finderAction: (() -> Void)?
        if SessionRowActions.showInFinderURL(session: session, workspace: workspace) != nil {
            finderAction = {
                appState.openFolderInFinder(
                    session.directory.isEmpty ? workspace.path : session.directory
                )
            }
        }
        return ChatRowMenuActions(
            copyID: .project(session),
            title: session.title,
            isPinned: false,
            onShare: { appState.shareSessionTranscript(sessionId: session.id) },
            onExport: { Task { if admit() { _ = await appState.exportSessionTranscript(sessionId: session.id) } } },
            onShowInFinder: finderAction,
            onNewTask: { appState.startNewTask(in: workspace) },
            onArchive: { appState.archiveSessionInDatabaseUI(id: session.id) },
            onDelete: { appState.deleteSessionInDatabaseUI(id: session.id) },
            onTogglePin: nil,
            visible: scene.activeVisible, admit: admit, onBeginRename: {
                renameAdmission = admit
                renameTargetID = session.id
            }
        )
    }
    
    private var timeBadge: String {
        let interval = Date().timeIntervalSince(session.updatedAt)
        if interval < 60 { return "now" }
        if interval < 3600 { return "\(Int(interval / 60))m" }
        if interval < 86400 { return "\(Int(interval / 3600))h" }
        return "\(Int(interval / 86400))d"
    }
    
    package var body: some View {
        // Вся строка — единый VListItem: одна кнопка под полосой, текстом,
        // паддингами и пустым местом; действия при наведении — оверлей
        // поверх неё, а не сосед в потоке (owner report 2026-12-06).
        ZStack(alignment: .trailing) {
            if isRenaming && scene.activeVisible {
                ChatRowRenameField(
                    text: $renameText,
                    leadingPadding: SidebarChatRowLayout.childIndent,
                    isRenaming: isRenaming,
                    onCommit: commitRename,
                    onCancel: {
                        isRenaming = false
                        renameAdmission = nil
                        renameTargetID = nil
                    }
                )
            } else {
                WorkspaceSidebarSelectionButton(selection: scene.chatSelectionAction(session, workspace: workspace)) {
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
                    .padding(.trailing, scene.activeVisible && showsHoverActions ? 32 : 14)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HandCursorButtonStyle())
            }
            
            if scene.activeVisible, showsHoverActions, !isRenaming {
                HStack(spacing: 4) {
                    Button(action: {
                        guard scene.activeAdmitted else { return }
                        appState.startNewTask(in: workspace)
                    }) {
                        Image(systemName: "plus")
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    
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
        // Те же действия — правым кликом по строке (директива владельца
        // 2026-12-13: кнопки меню в строке названия чата больше нет).
        .chatRowContextMenu(menuActions, isRenaming: $isRenaming, renameText: $renameText)
        .onChange(of: scene.activeVisible) { _, allowed in
            if !allowed {
                isRenaming = false
                renameAdmission = nil
                renameTargetID = nil
            }
        }
        .onHover { hovering in isRowHovered = hovering }
        .onAppear(perform: refreshAttention)
        .onReceive(NotificationCenter.default.publisher(for: SidebarAttentionNotification.changed)) { _ in
            refreshAttention()
        }
        .onReceive(appState.generation.questionChanges) { _ in
            refreshAttention()
        }
    }
}
