import Foundation
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Scene-local visual selection of already presented sidebar rows. This
/// adapter carries no active action, database write, provider or store.
@MainActor
package struct WorkspaceSidebarLocalSelection {
    package let holder: WorkspaceSceneSelectionPresentation
    package let panel: WorkspacePanelVisibilityPresentation
    package let sceneID: UUID?
    package let bridge: DatabaseBridge
    package let backend: WorkspaceSceneSelectionSnapshot

    package init(holder: WorkspaceSceneSelectionPresentation, panel: WorkspacePanelVisibilityPresentation,
                 sceneID: UUID?, bridge: DatabaseBridge, backend: WorkspaceSceneSelectionSnapshot) {
        self.holder = holder
        self.panel = panel
        self.sceneID = sceneID
        self.bridge = bridge
        self.backend = backend
    }

    package var displayed: WorkspaceSceneSelectionSnapshot {
        holder.displayed(backend: backend, isPrimary: false)
    }

    private struct NativeSelectionPermit {
        let nativeID: UUID
        let local: WorkspaceSceneSelectionPresentation.LocalSelectionPermit
    }

    /// - Input: the native scene and exact retained visual receipt of a new button.
    /// - Output: a local transition permit, not a current read or backend receipt.
    /// - What: a fresh explicit row can replace a stale DB generation, but an old
    ///   Button cannot borrow a new receipt after A→B→A, reset or hide/reopen.
    /// - Dependencies: live native panel and exact scene-local permit.
    private func captureSelectionPermit() -> NativeSelectionPermit? {
        guard !panel.isPrimaryBacked, sceneID == panel.ownerID, panel.ownerID == holder.ownerID,
              let nativeID = panel.livePresentationID,
              let local = holder.captureLocalSelectionPermit(sceneID: sceneID, bridge: bridge) else { return nil }
        return .init(nativeID: nativeID, local: local)
    }

    /// - Input: receipt captured by the presented button.
    /// - Output: whether its original native secondary still permits selection.
    /// - What: checks attachment and role again; the holder independently checks the local generation/visit.
    /// - Dependencies: exact scene IDs and live presentation receipt.
    private func acceptsNative(_ permit: NativeSelectionPermit) -> Bool {
        !panel.isPrimaryBacked && sceneID == panel.ownerID && panel.ownerID == holder.ownerID
            && panel.livePresentationID == permit.nativeID
    }

    /// - Input: a real workspace button's presented row.
    /// - Output: a selection action bound to the current local visit.
    /// - What: captures authority at presentation, not when an obsolete click arrives.
    /// - Dependencies: captureSelectionPermit and selectWorkspace.
    package func workspaceAction(_ workspace: Workspace, clearChat: Bool = false) -> () -> Bool {
        guard let permit = captureSelectionPermit() else { return { false } }
        return { self.selectWorkspace(workspace, clearChat: clearChat, permit: permit) }
    }

    /// - Input: a real chat button's displayed row and parent project.
    /// - Output: a selection action bound to the current local visit.
    /// - What: never borrow the new receipt of a retained or reselected scene.
    /// - Dependencies: captureSelectionPermit and selectChat.
    package func chatAction(_ session: ChatSession, workspace: Workspace) -> () -> Bool {
        guard let permit = captureSelectionPermit() else { return { false } }
        return { self.selectChat(session, workspace: workspace, permit: permit) }
    }

    /// - Input: a real workspace row and whether its current local chat should be cleared.
    /// - Output: accepted scene-local selection without an active backend change.
    /// - What: immediate local selection captures the same explicit transition permit.
    /// - Dependencies: captureSelectionPermit and selectWorkspace.
    @discardableResult
    package func selectWorkspace(_ workspace: Workspace, clearChat: Bool = false) -> Bool {
        guard let permit = captureSelectionPermit() else { return false }
        return selectWorkspace(workspace, clearChat: clearChat, permit: permit)
    }

    /// - Input: project row and the exact permit from its original presentation.
    /// - Output: local project selection, never retained old-generation chat authority.
    /// - What: preserve an unchanged real project's chat only within its prepared generation.
    /// - Dependencies: exact workspace identity, native permit and holder transition.
    private func selectWorkspace(_ workspace: Workspace, clearChat: Bool, permit: NativeSelectionPermit) -> Bool {
        guard acceptsNative(permit) else { return false }
        let target: WorkspaceSceneSelectionSnapshot
        if !clearChat, permit.local.keepsCurrentChat, isWorkspaceSelected(workspace) {
            target = displayed
        } else {
            target = .init(scope: .init(projectID: workspace.id, projectPath: workspace.path,
                                        chatID: nil, chatDirectory: nil),
                           projectTitle: workspace.name, chatTitle: nil)
        }
        return holder.selectLocal(target, sceneID: sceneID, bridge: bridge, isPrimary: false, permit: permit.local)
    }

    /// - Input: actual chat row and its explicit sidebar parent project (standalone is explicit).
    /// - Output: exact local visual chat choice, not a MessageStore selection.
    /// - What: immediate local selection captures the same explicit transition permit.
    /// - Dependencies: captureSelectionPermit and selectChat.
    @discardableResult
    package func selectChat(_ session: ChatSession, workspace: Workspace) -> Bool {
        guard let permit = captureSelectionPermit() else { return false }
        return selectChat(session, workspace: workspace, permit: permit)
    }

    /// - Input: exact presented chat row and the corresponding captured local/native permit.
    /// - Output: a newly selected local saved chat or refusal.
    /// - What: never infer a project from a normalized directory or call AppState.
    /// - Dependencies: exact row scope, native permit and holder transition.
    private func selectChat(_ session: ChatSession, workspace: Workspace, permit: NativeSelectionPermit) -> Bool {
        guard acceptsNative(permit) else { return false }
        let target = WorkspaceSceneSelectionSnapshot(scope: .init(projectID: workspace.id,
            projectPath: workspace.path, chatID: session.id, chatDirectory: session.directory),
            projectTitle: workspace.name, chatTitle: session.title)
        return holder.selectLocal(target, sceneID: sceneID, bridge: bridge, isPrimary: false, permit: permit.local)
    }

    /// - Input: one presented project row. - Output: exact selected project.
    /// - What: compare both ID and path without normalizing them.
    /// - Dependencies: the scene's displayed scope.
    package func isWorkspaceSelected(_ workspace: Workspace) -> Bool {
        let scope = displayed.scope
        return scope.projectID?.utf8.elementsEqual(workspace.id.utf8) == true
            && scope.projectPath?.utf8.elementsEqual(workspace.path.utf8) == true
    }

    /// - Input: one presented row and its explicit parent.
    /// - Output: selected only for the same project, chat ID and directory.
    /// - What: never confuse byte-distinct Unicode IDs or project aliases.
    /// - Dependencies: exact displayed scope.
    package func isChatSelected(_ session: ChatSession, workspace: Workspace) -> Bool {
        let scope = displayed.scope
        return isWorkspaceSelected(workspace)
            && scope.chatID?.utf8.elementsEqual(session.id.utf8) == true
            && scope.chatDirectory?.utf8.elementsEqual(session.directory.utf8) == true
    }
}

