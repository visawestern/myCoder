import SwiftUI
import MyCoderCore
import MyCoderStorage

private struct ChatExportWindowKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    var chatExportWindowID: UUID? {
        get { self[ChatExportWindowKey.self] }
        set { self[ChatExportWindowKey.self] = newValue }
    }
}

package struct ContentView: View {
    private let loadInitialContent: (@MainActor () async -> Void)?

    package init(loadInitialContent: (@MainActor () async -> Void)? = nil) {
        self.loadInitialContent = loadInitialContent
    }

    @EnvironmentObject package var appState: AppState
    @Environment(WorkspaceSidebarVisibility.self) private var sidebarVisibility: WorkspaceSidebarVisibility?
    @Environment(WorkspacePanelWidthPresentation.self) private var panelWidths: WorkspacePanelWidthPresentation?
    @Environment(WorkspaceConsolePlacementPresentation.self) private var consolePlacement: WorkspaceConsolePlacementPresentation?
    @Environment(WorkspacePanelVisibilityPresentation.self) private var scenePanelVisibility: WorkspacePanelVisibilityPresentation?
    @Environment(WorkspaceSceneSelectionPresentation.self) private var sceneSelection: WorkspaceSceneSelectionPresentation?
    @Environment(WorkspacePassiveVisualHistoryPresentation.self) private var sceneVisualHistory: WorkspacePassiveVisualHistoryPresentation?
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @State private var apiPendingMessage: String?
    @State private var chatExportWindowID = UUID()
    /// Стартовый сплеш (1.5 с): ток по дорожкам логотипа, затем растворение.
    @State private var showSplash = SplashTimeline.isEnabled()

    /// Persisted, user-resizable sidebar width (plan Раздел 11 Блок 1).
    @AppStorage("sidebarWidth") private var storedSidebarWidth: Double = 260
    private let sidebarMinWidth: Double = 200
    private let sidebarMaxWidth: Double = 420
    private let sidebarDefaultWidth: Double = 260
    /// Ширина консоли чата — свой правый сайдбар, тянется мышью (owner 2026-12-17).
    @AppStorage("chatConsoleWidth") private var storedConsoleWidth: Double = SidebarResizeLogic.consoleDefaultWidth

    private var panelLayout: any WorkspacePanelVisibilityBacking {
        WorkspacePanelVisibilityPresentation.resolved(scenePanelVisibility, fallback: appState.layout)
    }

    private var backendSelection: WorkspaceSceneSelectionSnapshot { appState.workspaceSceneBackendSelection }
    private var isPrimaryScene: Bool { scenePanelVisibility?.isPrimaryBacked ?? true }

    private var displayedSelection: WorkspaceSceneSelectionSnapshot {
        sceneSelection?.displayed(backend: backendSelection, isPrimary: isPrimaryScene) ?? backendSelection
    }

    private var canMountActiveWorkspace: Bool {
        if sceneSelection == nil, scenePanelVisibility == nil, sceneID == nil { return true }
        guard let sceneSelection, let panel = scenePanelVisibility,
              panel.ownerID == sceneSelection.ownerID else { return false }
        return sceneSelection.allowsActiveBackend(backend: backendSelection, sceneID: sceneID,
                                                  bridge: appState.databaseBridge, isPrimary: panel.isPrimaryBacked)
    }

    /// Shared modal flags belong to the original primary's live, exact scope.
    /// A direct content mount preserves its existing presentation behavior.
    private var presentationReceipt: WorkspaceActivePresentationReceipt? {
        if sceneSelection == nil, scenePanelVisibility == nil, sceneID == nil { return .direct }
        guard let sceneSelection, let panel = scenePanelVisibility, let sceneID,
              panel.isPrimaryBacked, let liveID = panel.livePresentationID,
              WorkspaceSceneSelectionPresentation.admitsActiveBackend(scene: sceneSelection, sceneID: sceneID,
                  panel: panel, backend: backendSelection, bridge: appState.databaseBridge) else { return nil }
        return .scene(ownerID: sceneID, presentationID: liveID, localVisitID: sceneSelection.selection?.visitID,
                      backendVisit: appState.workspaceSceneBackendVisit, backendScope: backendSelection.scope)
    }

    /// - Input: live backend identity, prepared generation and scene role.
    /// - Output: the current local display snapshot.
    /// - What: the primary follows the backend, secondary exact selection remains independent.
    /// - Dependencies: scene selection, bridge identity and role.
    private func observeSceneBackend() {
        sceneSelection?.observeBackend(backendSelection, sceneID: sceneID,
                                       bridge: appState.databaseBridge, isPrimary: isPrimaryScene)
    }

    private var sidebarWidth: Binding<Double> {
        panelWidths?.binding(for: .sidebar, persisted: $storedSidebarWidth) ?? $storedSidebarWidth
    }
    private var consoleWidth: Binding<Double> {
        panelWidths?.binding(for: .console, persisted: $storedConsoleWidth) ?? $storedConsoleWidth
    }

    package var body: some View {
        WorkspacePanelShell(
            sidebarVisible: sidebarVisibility?.isVisible ?? appState.sidebarVisible,
            sidebarWidth: sidebarWidth,
            admitsActiveWorkspace: { canMountActiveWorkspace },
            showingProjects: { panelLayout.showGoal }, consoleVisible: { panelLayout.consoleVisible },
            hasSelectedChat: { appState.selectedSession != nil },
            borderColor: Color.mimo.border, backgroundColor: Color.mimo.background,
            chatExportWindowID: chatExportWindowID,
            sidebar: { SidebarView() },
            sidebarResize: {
                SidebarResizeHandle(width: sidebarWidth, minWidth: sidebarMinWidth,
                                    maxWidth: sidebarMaxWidth, defaultWidth: sidebarDefaultWidth)
            },
            center: {
                Group {
                    if canMountActiveWorkspace {
                        activeWorkspaceCenter
                    } else {
                        readOnlyWorkspaceCenter
                    }
                }
            },
            rightProjects: { RightPanelView() })
        // Вкладки проектов — во всю строку заголовка окна сразу за «светофором»
        // (toolbar `unifiedCompact` без системной надписи, см. MyCoderApp).
        .modifier(TitlebarTabsToolbar())
        .environment(\.interfaceFontScale, appState.settings.zoom.fontScale)
        .environment(\.contextInterfaceLanguage, appState.appLanguage)
        // Code blocks in chat/reasoning/spec follow Settings → Code Preview.
        .environment(\.codeDisplaySettings, CodeDisplaySettings(settings: appState.settings))
        .preferredColorScheme(appState.appTheme.preferredColorScheme)
        // RTL layout for Arabic (plan Раздел 2 Блок 2 п.15).
        .environment(\.layoutDirection, appState.appLanguage.isRTL ? .rightToLeft : .leftToRight)
        .onAppear {
            panelWidths?.seed(sidebar: storedSidebarWidth, console: storedConsoleWidth)
            consolePlacement?.seed(appState.consolePlacement)
            observeSceneBackend()
        }
        .onChange(of: backendSelection) { _, _ in observeSceneBackend() }
        .onChange(of: isPrimaryScene) { _, _ in observeSceneBackend() }
        .onChange(of: appState.databaseBridge.db.startupReadReceipt) { _, _ in observeSceneBackend() }
        .task {
            if let loadInitialContent {
                await loadInitialContent()
            } else {
                // Explicit direct mounts keep the former content-load behavior.
                await appState.loadWorkspaceInitialContent()
            }
        }
        .overlay { settingsOverlay }
        .overlay {
            if showSplash {
                SplashScreenView { showSplash = false }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: appState.showSettings)
        // Шиты и алерт целостности БД — отдельный модификатор с явными
        // типами, чтобы цепочка body не упиралась в лимит type-check.
        .modifier(ContentViewPresentations(admission: { presentationReceipt }))
    }

    // The original active UI is mounted only for the exact current backend.
    // No command, composer, plan or Git surface is mounted for a mismatched
    // secondary visual selection.
    private var activeWorkspaceCenter: some View {
        WorkspaceCenterPanelShell(
            consoleWidth: consoleWidth, borderColor: Color.mimo.border,
            consoleSessionID: { slot in consoleSessionID(at: slot) },
            terminalVisible: { panelLayout.showTerminal },
            top: { TopBarView() },
            main: {
                // Визард виден, только пока выбран его чат (или экран, над
                // которым его открыли) — см. SpecWizardPresentationLogic.
                Group {
                    if let wizardPath = appState.presentedSpecWizardPath,
                       let workspace = appState.selectedWorkspace {
                        SpecWizardView(projectPath: wizardPath, projectName: workspace.name)
                            // Свой экран на каждый проект: SpecWizardView создаёт
                            // сессию визарда в onAppear, и без id SwiftUI
                            // переиспользовал экран прошлого проекта — ответы
                            // уходили бы в чужой проект.
                            .id(wizardPath)
                    } else {
                        ChatPanelView(databaseBridge: appState.databaseBridge,
                                      historyTurnPhases: appState.environment.turnPhases)
                    }
                }
            },
            consoleResize: {
                SidebarResizeHandle(width: consoleWidth, minWidth: SidebarResizeLogic.consoleMinWidth,
                                    maxWidth: SidebarResizeLogic.consoleMaxWidth,
                                    defaultWidth: SidebarResizeLogic.consoleDefaultWidth, trailingPanel: true)
                    .accessibilityIdentifier("chatConsoleResizeHandle")
            },
            console: { sessionID in
                ChatConsolePanel(console: appState.environment.console, sessionID: sessionID)
            },
            terminal: { BottomPanelView() },
            status: { StatusBarView(isStreaming: appState.isStreaming, isLoading: appState.isLoading) })
    }

    @ViewBuilder
    private var readOnlyWorkspaceCenter: some View {
        if let sceneSelection, let panel = scenePanelVisibility, let history = sceneVisualHistory, let sceneID {
            WorkspaceReadOnlySceneCenter(selectionOwner: sceneSelection, panelOwner: panel, historyOwner: history,
                                         sceneID: sceneID, bridge: appState.databaseBridge,
                                         snapshot: displayedSelection, language: appState.appLanguage)
        } else {
            Text(PassiveVisualHistoryLabels.text(.unavailable, language: appState.appLanguage))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// - Input: desired console slot of this actual window.
    /// - Output: the unchanged shared selected chat only for its local visible slot.
    /// - What: scene-local placement; the original legacy fallback is unchanged.
    /// - Dependencies: WorkspaceConsolePlacementPresentation, LayoutState.
    private func consoleSessionID(at slot: ConsolePlacement) -> String? {
        if let consolePlacement {
            return consolePlacement.sessionID(at: slot, visible: panelLayout.consoleVisible,
                persisted: appState.consolePlacement, selected: appState.selectedSession?.id)
        }
        guard panelLayout.consoleVisible, appState.consolePlacement == slot else { return nil }
        return appState.selectedSession?.id
    }

    /// Settings as a dismissable overlay instead of a modal sheet:
    /// clicking the dimmed backdrop (or pressing Escape) closes it.
    @ViewBuilder
    private var settingsOverlay: some View {
        if appState.showSettings, let receipt = presentationReceipt {
            let dismiss = WorkspaceSettingsDismissAction(captured: receipt,
                current: { presentationReceipt }, dismiss: { appState.showSettings = false })
            ZStack {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        _ = dismiss.perform()
                    }

                SettingsView()
                    .environmentObject(appState)
                    .environment(appState.environment)
                    .environment(appState.uiServices)
                    .frame(maxWidth: 960, maxHeight: 720)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.mimo.border, lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.35), radius: 30, x: 0, y: 10)
                    .padding(24)

                // Invisible button so Escape keeps closing settings,
                // matching the old sheet behavior.
                Button("") {
                    _ = dismiss.perform()
                }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HandCursorButtonStyle())
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .transition(.opacity)
        }
    }
}

