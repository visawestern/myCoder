import SwiftUI

package enum TaskHeaderVisibility {
    /// Решает, показывать ли заголовок задачи.
    ///
    /// - Input: `selectedSession` — выбранный чат или nil.
    /// - Output: true, если чат выбран.
    /// - What: заголовок скрыт, когда чата нет.
    /// - Dependencies: нет.
    package static func shouldShow(selectedSession: ChatSession?) -> Bool {
        selectedSession != nil
    }
}

package struct TopBarView: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.chatExportWindowID) private var chatExportWindowID
    @Environment(WorkspacePanelVisibilityPresentation.self) private var scenePanelVisibility: WorkspacePanelVisibilityPresentation?
    @State private var copiedScope: ChatExportScope?

    private var panelLayout: any WorkspacePanelVisibilityBacking {
        WorkspacePanelVisibilityPresentation.resolved(scenePanelVisibility, fallback: appState.layout)
    }

    package var body: some View {
        HStack(spacing: 12) {
            // Sidebar toggle — always visible
            WorkspaceSidebarToggle()

            // Session title — only when session is selected
            if let session = appState.selectedSession {
                Text(session.title)
                    .interfaceFont(size: 14, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                    .lineLimit(1)
            }

            // Workspace folder badge — only when workspace is selected
            if let workspace = appState.selectedWorkspace {
                HStack(spacing: 4) {
                    Image(systemName: ProjectlessWorkspaceLogic.isProjectless(workspace)
                          ? "bubble.left.and.bubble.right"
                          : "folder.fill")
                        .interfaceFont(size: 10)
                    Text(ProjectlessWorkspaceLogic.isProjectless(workspace)
                         ? L.t("No project")
                         : workspace.name)
                        .interfaceFont(size: 11, weight: .medium)
                }
                .foregroundColor(Color.mimo.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.mimo.surfaceHover)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            // Branch badge — when project is selected
            if ProjectHeaderContextLogic.shouldShowBranch(
                selectedWorkspace: appState.selectedWorkspace != nil,
                selectedLegacyProject: appState.selectedProject != nil
            ) {
                HStack(spacing: 4) {
                    Image(systemName: "command")
                        .interfaceFont(size: 10)
                    Text(appState.gitBranch)
                        .interfaceFont(size: 11, design: .monospaced)
                }
                .foregroundColor(Color.mimo.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.mimo.surfaceHover)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            // Подпись «myCoder» без открытого проекта больше не рисуется здесь:
            // она всегда видна в нативном заголовке окна (NativeTitlebarTabs).

            // Вкладки чатов живут выше этой строки в контенте окна
            // (NativeTitlebarTabsContent) — сразу за «светофором».
            // Task board for the selected project (spec-wizard projects keep
            // their tasks after setup, so this must stay reachable).
            if let workspace = appState.selectedWorkspace,
               workspace.id != ChatSession.standaloneProjectKey {
                ProjectTasksButton(workspace: workspace)
            }

            // Session goal badge with live checklist progress (roadmap G).
            if HeaderGoalProgressLogic.shouldShow(
                selectedSession: appState.selectedSession,
                goal: appState.currentSessionGoal,
                steps: appState.currentSteps
            ),
               let badge = HeaderGoalProgressLogic.badgeText(
                goal: appState.currentSessionGoal,
                steps: appState.currentSteps
               ) {
                HeaderGoalChecklistBadge(
                    badge: badge,
                    goal: appState.currentSessionGoal,
                    steps: appState.currentSteps
                )
            }

            if let notice = appState.shellActionNotice {
                HStack(spacing: 4) {
                    Image(systemName: appState.shellActionNoticeTone == .error
                          ? "exclamationmark.triangle"
                          : appState.shellActionNoticeTone == .warning
                            ? "minus.circle"
                            : "checkmark.circle")
                        .interfaceFont(size: 10)
                    Text(notice)
                        .interfaceFont(size: 11)
                        .lineLimit(1)
                }
                .foregroundColor(
                    appState.shellActionNoticeTone == .error
                        ? Color.mimo.error
                        : appState.shellActionNoticeTone == .warning
                            ? Color.mimo.warning
                            : Color.mimo.success
                )
                .transition(.opacity)
            }

            Spacer()

            // Copy / save the entire chat — eight variants in one dropdown.
            // Only when a session is selected.
            if let session = appState.selectedSession {
                Menu {
                    ForEach(ChatExportVariant.allCases.filter(\.isCopy)) { variant in
                        Button(variant.menuTitle) { exportChat(variant, sessionID: session.id) }
                    }
                    Divider()
                    ForEach(ChatExportVariant.allCases.filter { !$0.isCopy }) { variant in
                        Button(variant.menuTitle) { exportChat(variant, sessionID: session.id) }
                    }
                } label: {
                    Image(systemName: chatCopied ? "checkmark" : "doc.on.doc")
                        .interfaceFont(size: 14)
                        .foregroundColor(chatCopied ? Color.mimo.success : Color.mimo.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t("Copy or save the chat — 8 formats"))
            }

            // Browser hide/show: the panel is per chat and its AntiBrowser tab
            // stays alive when hidden, so one click re-opens the SAME page
            // (login + in-flight stream) instead of starting a new web turn.
            if let browserAction = appState.webBrowserToggleAction {
                TopBarButton(
                    icon: "globe",
                    label: L.t(AppLocalizationKey.locBrowser),
                    isActive: browserAction == .hide,
                    action: { appState.toggleWebBrowserPanel() }
                )
                .help(browserAction == .hide
                      ? L.t(AppLocalizationKey.locBrowserHide)
                      : L.t(AppLocalizationKey.locBrowserShow))
            }

            // Action buttons — always visible
            TopBarButton(
                icon: "flag",
                label: L.t(AppLocalizationKey.locGoal),
                isActive: panelLayout.showGoal,
                action: { panelLayout.showGoal.toggle() }
            )

            // Терминал — только иконка с тултипом (owner 2026-12-15:
            // подпись съедала место, рядом встала кнопка консоли).
            TopBarButton(
                icon: "terminal",
                label: L.t(AppLocalizationKey.locTerminal),
                isActive: panelLayout.showTerminal,
                showsLabel: false,
                action: { panelLayout.showTerminal.toggle() }
            )
            .help(L.t(AppLocalizationKey.locTerminal))

            // Консоль и правая панель «Проекты» взаимоисключающие;
            // левый сайдбар не зависит от этого переключателя.
            TopBarButton(
                icon: "sparkle",
                label: L.t("Generation log"),
                isActive: panelLayout.consoleVisible,
                showsLabel: false,
                action: {
                    withAnimation {
                        panelLayout.activateConsole(.toolbar(hasSelectedChat: appState.selectedSession != nil))
                    }
                }
            )
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(appState.selectedSession == nil)
            .accessibilityIdentifier("chatConsoleToggle")
            .help(L.t("Generation log") + " (⌘⌥C)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.mimo.surface)
        .onReceive(NotificationCenter.default.publisher(for: .copyEntireChatCompleted)) { note in
            guard let exportScope, exportScope.matches(note) else { return }
            withAnimation { copiedScope = exportScope }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard copiedScope == exportScope else { return }
                withAnimation { copiedScope = nil }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .copyEntireChatUnavailable)) { note in
            guard exportScope?.matches(note) == true else { return }
            withAnimation { copiedScope = nil }
        }
    }

    private var chatCopied: Bool {
        guard let exportScope else { return false }
        return copiedScope == exportScope
    }

    private var exportScope: ChatExportScope? {
        ChatExportScope(windowID: chatExportWindowID, sessionID: appState.selectedSession?.id)
    }

    /// Ask the chat panel to copy or save this chat in the chosen variant.
    /// Input: menu variant and the chat the menu was drawn for. Output: none.
    /// Dependencies: the `.exportChat` notification.
    /// - Input: `variant` and captured `sessionID`.
    /// - Output: нет
    /// - What: dispatch a menu choice only to its original window and still-selected chat.
    /// - Dependencies: `ChatExportScope`, `NotificationCenter.default`.
    private func exportChat(_ variant: ChatExportVariant, sessionID: String) {
        guard appState.selectedSession?.id == sessionID, let exportScope else { return }
        NotificationCenter.default.post(exportScope.request(variant))
    }
}

package struct TopBarButton: View {
    package let icon: String
    package let label: String
    package let isActive: Bool
    /// Показывать ли текстовую подпись рядом с иконкой; false — только
    /// иконка (подпись остаётся тултипом у вызывающего).
    package var showsLabel = true
    package let action: () -> Void

    package var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .interfaceFont(size: 14)

                if showsLabel {
                    Text(label)
                        .interfaceFont(size: 12, weight: isActive ? .semibold : .regular)
                }
            }
            .foregroundColor(isActive ? Color.mimo.brand : Color.mimo.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isActive ? Color.mimo.brand.opacity(0.2) : Color.clear)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isActive ? Color.mimo.brand.opacity(0.5) : Color.mimo.border, lineWidth: 1)
            )
        }
        .buttonStyle(HandCursorButtonStyle())
    }
}