/// Sidebar views use the same narrow adapter. Direct/primary selection keeps
/// the existing callbacks; secondary clicks do not change the shared backend.
@MainActor
struct WorkspaceSidebarSceneAccess: DynamicProperty {
    @EnvironmentObject private var appState: AppState
    @Environment(WorkspacePanelVisibilityPresentation.self) private var panel: WorkspacePanelVisibilityPresentation?
    @Environment(WorkspaceSceneSelectionPresentation.self) private var holder: WorkspaceSceneSelectionPresentation?
    @Environment(\.passiveTextPoolOwnerID) private var sceneID

    var isSecondary: Bool { panel?.isPrimaryBacked == false }

    private var local: WorkspaceSidebarLocalSelection? {
        guard isSecondary, let holder, let panel else { return nil }
        return .init(holder: holder, panel: panel, sceneID: sceneID,
                     bridge: appState.databaseBridge, backend: appState.workspaceSceneBackendSelection)
    }

    var displayed: WorkspaceSceneSelectionSnapshot {
        local?.displayed ?? appState.workspaceSceneBackendSelection
    }

    var activeVisible: Bool {
        guard isSecondary else { return true }
        guard panel?.livePresentationID != nil else { return false }
        return holder?.allowsActiveBackend(backend: appState.workspaceSceneBackendSelection,
            sceneID: sceneID, bridge: appState.databaseBridge, isPrimary: false) == true
    }

    var activeAdmitted: Bool {
        WorkspaceSceneSelectionPresentation.admitsActiveBackend(scene: holder, sceneID: sceneID,
            panel: panel, backend: appState.workspaceSceneBackendSelection, bridge: appState.databaseBridge)
    }