/// Drag handle that resizes the sidebar between min/max bounds, persists the
/// chosen width, and resets to default on double-click. Replaces the static
/// 1pt divider in ContentView (plan Раздел 11 Блок 1).
package struct SidebarResizeHandle: View {
    @Binding package var width: Double
    package let minWidth: Double
    package let maxWidth: Double
    package let defaultWidth: Double
    /// Панель справа от ручки (консоль): тянем влево — шире.
    package var trailingPanel = false
    private let appearance: Appearance?

    /// The same native handle can be mounted with explicit fixture colors
    /// and labels, without looking up app theme or localization preferences.
    package struct Appearance {
        package let border: Color
        package let label: String
        package let hint: String

        package init(border: Color, label: String, hint: String) {
            self.border = border
            self.label = label
            self.hint = hint
        }
    }

    package init(width: Binding<Double>, minWidth: Double, maxWidth: Double,
                 defaultWidth: Double, trailingPanel: Bool = false, appearance: Appearance? = nil) {
        _width = width
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.defaultWidth = defaultWidth
        self.trailingPanel = trailingPanel
        self.appearance = appearance
    }

    @State private var isHovering = false
    @State private var dragStartWidth: Double?

    package var body: some View {
        Rectangle()
            .fill(appearance?.border ?? Color.mimo.border)
            .frame(width: isHovering ? 3 : 1)
            .contentShape(Rectangle().inset(by: -6))
            .onHover { hovering in
                isHovering = hovering
                if hovering {
                    NSCursor.resizeLeftRight.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragStartWidth == nil {
                            dragStartWidth = width
                        }
                        let start = dragStartWidth ?? width
                        let dx = value.translation.width
                        width = trailingPanel
                            ? SidebarResizeLogic.applyTrailingDrag(current: start, translation: dx,
                                                                   min: minWidth, max: maxWidth)
                            : SidebarResizeLogic.applyDrag(current: start, translation: dx,
                                                           min: minWidth, max: maxWidth)
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                    }
            )
            .onTapGesture(count: 2) {
                width = defaultWidth
            }
            .accessibilityLabel(appearance?.label ?? L.t("Sidebar resizer"))
            .accessibilityHint(appearance?.hint ?? L.t("Drag to resize the sidebar; double-click to reset."))
    }
}