/// Goal badge with live `n/m` progress and an expandable step checklist
/// (roadmap item G). Without steps it renders as the plain goal badge.
package struct HeaderGoalChecklistBadge: View {
    package let badge: String
    package let goal: String?
    package let steps: [TaskStep]
    @State private var showSteps = false

    package var body: some View {
        Button(action: { if !steps.isEmpty { showSteps.toggle() } }) {
            HStack(spacing: 6) {
                Text(badge)
                    .interfaceFont(size: 11, weight: .medium)
                if let fraction = HeaderGoalProgressLogic.progressFraction(steps: steps) {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .frame(width: 44)
                }
            }
            .foregroundColor(Color.mimo.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.mimo.brand.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(goal ?? badge)
        .popover(isPresented: $showSteps, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(steps) { step in
                    HStack(spacing: 6) {
                        Image(systemName: HeaderGoalProgressLogic.stepIconName(for: step.status))
                            .interfaceFont(size: 10)
                            .foregroundColor(step.status == .completed ? Color.mimo.success : Color.mimo.textSecondary)
                        Text(step.title)
                            .interfaceFont(size: 12)
                            .foregroundColor(Color.mimo.textPrimary)
                            .lineLimit(2)
                    }
                }
            }
            .padding(12)
            .frame(minWidth: 220, maxWidth: 340)
        }
    }
}

/// Both chrome variants toggle the same scene-owned visibility that
/// ContentView reads. Standalone previews retain their AppState fallback.
private struct WorkspaceSidebarToggle: View {
    @EnvironmentObject private var appState: AppState
    @Environment(WorkspaceSidebarVisibility.self) private var sidebarVisibility: WorkspaceSidebarVisibility?

    var body: some View {
        if let sidebarVisibility {
            @Bindable var visibility = sidebarVisibility
            control(visibility: $visibility.isVisible)
        } else {
            control(visibility: $appState.sidebarVisible)
        }
    }

    /// - Input: the scene binding, or the existing standalone fallback.
    /// - Output: the same passive control in either window header.
    /// - What: resolves the live appearance and label only at the app boundary.
    /// - Dependencies: Color.mimo, localization.
    private func control(visibility: Binding<Bool>) -> WorkspaceSidebarVisibilityControl {
        WorkspaceSidebarVisibilityControl(visibility: visibility,
                                          visibleColor: Color.mimo.brand,
                                          hiddenColor: Color.mimo.textSecondary,
                                          helpText: L.t(AppLocalizationKey.workspacesTitle))
    }
}

/// Presentation-only control for the left sidebar; the binding supplied by
/// the caller is the sole writable state. It never switches a project/chat.
@MainActor
package struct WorkspaceSidebarVisibilityControl: View {
    @Binding private var isVisible: Bool
    private let visibleColor: Color
    private let hiddenColor: Color
    private let helpText: String

    package init(visibility: Binding<Bool>, visibleColor: Color,
                 hiddenColor: Color, helpText: String) {
        _isVisible = visibility
        self.visibleColor = visibleColor
        self.hiddenColor = hiddenColor
        self.helpText = helpText
    }

    /// - Input: the control's existing visibility binding.
    /// - Output: the opposite visibility in that binding only.
    /// - What: handles the sidebar button without any other window state.
    /// - Dependencies: Binding.
    package func toggleVisibility() {
        isVisible.toggle()
    }

    package var body: some View {
        Button {
            withAnimation { toggleVisibility() }
        } label: {
            Image(systemName: "sidebar.left")
                .interfaceFont(size: 14)
                .foregroundColor(isVisible ? visibleColor : hiddenColor)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(helpText)
    }
}

package struct ChatPanelCompactHeader: View {
    @EnvironmentObject package var appState: AppState
    @Environment(WorkspacePanelVisibilityPresentation.self) private var scenePanelVisibility: WorkspacePanelVisibilityPresentation?

    private var panelLayout: any WorkspacePanelVisibilityBacking {
        WorkspacePanelVisibilityPresentation.resolved(scenePanelVisibility, fallback: appState.layout)
    }

    package var body: some View {
        HStack(spacing: 12) {
            WorkspaceSidebarToggle()

            Spacer()

            Button(action: { panelLayout.showGoal.toggle() }) {
                Image(systemName: "sidebar.right")
                    .interfaceFont(size: 14)
                    .foregroundColor(panelLayout.showGoal ? Color.mimo.brand : Color.mimo.textSecondary)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t("Git tools & progress"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.mimo.backgroundAlt)
        .overlay(
            Rectangle()
                .fill(Color.mimo.border)
                .frame(height: 1),
            alignment: .bottom
        )
    }
}


/// Opens the spec task board only for projects that actually have a wizard
/// draft; empty projects must not be turned into wizard projects by a click.
private struct ProjectTasksButton: View {
    @EnvironmentObject package var appState: AppState
    package let workspace: Workspace
    private struct DraftLookup: Hashable {
        let owner: ObjectIdentifier
        let projectID: String
        let path: String
    }

    @State private var availableDraft: DraftLookup?

    package var body: some View {
        let lookup = DraftLookup(owner: ObjectIdentifier(appState), projectID: workspace.id, path: workspace.path)
        Group {
            if availableDraft == lookup {
                Button {
                    appState.openProjectTasks(for: workspace)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checklist")
                            .interfaceFont(size: 10)
                        Text(L.t("Project tasks"))
                            .interfaceFont(size: 11, weight: .medium)
                    }
                    .foregroundColor(Color.mimo.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.mimo.surfaceHover)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t("Project tasks"))
                .accessibilityIdentifier("projectTasks.open")
            }
        }
        .task(id: lookup) {
            availableDraft = appState.canOpenProjectTasks(for: workspace) ? lookup : nil
        }
    }
}
