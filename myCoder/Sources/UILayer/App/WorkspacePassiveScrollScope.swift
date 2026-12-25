import SwiftUI
import MyCoderServices

/// Passive native scroll ownership is injected alongside the existing scene
/// identity. The absent marker is not permission to borrow a real peer.
private struct WorkspacePassiveScrollHandleKey: EnvironmentKey {
    static let defaultValue: PassiveChatScrollHandle? = nil
}

extension EnvironmentValues {
    package var workspacePassiveScrollHandle: PassiveChatScrollHandle? {
        get { self[WorkspacePassiveScrollHandleKey.self] }
        set { self[WorkspacePassiveScrollHandleKey.self] = newValue }
    }
}

/// One stable fallback boundary per mounted panel. The legacy direct wrapper
/// is constructed lazily only for a direct fixture; ordinary scenes never
/// need to construct it, and partial/foreign injections are unavailable.
@MainActor
package final class WorkspacePassiveScrollScope {
    private lazy var direct = PassiveChatScrollHandle.directFixture()
    private let unavailable = PassiveChatScrollHandle.unavailable()

    package init() {}

    /// - Input: the existing exact native-scene marker and injected handle.
    /// - Output: that scene's retained handle, the explicit fixture fallback or unavailable.
    /// - What: deny missing, foreign or ambiguous real-scene ownership without a process fallback.
    /// - Dependencies: exact immutable UUID and stable per-panel fallback references.
    package func resolve(sceneID: UUID?, injected: PassiveChatScrollHandle?) -> PassiveChatScrollHandle {
        if let sceneID {
            guard let injected, !injected.isDirectFixture, injected.sceneID == sceneID else { return unavailable }
            return injected
        }
        return injected == nil ? direct : unavailable
    }
}
