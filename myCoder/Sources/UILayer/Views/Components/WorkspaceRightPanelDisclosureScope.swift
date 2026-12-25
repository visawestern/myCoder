import SwiftUI

/// Passive disclosure state and the exact current scene receipt for the
/// ordinary right panel. The section views keep their original bindings.
@MainActor
struct WorkspaceRightPanelDisclosureScope: DynamicProperty {
    @EnvironmentObject private var appState: AppState
    @State private var fallbackSpoilers = WorkspaceRightPanelSpoilerPresentation()
    @State private var disclosureLifetime = WorkspaceRightPanelDisclosureLifetime()
    @Environment(WorkspaceRightPanelSpoilerPresentation.self) private var sceneSpoilers: WorkspaceRightPanelSpoilerPresentation?
    @Environment(WorkspaceSceneSelectionPresentation.self) private var sceneSelection: WorkspaceSceneSelectionPresentation?
    @Environment(WorkspacePanelVisibilityPresentation.self) private var scenePanel: WorkspacePanelVisibilityPresentation?
    @Environment(\.passiveTextPoolOwnerID) private var sceneID

    /// Чат, к которому привязано состояние спойлеров; `nil` — панель открыта
    /// без выбранного чата.
    private var chatID: String? { appState.selectedSession?.id }

    /// Current per-chat layout lives in the mounted scene. New scenes start
    /// at the app-defined defaults; there is no UserDefaults access here.
    var binding: RightPanelSpoilerBinding {
        if sceneSelection == nil, scenePanel == nil, sceneID == nil, sceneSpoilers?.ownerID == nil {
            return (sceneSpoilers ?? fallbackSpoilers).binding(chatID: chatID)
        }
        let owner = sceneSpoilers ?? fallbackSpoilers
        return owner.binding(scene: sceneSelection, panel: scenePanel, sceneID: sceneID,
                             lifetime: disclosureLifetime) {
            .init(selection: appState.workspaceSceneBackendSelection, visit: appState.workspaceSceneBackendVisit,
                  bridge: appState.databaseBridge)
        }
    }

    /// - Input: the actual right-panel appearance.
    /// - Output: its current local disclosure visit.
    /// - What: preserves the scene's stored layout across pane mounts.
    /// - Dependencies: WorkspaceRightPanelDisclosureLifetime.
    func appear() { disclosureLifetime.appear() }

    /// - Input: the actual right-panel disappearance.
    /// - Output: no live disclosure visit.
    /// - What: invalidates this mount's retained actions without clearing the scene layout.
    /// - Dependencies: WorkspaceRightPanelDisclosureLifetime.
    func disappear() { disclosureLifetime.disappear() }
}
