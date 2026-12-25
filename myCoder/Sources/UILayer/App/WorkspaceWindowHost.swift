import Foundation
import Observation
import SwiftUI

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
/// only the weak pool authorization, while rendered row data uses a separate
/// reconstructible store. Visibility changes do not replace either identity.
@MainActor
private final class PassiveTextPoolSceneOwner: ObservableObject {
    let ownerID: UUID
    let renderedRows: WorkspaceRenderedRowsPresentation
    let returnAuthorization: PassiveTextPoolSceneReturnAuthorization?
    private let lease: PassiveTextPoolSceneLease?

    init(pool: RenderedTextViewPool?) {
        let sceneLease = pool?.createSceneLease()
        lease = sceneLease
        let sceneOwnerID = sceneLease?.ownerID ?? UUID()
        ownerID = sceneOwnerID
        renderedRows = WorkspaceRenderedRowsPresentation(ownerID: sceneOwnerID)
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
    @State private var rightPanelSpoilers = WorkspaceRightPanelSpoilerPresentation()
    @StateObject private var textPoolOwner: PassiveTextPoolSceneOwner

    package init(pool: RenderedTextViewPool? = nil) {
        _textPoolOwner = StateObject(wrappedValue: PassiveTextPoolSceneOwner(pool: pool))
    }

    /// - Input: the scene's content, including the actual sidebar consumers.
    /// - Output: content with this mount's independent presentation owners.
    /// - What: retains only passive sidebar state for the lifetime of the mount.
    /// - Dependencies: SwiftUI State and environment.
    package func body(content: Content) -> some View {
        content
            .environment(visibility)
            .environment(presentation)
            .environment(panelWidths)
            .environment(consolePlacement)
            .environment(rightPanelSpoilers)
            .environment(textPoolOwner.renderedRows)
            .environment(\.passiveTextPoolOwnerID, textPoolOwner.ownerID)
            .environment(\.passiveTextPoolReturnAuthorization, textPoolOwner.returnAuthorization)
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
            .modifier(WorkspaceSidebarSceneScope(pool: state.uiServices.textViewPool))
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
