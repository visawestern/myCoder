import SwiftUI
import AppKit
package struct WorkspacesSectionHeader: View {
    @EnvironmentObject package var appState: AppState
    @Environment(WorkspaceSidebarPresentation.self) private var windowPresentation: WorkspaceSidebarPresentation?
    private var scene = WorkspaceSidebarSceneAccess()

    private var presentation: WorkspaceSidebarPresentation {
        windowPresentation ?? appState.sidebar.presentation
    }
    
    private var archivePresented: Binding<Bool> {
        guard !scene.isSecondary else { return .constant(false) }
        guard let windowPresentation else { return $appState.showArchivePopover }
        @Bindable var scoped = windowPresentation
        return $scoped.showArchivePopover
    }

    package var body: some View {
        let archive = archivePresented
        WorkspaceArchivePopoverPresenter(isPresented: archive) {
            fullWorkspaceToolbar
        } compact: {
            compactWorkspaceToolbar
        } popup: {
            ArchivedProjectsPopover(presentation: archive)
                .environmentObject(appState)
                .environment(appState.environment)
                .environment(appState.uiServices)
        }
    }

    /// Open only this scene's passive overview; existing standalone
    /// consumers continue to use their AppState presentation flag.
    /// - Input: either header variant's overview action.
    /// - Output: that window's overview visibility.
    /// - What: never selects or modifies a workspace or chat.
    /// - Dependencies: WorkspaceSidebarPresentation; standalone AppState fallback.
    private func openOverview() {
        guard !scene.isSecondary, scene.activeAdmitted else { return }
        if let windowPresentation {
            windowPresentation.openWorkspacesOverview()
        } else {
            appState.showWorkspacesOverview = true
        }
    }

    private var fullWorkspaceToolbar: some View {
        HStack(spacing: 6) {
            Button(action: { withAnimation { presentation.workspacesSectionExpanded.toggle() } }) {
                Image(systemName: presentation.workspacesSectionExpanded ? "chevron.down" : "chevron.right")
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.textMuted)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(presentation.workspacesSectionExpanded ? L.t(AppLocalizationKey.locCollapseWorkspaces) : L.t(AppLocalizationKey.locExpandWorkspaces))

            if !scene.isSecondary {
                Button(action: openOverview) {
                    Image(systemName: SidebarLayout.workspacesExpandIcon)
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locAllWorkspaces))
            }

            Spacer(minLength: 4)
            if !scene.isSecondary { archiveButton }
            sortMenu
            filterMenu
            searchButton
            viewModeButton
        }
    }

    private var compactWorkspaceToolbar: some View {
        HStack(spacing: 6) {
            Button(action: { withAnimation { presentation.workspacesSectionExpanded.toggle() } }) {
                Image(systemName: presentation.workspacesSectionExpanded ? "chevron.down" : "chevron.right")
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.textMuted)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(presentation.workspacesSectionExpanded ? L.t(AppLocalizationKey.locCollapseWorkspaces) : L.t(AppLocalizationKey.locExpandWorkspaces))

            Spacer(minLength: 4)
            Menu {
                workspaceOverflowMenu
            } label: {
                Image(systemName: "ellipsis.vertical")
                    .interfaceFont(size: 13, weight: .semibold)
                    .foregroundColor(Color.mimo.textSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(L.t(AppLocalizationKey.locWorkspaceActions))
        }
    }

    @ViewBuilder
    private var workspaceOverflowMenu: some View {
        Button {
            withAnimation { presentation.workspacesSectionExpanded.toggle() }
        } label: {
            Label(presentation.workspacesSectionExpanded ? L.t(AppLocalizationKey.locCollapseWorkspaces) : L.t(AppLocalizationKey.locExpandWorkspaces),
                  systemImage: presentation.workspacesSectionExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
        }
        if !scene.isSecondary {
            Button(action: openOverview) {
                Label(L.t(AppLocalizationKey.locAllWorkspaces), systemImage: SidebarLayout.workspacesExpandIcon)
            }
            WorkspaceArchivePopoverControls.trigger(isPresented: archivePresented) {
                Label(L.t(AppLocalizationKey.locArchivedProjects), systemImage: "archivebox")
            }
        }
        Menu(L.t(AppLocalizationKey.locSortWorkspaces)) {
            ForEach(WorkspaceSortOrder.allCases) { order in
                Button {
                    presentation.workspaceSortOrder = order
                } label: {
                    Label(order.rawValue, systemImage: presentation.workspaceSortOrder == order ? "checkmark" : "")
                }
            }
        }
        Menu(L.t(AppLocalizationKey.locFilterWorkspaces)) {
            ForEach(WorkspaceFilterPreset.allCases, id: \.self) { preset in
                Button {
                    presentation.workspaceFilterPreset = preset
                } label: {
                    Label(preset.rawValue, systemImage: presentation.workspaceFilterPreset == preset ? "checkmark" : "")
                }
            }
        }
        Button {
            withAnimation {
                presentation.toggleSearch()
            }
        } label: {
            Label(presentation.showWorkspaceSearchField ? L.t(AppLocalizationKey.locHideWorkspaceSearch) : L.t(AppLocalizationKey.locShowWorkspaceSearch),
                  systemImage: SidebarLayout.workspacesSearchIcon)
        }
        Button {
            withAnimation {
                presentation.workspaceViewMode = presentation.workspaceViewMode == .list ? .grid : .list
            }
        } label: {
            Label(presentation.workspaceViewMode == .list ? L.t(AppLocalizationKey.locShowGrid) : L.t(AppLocalizationKey.locShowList),
                  systemImage: presentation.workspaceViewMode == .list ? SidebarLayout.workspacesViewGridIcon : SidebarLayout.workspacesViewListIcon)
        }
    }

    private var archiveButton: some View {
        WorkspaceArchivePopoverControls.trigger(isPresented: archivePresented) {
            Image(systemName: "archivebox")
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.locArchivedProjects))
    }

    private var sortMenu: some View {
        Menu {
            ForEach(WorkspaceSortOrder.allCases) { order in
                Button(action: { presentation.workspaceSortOrder = order }) {
                    HStack {
                        Text(order.rawValue)
                        if presentation.workspaceSortOrder == order { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            Image(systemName: SidebarLayout.workspacesFilterIcon)
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(L.t(AppLocalizationKey.locSortWorkspaces))
    }

    private var filterMenu: some View {
        Menu {
            ForEach(WorkspaceFilterPreset.allCases, id: \.self) { preset in
                Button(action: { presentation.workspaceFilterPreset = preset }) {
                    HStack {
                        Text(preset.rawValue)
                        if presentation.workspaceFilterPreset == preset { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            Image(systemName: presentation.workspaceFilterPreset == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .interfaceFont(size: 11)
                .foregroundColor(presentation.workspaceFilterPreset != .all ? Color.mimo.brand : Color.mimo.textMuted)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(L.t("Filter: %@", presentation.workspaceFilterPreset.rawValue))
    }

    private var searchButton: some View {
        Button(action: {
            withAnimation {
                presentation.toggleSearch()
            }
        }) {
            Image(systemName: SidebarLayout.workspacesSearchIcon)
                .interfaceFont(size: 11)
                .foregroundColor(presentation.showWorkspaceSearchField ? Color.mimo.brand : Color.mimo.textMuted)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.locFilterWorkspaces))
    }

    private var viewModeButton: some View {
        Button(action: {
            withAnimation {
                presentation.workspaceViewMode = presentation.workspaceViewMode == .list ? .grid : .list
            }
        }) {
            Image(systemName: presentation.workspaceViewMode == .list ? SidebarLayout.workspacesViewGridIcon : SidebarLayout.workspacesViewListIcon)
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t("Toggle list/grid view"))
    }
}

package struct SidebarActionRow: View {
    package let icon: String
    package let label: String
    package var shortcut: String? = nil
    package let action: () -> Void
    
    package var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .interfaceFont(size: 13)
                    .frame(width: 18)
                    .foregroundColor(Color.mimo.textSecondary)
                Text(label)
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
    }
}

/// A chat without a project. It is rendered as a top-level row — like a
/// project row, but with a chat icon — so project chats and project-less
/// chats never mix (F71).

package struct NoProjectRow: View {
    @EnvironmentObject package var appState: AppState
    private var scene = WorkspaceSidebarSceneAccess()
    @State private var isHovered = false

    private var isSelected: Bool {
        scene.isProjectlessSelected
    }

    private var localDirectoryLabel: String {
        isSelected ? (scene.displayed.scope.chatDirectory ?? ChatSession.standaloneProjectKey)
            : ChatSession.standaloneProjectKey
    }

    package var body: some View {
        WorkspaceSidebarSelectionButton(selection: scene.noProjectSelectionAction()) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color.mimo.brand.opacity(0.18))
                        .frame(width: 28, height: 28)
                    Image(systemName: "bubble.left.and.bubble.right")
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.brand)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(L.t("No project"))
                        .interfaceFont(size: 12, weight: .medium)
                        .foregroundColor(isSelected ? Color.mimo.textPrimary : Color.mimo.textSecondary)
                        .lineLimit(1)
                    Text(scene.isSecondary ? localDirectoryLabel : appState.toolWorkingDirectory)
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.textMuted)
                        .lineLimit(1)
                        .truncationMode(.head)
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark")
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.brand)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(isHovered ? Color.mimo.surfaceHover : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
        .onHover { isHovered = $0 }
        .help(L.t("Chats that are not tied to a project folder"))
        .accessibilityIdentifier("sidebar.noProject")
    }
}

/// Small spinner shown before a chat title while that chat's model turn is
/// still running, even when the user is reading another chat.

package struct BackgroundActivityIndicator: View {
    package var body: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .controlSize(.mini)
            .scaleEffect(0.65)
            .frame(width: 10, height: 10)
            .help(L.t("The model is still answering in this chat"))
            .accessibilityLabel(L.t("The model is still answering in this chat"))
    }
}
