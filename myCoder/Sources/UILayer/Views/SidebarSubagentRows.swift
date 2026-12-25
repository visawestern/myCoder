import SwiftUI
import MyCoderCore
import MyCoderServices

/// Sidebar group for standalone chats — conversations that do not belong to
/// any project (audit 2026-09-08, user directive: such chats used to disappear
/// because nothing listed them). Persisted in the global DB; synthetic
/// workspace keeps SessionTaskRow happy.

// MARK: - Sub-agent chats nested under their parent

/// Disclosure row under a chat that spawned sub-agents: chevron + count.
/// The primary retains its existing persisted expansion; each secondary
/// uses its own transient disclosure, without a shared preference write.
package struct SubagentDisclosure: View {
    package let parentSessionID: String
    package let children: [ChatSession]
    package var workspace: Workspace? = nil
    package var isStandalone: Bool = false
    @EnvironmentObject package var appState: AppState
    private var scene = WorkspaceSidebarSceneAccess()
    @State private var localExpanded = false

    package init(parentSessionID: String, children: [ChatSession], workspace: Workspace? = nil,
                 isStandalone: Bool = false) {
        self.parentSessionID = parentSessionID
        self.children = children
        self.workspace = workspace
        self.isStandalone = isStandalone
    }

    private var isExpanded: Bool {
        scene.isSecondary ? localExpanded : appState.expandedSidebarChatIDs.contains(parentSessionID)
    }

    package var body: some View {
        if !children.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if scene.isSecondary {
                            localExpanded.toggle()
                        } else if scene.activeAdmitted {
                            appState.toggleSidebarChatExpansion(parentSessionID)
                        }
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
                        SubagentSidebarRow(session: child, workspace: workspace, isStandalone: isStandalone)
                    }
                }
            }
        }
    }
}

/// One sub-agent chat in the sidebar. It opens the transcript read-only:
/// the child is driven by its parent agent, so the composer is disabled.
package struct SubagentSidebarRow: View {
    package let session: ChatSession
    package var workspace: Workspace? = nil
    package var isStandalone: Bool = false
    @EnvironmentObject package var appState: AppState
    private var scene = WorkspaceSidebarSceneAccess()
    @State private var isHovered = false

    package init(session: ChatSession, workspace: Workspace? = nil, isStandalone: Bool = false) {
        self.session = session
        self.workspace = workspace
        self.isStandalone = isStandalone
    }

    private var isSelected: Bool {
        scene.isChatSelected(session, workspace: workspace, isStandalone: isStandalone)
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

    package var body: some View {
        WorkspaceSidebarSelectionButton(selection: scene.chatSelectionAction(session, workspace: workspace, isStandalone: isStandalone)) {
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
