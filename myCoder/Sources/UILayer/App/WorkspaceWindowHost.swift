import Foundation
import Observation
import SwiftUI
import MyCoderStorage
import MyCoderServices

/// Passive identity for detached TextKit entries. This is deliberately
/// unrelated to chat selection, export or any active action destination.
private struct PassiveTextPoolOwnerKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

private struct PassiveTextPoolReturnAuthorizationKey: EnvironmentKey {
    static let defaultValue: PassiveTextPoolSceneReturnAuthorization? = nil
}

extension EnvironmentValues {
    package var passiveTextPoolOwnerID: UUID? {
        get { self[PassiveTextPoolOwnerKey.self] }
        set { self[PassiveTextPoolOwnerKey.self] = newValue }
    }

    package var passiveTextPoolReturnAuthorization: PassiveTextPoolSceneReturnAuthorization? {
        get { self[PassiveTextPoolReturnAuthorizationKey.self] }
        set { self[PassiveTextPoolReturnAuthorizationKey.self] = newValue }
    }
}

/// Passive render ownership retained by the actual mounted workspace scene.
/// StateObject constructs this holder lazily once per scene; text leaves receive
/// only the weak pool authorization. Reconstructible rows and the read-only
/// visual history selection use the same scene identity, not active AppState.
/// Visibility changes do not replace these owners.
@MainActor
private final class PassiveTextPoolSceneOwner: ObservableObject {
    let ownerID: UUID
    let renderedRows: WorkspaceRenderedRowsPresentation
    let scrollHandle: PassiveChatScrollHandle
    let rightPanelSpoilers: WorkspaceRightPanelSpoilerPresentation
    let visualHistory: WorkspacePassiveVisualHistoryPresentation
    let panelVisibility: WorkspacePanelVisibilityPresentation
    let sceneSelection: WorkspaceSceneSelectionPresentation
    let returnAuthorization: PassiveTextPoolSceneReturnAuthorization?
    private let lease: PassiveTextPoolSceneLease?

    init(pool: RenderedTextViewPool?, databaseBridge: DatabaseBridge?,
         panelRegistry: WorkspacePanelPresentationRegistry?, panelBacking: (any WorkspacePanelVisibilityBacking)?,
         initialSelection: WorkspaceSceneSelectionSnapshot?) {
        let sceneLease = pool?.createSceneLease()
        lease = sceneLease
        let sceneOwnerID = sceneLease?.ownerID ?? UUID()
        ownerID = sceneOwnerID
        renderedRows = WorkspaceRenderedRowsPresentation(ownerID: sceneOwnerID)
        scrollHandle = PassiveChatScrollHandle.scene(ownerID: sceneOwnerID)
        rightPanelSpoilers = WorkspaceRightPanelSpoilerPresentation(ownerID: sceneOwnerID)
        visualHistory = WorkspacePassiveVisualHistoryPresentation(ownerID: sceneOwnerID, bridge: databaseBridge)
        if let panelRegistry, let panelBacking {
            panelVisibility = panelRegistry.makeOwner(ownerID: sceneOwnerID, primaryBacking: panelBacking)
        } else {
            panelVisibility = WorkspacePanelVisibilityPresentation(ownerID: sceneOwnerID)
        }
        sceneSelection = WorkspaceSceneSelectionPresentation(ownerID: sceneOwnerID, bridge: databaseBridge,
                                                             initial: initialSelection)
        returnAuthorization = sceneLease?.returnAuthorization
    }
}

/// Passive visibility of the left sidebar. It belongs to one mounted
/// window, never to persistence or the process-wide project/chat selection.
@MainActor
@Observable
package final class WorkspaceSidebarVisibility {
    package var isVisible = true

    package init() {}
}