/// The dialog presented for `AppState.pendingGitAction` (E08, Раздел 5
/// п.13/15/16). Each case opens the REAL existing flow; dismissing the dialog
/// clears the trigger.
package struct GitActionSheet: View {
    @EnvironmentObject package var appState: AppState
    package let action: GitUIAction
    private let requestID: UUID?
    private let isCurrent: @MainActor () -> Bool

    package init(action: GitUIAction, requestID: UUID? = nil, isCurrent: @escaping @MainActor () -> Bool = { true }) {
        self.action = action
        self.requestID = requestID
        self.isCurrent = isCurrent
    }

    private var language: AppLanguage { appState.appLanguage }

    private var autoSummary: String {
        CommitMessageComposer.summary(
            fileNames: appState.vcsChanges.map { ($0.path as NSString).lastPathComponent },
            insertions: appState.sessionGitTotals.additions,
            deletions: appState.sessionGitTotals.deletions
        )
    }

    private var confirmationReceipt: GitDialogConfirmationReceipt {
        .init(action: action, requestID: requestID)
    }

    private var dismissBinding: Binding<Bool> {
        Binding(
            get: { hasOwnPendingRequest },
            set: { presented in
                guard !presented else { return }
                confirmationReceipt.dismiss(pending: appState.pendingGitPresentation, sceneIsCurrent: isCurrent()) {
                    appState.pendingGitAction = nil
                }
            }
        )
    }

    private var hasOwnPendingRequest: Bool {
        confirmationReceipt.matches(pending: appState.pendingGitPresentation, sceneIsCurrent: isCurrent())
    }

    /// - Input: existing positive button callback, not sheet creation or dismissal.
    /// - Output: invoke the callback only for the current presentation nonce.
    /// - What: existing asynchronous action still re-checks the exact scene and bound repository.
    /// - Dependencies: GitDialogConfirmationReceipt.
    private func confirmCurrent(_ submit: () -> Void) {
        confirmationReceipt.confirm(pending: appState.pendingGitPresentation,
                                    sceneIsCurrent: isCurrent(), submit: submit)
    }

    package var body: some View {
        switch action {
        case .openCommitComposer:
            CommitDialogView(language: language, autoSummary: autoSummary, isPresented: dismissBinding) { message in
                confirmCurrent {
                    Task {
                        guard isCurrent(), appState.hasBoundGitRepository else { return }
                        await appState.commitGitChanges(message: message)
                    }
                }
            }
        case .openReviewDialog:
            GitCommandReviewSheet(path: appState.selectedWorkspace?.path ?? "",
                                  requestID: requestID ?? appState.pendingGitPresentation?.id,
                                  isPresented: dismissBinding,
                                  isCurrent: { isCurrent() && hasOwnPendingRequest })
        case .openPublishWizard:
            GitHubPublishWizardView(
                language: language,
                workspaceName: appState.selectedWorkspace?.name ?? "",
                isPresented: dismissBinding,
                isCurrent: { hasOwnPendingRequest && appState.hasBoundGitRepository }
            ) { ghPath, repoName, isPublic in
                confirmCurrent {
                    Task {
                        guard isCurrent(), appState.hasBoundGitRepository else { return }
                        await appState.publishWorkspaceToGitHub(ghPath: ghPath, repoName: repoName, isPublic: isPublic)
                    }
                }
            }
        case .createPullRequest:
            PullRequestDialogView(
                language: language,
                workspacePath: appState.selectedWorkspace?.path ?? "",
                isPresented: dismissBinding
            ) { title, body in
                confirmCurrent {
                    Task {
                        guard isCurrent(), appState.hasBoundGitRepository else { return }
                        await appState.createGitHubPullRequest(title: title, body: body)
                    }
                }
            }
        }
    }
}
