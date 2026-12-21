import Foundation

/// Namespace for the window's navigation snapshots only. The underlying
/// defaults domain still belongs to the application; providers, credentials,
/// catalog, model choices and general preferences do not go through this type.
package enum WorkspaceWindowPersistenceScope: Equatable, Sendable {
    /// The first window retains the historical on-disk keys exactly.
    case primary
    /// Other windows persist under a stable UUID supplied by their scene.
    case scene(UUID)

    package enum Key: String, CaseIterable {
        case lastWorkspaceID
        case openProjectTabs
        case recentProjectTabs
        case openChatTabs
        case recentlyClosedChatTabs

        fileprivate var legacy: String {
            switch self {
            case .openChatTabs: return ChatTabStripLogic.defaultsKey
            case .recentlyClosedChatTabs: return ChatTabStripLogic.recentlyClosedDefaultsKey
            case .lastWorkspaceID, .openProjectTabs, .recentProjectTabs: return "com.mycoder." + rawValue
            }
        }
    }

    /// - Input: one scoped navigation property.
    /// - Output: its historical primary key or the owning scene's isolated key.
    /// - What: keeps only an explicit set of window navigation snapshots out of other scenes.
    /// - Dependencies: UUID, ChatTabStripLogic.
    package func key(_ key: Key) -> String {
        switch self {
        case .primary:
            return key.legacy
        case .scene(let id):
            return "com.mycoder.window.\(id.uuidString.lowercased()).\(key.rawValue)"
        }
    }
}
