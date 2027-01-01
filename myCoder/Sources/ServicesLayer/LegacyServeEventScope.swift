import Foundation
import MyCoderCore

/// Scope for reducing events from one retained legacy turn, never the selected UI chat.
package struct LegacyServeEventScope: Equatable, Sendable {
    package let projectRoot: String
    package let isProjectless: Bool

    /// - Input: original captured session/root, projectless flag and optional physical turn owner.
    /// - Output: original scope, exact adopted project, or nil for a retired/foreign owner.
    /// - What: a completed first write changes subsequent event projection, not another chat's scope.
    /// - Dependencies: LegacyServeStoredDispatchOwner and its one committed transition.
    @MainActor
    package static func resolve(sessionID: String?, originalRoot: String, originallyProjectless: Bool,
                                owner: LegacyServeStoredDispatchOwner?) -> Self? {
        let original = Self(projectRoot: originalRoot, isProjectless: originallyProjectless)
        guard let owner else { return original }
        guard let sessionID, owner.scope.owner.sessionID.utf8.elementsEqual(sessionID.utf8),
              owner.current() else { return nil }
        if let promoted = owner.promotedProjectRoot() {
            guard originallyProjectless else { return nil }
            return Self(projectRoot: promoted, isProjectless: false)
        }
        if originallyProjectless {
            guard owner.scope.owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8),
                  owner.scope.owner.storedDirectory.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
            else { return nil }
        }
        return original
    }

    /// - Input: two event scope snapshots.
    /// - Output: whether both preserve the same exact root bytes and namespace class.
    /// - What: reject comparison via Unicode-normalized String equality.
    /// - Dependencies: UTF-8 and the projectless flag.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isProjectless == rhs.isProjectless && lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
    }
}