/// The passive presentation owner installed by each real workspace scene.
/// This boundary can be mounted with fixture rows without creating an
/// AppState, accessing settings, or taking ownership of application work.
@MainActor
package struct WorkspaceSidebarSceneScope: ViewModifier {
    @State private var visibility = WorkspaceSidebarVisibility()
    @State private var presentation = WorkspaceSidebarPresentation()
    @State private var panelWidths = WorkspacePanelWidthPresentation()
    @State private var consolePlacement = WorkspaceConsolePlacementPresentation()
    @StateObject private var textPoolOwner: PassiveTextPoolSceneOwner
    private let actionState: AppState?

    /// - Input: shared pool/bridge, optional original panel backing, scene seed and action state.
    /// - Output: the scene's retained passive owner, not another AppState.
    /// - What: binds actual ordinary window admission only when an explicit state is supplied.
    /// - Dependencies: lazy StateObject and the exact scene holder.
    package init(pool: RenderedTextViewPool? = nil, databaseBridge: DatabaseBridge? = nil,
                 panelRegistry: WorkspacePanelPresentationRegistry? = nil,
                 panelBacking: (any WorkspacePanelVisibilityBacking)? = nil,
                 initialSelection: WorkspaceSceneSelectionSnapshot? = nil, actionState: AppState? = nil) {
        self.actionState = actionState
        _textPoolOwner = StateObject(wrappedValue: PassiveTextPoolSceneOwner(
            pool: pool, databaseBridge: databaseBridge, panelRegistry: panelRegistry, panelBacking: panelBacking,
            initialSelection: initialSelection))
    }

    /// - Input: the scene's content, including the actual sidebar consumers.
    /// - Output: content with this mount's independent presentation owners.
    /// - What: retains passive scene presentation and the explicit read-only visual source for the mount.
    /// - Dependencies: SwiftUI State and environment.
    package func body(content: Content) -> some View {
        content
            .environment(visibility)
            .environment(presentation)
            .environment(panelWidths)
            .environment(consolePlacement)
            .environment(textPoolOwner.rightPanelSpoilers)
            .environment(textPoolOwner.renderedRows)
            .environment(textPoolOwner.visualHistory)
            .environment(textPoolOwner.panelVisibility)
            .environment(textPoolOwner.sceneSelection)
            .environment(\.passiveTextPoolOwnerID, textPoolOwner.ownerID)
            .environment(\.workspacePassiveScrollHandle, textPoolOwner.scrollHandle)
            .environment(\.passiveTextPoolReturnAuthorization, textPoolOwner.returnAuthorization)
            .background {
                WorkspacePanelVisibilityWindowAttachment(owner: textPoolOwner.panelVisibility,
                    selection: textPoolOwner.sceneSelection,
                    admissionRegistry: actionState?.workspaceSceneActionAdmission, stateOwner: actionState)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// The shared root for an ordinary Workspace WindowGroup scene. SwiftUI
/// evaluates the state factory once for that mounted scene; the same state
/// supplies its environment and exact AppKit window-registration lease.
@MainActor
package struct WorkspaceWindowHost<Content: View>: View {
    @StateObject private var state: AppState
    private let registry: AppWindowRegistry
    private let content: @MainActor (AppState) -> Content

    /// - Input: process registry, scene state factory, and window content.
    /// - Output: independent owner for the scene's view tree.
    /// - What: passes the unevaluated scene factory to SwiftUI's StateObject.
    /// - Dependencies: StateObject.
    package init(registry: AppWindowRegistry, makeState: @escaping @MainActor () -> AppState,
                 @ViewBuilder content: @escaping @MainActor (AppState) -> Content) {
        self.registry = registry
        self.content = content
        _state = StateObject(wrappedValue: makeState())
    }

    package var body: some View {
        content(state)
            .environmentObject(state)
            .modifier(WorkspaceSidebarSceneScope(pool: state.uiServices.textViewPool,
                                                 databaseBridge: state.databaseBridge,
                                                 panelRegistry: state.panelVisibilityRegistry,
                                                 panelBacking: state.layout,
                                                 initialSelection: state.workspaceSceneBackendSelection,
                                                 actionState: state))
            .environment(state.environment)
            .environment(state.uiServices)
            .focusedSceneObject(state)
            .background {
                AppWindowRegistration(registry: registry, state: state)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}
