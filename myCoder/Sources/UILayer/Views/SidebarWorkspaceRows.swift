import SwiftUI
import MyCoderCore
import MyCoderServices

package struct WorkspaceGridView: View {
    package let workspaces: [Workspace]
    @EnvironmentObject package var appState: AppState
    private var scene = WorkspaceSidebarSceneAccess()
    
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    package init(workspaces: [Workspace]) {
        self.workspaces = workspaces
    }
    
    package var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(workspaces) { workspace in
                WorkspaceSidebarSelectionButton(selection: scene.workspaceSelectionAction(workspace)) {
                    VStack(spacing: 6) {
                        ProjectAvatarView(
                            workspace: workspace,
                            size: 26,
                            fallbackColor: scene.isWorkspaceSelected(workspace) ? Color.mimo.brand : Color.mimo.textMuted,
                            fallbackSymbol: "folder.fill"
                        )
                        Text(workspace.name)
                            .interfaceFont(size: 11, weight: .medium)
                            .foregroundColor(Color.mimo.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .padding(8)
                    .background(scene.isWorkspaceSelected(workspace) ? Color.mimo.surfaceHover : Color.mimo.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(HandCursorButtonStyle())
            }
        }
    }
}

package struct WorkspaceSidebarSection: View {
    package let workspace: Workspace
    /// The project's chats, taken from the sidebar tree so every project can
    /// show its own children (F71).
    package var sessions: [ChatSession] = []
    /// Sub-agent chats of these chats, keyed by parent id.
    package var childrenByParentID: [String: [ChatSession]] = [:]
    /// Whether the project is pinned to the top of the sidebar.
    package var isPinned: Bool = false
    /// Whether this group should start expanded — only the active project is
    /// expanded by default; other groups start collapsed (plan Раздел 13 п.6).
    package let startsExpanded: Bool
    @EnvironmentObject package var appState: AppState
    private var scene = WorkspaceSidebarSceneAccess()
    @State private var isExpanded: Bool
    @State private var hoveredSessionID: String?
    @State private var projectNeedsAttentionNow = false

    /// - Input: нет; читает воркспейс, центры ожидания и `pendingQuestionRequest`.
    /// - Output: обновляет `projectNeedsAttentionNow`.
    /// - What: «Звоночек» проекта: хотя бы один его чат ждёт решения пользователя.
    /// Когда проект скрыт (свёрнут), моргает сам проект.
    /// - Dependencies: `ToolApprovalCenter`, `SidebarAttentionLogic`.
    private func refreshAttention() {
        projectNeedsAttentionNow = workspaceSessions.contains { session in
            SidebarAttentionLogic.chatNeedsAttention(
                sessionID: session.id,
                pendingApprovalCount: appState.environment.approvals.pendingCount(in: session.id),
                pendingQuestionSessionID: appState.pendingQuestionRequest?.sessionID
            )
        }
    }

    package init(
        workspace: Workspace,
        sessions: [ChatSession] = [],
        isPinned: Bool = false,
        childrenByParentID: [String: [ChatSession]] = [:],
        startsExpanded: Bool = false
    ) {
        self.workspace = workspace
        self.sessions = sessions
        self.isPinned = isPinned
        self.childrenByParentID = childrenByParentID
        self.startsExpanded = startsExpanded
        _isExpanded = State(initialValue: startsExpanded)
    }
    
    private static let groupColors: [Color] = [
        Color(red: 0.49, green: 0.23, blue: 0.93), // brand purple
        Color(red: 0.20, green: 0.82, blue: 0.72), // teal
        Color(red: 0.95, green: 0.55, blue: 0.25), // orange
        Color(red: 0.95, green: 0.35, blue: 0.55), // pink
        Color(red: 0.30, green: 0.60, blue: 0.95), // blue
        Color(red: 0.85, green: 0.65, blue: 0.13), // gold
        Color(red: 0.55, green: 0.35, blue: 0.85), // light purple
        Color(red: 0.35, green: 0.80, blue: 0.60), // green
    ]
    
    private var groupColor: Color {
        let index = abs(workspace.id.hashValue) % Self.groupColors.count
        return Self.groupColors[index]
    }
    
    private var workspaceSessions: [ChatSession] {
        sessions.isEmpty ? appState.sidebarSessions(for: workspace) : sessions
    }
    
    private var activeSession: ChatSession? {
        workspaceSessions.first { scene.isChatSelected($0, workspace: workspace) }
    }

    /// Select this project and toggle its expansion — used by both the row
    /// name and the leading chevron.
    /// - Input: нет
    /// - Output: нет
    /// - What: Select this project and toggle its expansion — used by both the row name and the leading chevron.
    /// - Dependencies: `SidebarExpansionLogic.nextState`
    private var toggleExpansionAction: () -> Void {
        let select = scene.workspaceSelectionAction(workspace)
        return {
            let alreadySelected = scene.isWorkspaceSelected(workspace)
            guard select() else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                isExpanded = SidebarExpansionLogic.nextState(
                    isAlreadySelected: alreadySelected,
                    isExpanded: isExpanded
                )
            }
        }
    }
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Group Row
            HStack(spacing: 8) {
                // Шеврон раскрытия ведёт строку, перед аватаркой (owner 14.12:
                // цифра количества чатов убрана по явному требованию).
                WorkspaceSidebarSelectionButton(action: toggleExpansionAction) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .buttonStyle(HandCursorButtonStyle())

                // Project avatar: its own favicon/logo when present, else the
                // colored # badge.
                ProjectAvatarView(
                    workspace: workspace,
                    fallbackColor: groupColor
                )
                
                // Name
                WorkspaceSidebarSelectionButton(action: toggleExpansionAction) {
                    HStack(spacing: 4) {
                        if projectNeedsAttentionNow && !isExpanded {
                            AttentionBlinkDot()
                        }
                        Text(workspace.name)
                            .interfaceFont(size: 12, weight: .medium)
                            .foregroundColor(Color.mimo.textPrimary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(HandCursorButtonStyle())
                
                Spacer(minLength: 0)

                if scene.activeVisible {
                    // Pin: always visible, like the plus button (owner 2026-12-14).
                    Button(action: {
                        guard scene.activeAdmitted else { return }
                        appState.toggleSidebarPin(id: SidebarPinID.project(workspace.id))
                    }) {
                        Image(systemName: isPinned ? "pin.fill" : "pin")
                            .interfaceFont(size: 11)
                            .foregroundColor(isPinned ? Color.mimo.brand : Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(isPinned ? "Unpin project" : "Pin project to top")
                    .accessibilityIdentifier("sidebar.pinProject")
                    
                    // Plus button
                    Button(action: {
                        guard scene.activeAdmitted else { return }
                        appState.startNewTask(in: workspace)
                    }) {
                        Image(systemName: "plus.circle")
                            .interfaceFont(size: 13)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(L.t(AppLocalizationKey.locNewTask))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .onAppear(perform: refreshAttention)
            .onReceive(NotificationCenter.default.publisher(for: SidebarAttentionNotification.changed)) { _ in
                refreshAttention()
            }
            .onReceive(appState.generation.questionChanges) { _ in
                refreshAttention()
            }
            
            // Nested Sessions
            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    if workspaceSessions.isEmpty {
                        Text(L.t(AppLocalizationKey.locTasksYet))
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textMuted)
                            .padding(.leading, 50)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(workspaceSessions) { session in
                            VStack(alignment: .leading, spacing: 0) {
                                SessionTaskRow(
                                    session: session,
                                    workspace: workspace,
                                    groupColor: groupColor,
                                    isHovered: hoveredSessionID == session.id
                                )
                                .onHover { hovering in
                                    hoveredSessionID = hovering ? session.id : nil
                                }
                                SubagentDisclosure(
                                    parentSessionID: session.id,
                                    children: childrenByParentID[session.id] ?? [], workspace: workspace
                                )
                            }
                        }
                    }
                }
                .padding(.leading, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isExpanded)
        .task(id: workspace.id) {
            appState.loadSidebarSessions(for: workspace)
        }
        .onChange(of: scene.isWorkspaceSelected(workspace)) { _, selected in
            if selected {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded = true }
            }
        }
    }
}

