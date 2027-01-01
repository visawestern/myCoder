import SwiftUI
import AppKit

package struct SidebarView: View {
    @EnvironmentObject package var appState: AppState
    private var scene = WorkspaceSidebarSceneAccess()
    @Environment(WorkspaceSidebarPresentation.self) private var windowPresentation: WorkspaceSidebarPresentation?
    @State private var showNewProjectMenu = false
    @State private var newProjectAdmission: (() -> Bool)?
    @State private var notificationOutsideOwner = NotificationOutsideClickOwner()
    
    package var body: some View {
        @Bindable var presentation = windowPresentation ?? appState.sidebar.presentation
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                SidebarActionRow(icon: SidebarLayout.newTaskIcon, label: L.t("New task"), shortcut: "⌘N") {
                    guard scene.activeAdmitted else { return }
                    appState.startNewTask(in: appState.selectedWorkspace)
                }
                SidebarActionRow(icon: "bubble.left.and.bubble.right", label: L.t("New chat without a project")) {
                    guard scene.activeAdmitted else { return }
                    appState.startProjectlessTask()
                }
                if !scene.isSecondary {
                    newProjectActionRow
                    SidebarActionRow(icon: "folder", label: L.t(AppLocalizationKey.locOpenProject), shortcut: "⌘O") {
                        let admit = scene.captureAdmission()
                        guard !scene.isSecondary, admit() else { return }
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        panel.prompt = L.t("Open")
                        panel.message = L.t(AppLocalizationKey.locSelectFolder)
                        Task { @MainActor in
                            if await SheetModalSupport.panel(panel) == .OK, let url = panel.url, !scene.isSecondary, admit() {
                                appState.addWorkspace(path: url.path)
                            }
                        }
                    }
                }
            }
            .disabled(!scene.activeVisible)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 8)
            
            Divider()
                .padding(.horizontal, 12)
            
            WorkspacesSectionHeader()
                .padding(.horizontal, 10)
                .padding(.top, 8)
            
            if presentation.showWorkspaceSearchField {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                    TextField(L.t("Filter workspaces"), text: $presentation.workspaceFilterQuery)
                        .zcodeTextFieldStyle()
                        .interfaceFont(size: 12)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
            
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // The "no project" option: chats that are not tied to any
                    // project folder. It is the project picker's entry for the
                    // project-less mode and a shortcut to a project-less chat.
                    NoProjectRow()
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                    if presentation.workspaceViewMode == .grid {
                        if presentation.workspacesSectionExpanded {
                            WorkspaceGridView(workspaces: appState.displayedWorkspaces(presentation: presentation, selectedPath: scene.displayed.scope.projectPath))
                                .padding(.horizontal, 10)
                                .padding(.top, 4)
                        }
                        // A chat without a project keeps its own top-level row
                        // even in grid mode (F71), so it stays visible.
                        ForEach(appState.sidebarTreeItems(presentation: presentation, selectedPath: scene.displayed.scope.projectPath)) { item in
                            if case .projectlessChat(let node) = item {
                                ProjectlessChatRow(node: node)
                            }
                        }
                    } else {
                        // One tree, one pass: projects with their chats and
                        // every project-less chat as its own top-level row
                        // (F71). A chat can never show up twice.
                        ForEach(appState.sidebarTreeItems(presentation: presentation, selectedPath: scene.displayed.scope.projectPath)) { item in
                            switch item {
                            case .project(let node):
                                if presentation.workspacesSectionExpanded {
                                    WorkspaceSidebarSection(
                                        workspace: node.workspace,
                                        sessions: node.sessions,
                                        isPinned: node.isPinned,
                                        childrenByParentID: node.childrenByParentID,
                                        startsExpanded: scene.isWorkspaceSelected(node.workspace)
                                    )
                                }
                            case .projectlessChat(let node):
                                ProjectlessChatRow(node: node)
                            }
                        }

                        if appState.displayedWorkspaces(presentation: presentation, selectedPath: scene.displayed.scope.projectPath).isEmpty && appState.sidebarProjectlessSessions.isEmpty {
                            Text(appState.workspaces.isEmpty ? L.t("No workspaces") : "No matching workspaces")
                                .interfaceFont(size: 12)
                                .foregroundColor(Color.mimo.textMuted)
                                .padding(.horizontal, 14)
                                .padding(.top, 8)
                        }
                    }
                }
            }
            
            if scene.activeVisible && appState.uiServices.visibleProseOpeningTiming.isEnabled {
                PassiveVisibleProseTimingReadout(timing: appState.uiServices.visibleProseOpeningTiming)
            }
            if !scene.isSecondary { SidebarFooterView() }
        }
        .background(Color.mimo.backgroundAlt)
        .onChange(of: scene.activeVisible) { _, allowed in
            if !allowed {
                showNewProjectMenu = false
                newProjectAdmission = nil
            }
        }
        .popover(isPresented: notificationsVisibility, arrowEdge: .trailing) {
            NotificationsSheet(isPresented: notificationsVisibility, outsideOwner: notificationOutsideOwner)
                .environmentObject(appState)
                .environment(appState.environment)
                .environment(appState.uiServices)
        }
        .sheet(isPresented: overviewVisibility) {
            WorkspacesOverviewSheet()
                .environmentObject(appState)
                .environment(appState.environment)
                .environment(appState.uiServices)
        }
    }
    
    /// The actual sheet reads and dismisses its own scene's presentation
    /// flag. Standalone consumers keep the existing AppState binding.
    private var overviewVisibility: Binding<Bool> {
        guard !scene.isSecondary else { return .constant(false) }
        if let windowPresentation {
            @Bindable var scopedPresentation = windowPresentation
            return $scopedPresentation.showWorkspacesOverview
        }
        return $appState.showWorkspacesOverview
    }

    private var notificationsVisibility: Binding<Bool> {
        scene.isSecondary ? .constant(false) : $appState.showNotifications
    }

    private var newProjectActionRow: some View {
        Button {
            let admit = scene.captureAdmission()
            guard !scene.isSecondary, admit() else { return }
            newProjectAdmission = showNewProjectMenu ? nil : admit
            showNewProjectMenu.toggle()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.plus")
                    .interfaceFont(size: 13)
                    .frame(width: 18)
                    .foregroundColor(Color.mimo.textSecondary)
                Text(L.t(AppLocalizationKey.locNewProject))
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer()
                Text("⌘⇧P")
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                Image(systemName: "chevron.down")
                    .interfaceFont(size: 8, weight: .semibold)
                    .foregroundColor(Color.mimo.textMuted)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(showNewProjectMenu ? Color.mimo.surfaceHover : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t("Create an empty project or set up a project plan"))
        .popover(isPresented: Binding(get: { !scene.isSecondary && scene.activeVisible && showNewProjectMenu },
                                         set: { showNewProjectMenu = $0 }), arrowEdge: .bottom) {
            NewProjectTypeMenu { mode in
                guard !scene.isSecondary, let admit = newProjectAdmission, admit() else { return }
                showNewProjectMenu = false
                newProjectAdmission = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    guard !scene.isSecondary, admit() else { return }
                    appState.beginProjectCreation(mode: mode)
                }
            }
            .environmentObject(appState)
            .environment(appState.environment)
            .environment(appState.uiServices)
        }
    }
}