    /// - Input: the actual currently presented scene and backend.
    /// - Output: recheck closure retaining the same local visit, bridge and native presentation.
    /// - What: a delayed secondary menu or sheet cannot act after A→B→A or close/reopen.
    /// - Dependencies: live panel receipt, exact backend scope and selection façade.
    func captureAdmission() -> () -> Bool {
        let backendVisit = appState.workspaceSceneBackendVisit
        if holder == nil, panel == nil, sceneID == nil {
            return { self.activeAdmitted && self.appState.workspaceSceneBackendVisit == backendVisit }
        }
        guard activeAdmitted, let holder, let panel, let nativeID = panel.livePresentationID
        else { return { false } }
        let primary = panel.isPrimaryBacked
        let captured = holder.selection
        if !primary && captured == nil { return { false } }
        let bridge = appState.databaseBridge
        let backend = appState.workspaceSceneBackendSelection.scope
        return {
            guard self.activeAdmitted, self.appState.workspaceSceneBackendVisit == backendVisit,
                  self.appState.databaseBridge === bridge, panel.livePresentationID == nativeID,
                  panel.isPrimaryBacked == primary,
                  self.appState.workspaceSceneBackendSelection.scope == backend else { return false }
            if primary { return true }
            guard let captured else { return false }
            return holder.isCurrent(captured, sceneID: self.sceneID, bridge: bridge)
        }
    }

    /// - Input: actual presented project button.
    /// - Output: captured selection action, with secondary visual receipt.
    /// - What: the primary callback is unchanged; a stale secondary click is denied.
    /// - Dependencies: WorkspaceSidebarLocalSelection and AppState.
    func workspaceSelectionAction(_ workspace: Workspace) -> () -> Bool {
        if isSecondary { return local?.workspaceAction(workspace) ?? { false } }
        return {
            guard self.activeAdmitted else { return false }
            self.appState.selectWorkspace(workspace)
            return true
        }
    }

    /// - Input: actual presented no-project button.
    /// - Output: captured standalone visual selection action.
    /// - What: use the exact reserved identity; no home-path inference.
    /// - Dependencies: AppState.standaloneWorkspace and local façade.
    func noProjectSelectionAction() -> () -> Bool {
        if isSecondary {
            return local?.workspaceAction(appState.standaloneWorkspace, clearChat: true) ?? { false }
        }
        return {
            guard self.activeAdmitted else { return false }
            self.appState.selectNoProject()
            return true
        }
    }

    /// - Input: presented chat and its explicit project or standalone parent.
    /// - Output: captured selection action.
    /// - What: a secondary click never changes the shared active selection.
    /// - Dependencies: existing primary selection and local façade.
    func chatSelectionAction(_ session: ChatSession, workspace: Workspace?,
                             isStandalone: Bool = false) -> () -> Bool {
        if isSecondary {
            guard let parent = workspace ?? (isStandalone ? appState.standaloneWorkspace : nil) else { return { false } }
            return local?.chatAction(session, workspace: parent) ?? { false }
        }
        let receipt = appState.uiServices.visibleProseOpeningTiming.isEnabled
            ? PassiveVisibleProseOpeningTiming.SceneReceipt(sceneID: sceneID, panel: panel) : nil
        return {
            guard self.activeAdmitted else { return false }
            self.appState.selectSessionMeasuringVisibleProse(session, scene: receipt)
            return true
        }
    }

    /// - Input: the displayed workspace row. - Output: owning scene's selected state.
    /// - What: preserve original primary comparison.
    /// - Dependencies: local adapter and AppState.
    func isWorkspaceSelected(_ workspace: Workspace) -> Bool {
        isSecondary ? local?.isWorkspaceSelected(workspace) == true : appState.selectedWorkspace?.id == workspace.id
    }

    /// - Input: current chat and its actual sidebar parent.
    /// - Output: owning scene's selected state.
    /// - What: secondary compares exact project/chat, no inference.
    /// - Dependencies: local adapter and original primary selection.
    func isChatSelected(_ session: ChatSession, workspace: Workspace?, isStandalone: Bool = false) -> Bool {
        if isSecondary {
            guard let parent = workspace ?? (isStandalone ? appState.standaloneWorkspace : nil) else { return false }
            return local?.isChatSelected(session, workspace: parent) == true
        }
        return SidebarSelectionLogic.isSelected(sessionID: session.id, selectedSessionID: appState.selectedSession?.id)
    }

    var isProjectlessSelected: Bool {
        isSecondary ? local?.isWorkspaceSelected(appState.standaloneWorkspace) == true : appState.isProjectlessMode
    }
}

/// The ordinary sidebar selection control. Its parent supplies the exact
/// scene-scoped action; existing label geometry and button style stay intact.
package struct WorkspaceSidebarSelectionButton<Label: View>: View {
    private let action: () -> Void
    private let label: () -> Label

    package init(action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.action = action
        self.label = label
    }

    package init(selection: @escaping () -> Bool, @ViewBuilder label: @escaping () -> Label) {
        self.action = { _ = selection() }
        self.label = label
    }

    package var body: some View { Button(action: action, label: label) }
}
