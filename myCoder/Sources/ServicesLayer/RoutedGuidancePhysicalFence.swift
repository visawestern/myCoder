import Foundation
import MyCoderCore
import MyCoderStorage

/// Denial-only original saved human for the actual guided routed turn.
/// No credential or route authority and no later visible picker dependency.
package struct RoutedGuidanceDispatchOwner: Sendable {
    package let sessionID: String
    package let originalHuman: TaskGuidanceStoredHumanObservation?
    package let allowsCompiledContext: Bool
    package let current: @MainActor @Sendable () -> Bool

    package init(sessionID: String, originalHuman: TaskGuidanceStoredHumanObservation? = nil,
                 allowsCompiledContext: Bool = false,
                 current: @escaping @MainActor @Sendable () -> Bool) {
        self.sessionID = sessionID
        self.originalHuman = originalHuman
        self.allowsCompiledContext = allowsCompiledContext
        self.current = current
    }
}

/// Exact pre-discovery role routes plus a live owned physical-dispatch fence.
package struct RoutedGuidancePhysicalFence: Sendable {
    package let routes: CapturedRoutedWriterRoutes
    private let current: @MainActor @Sendable (RotationTarget) -> Bool

    package init(routes: CapturedRoutedWriterRoutes,
                 current: @escaping @MainActor @Sendable (RotationTarget) -> Bool) {
        self.routes = routes
        self.current = current
    }

    /// - Input: exact configured role and actual immutable graph transport.
    /// - Output: original direct target and denial-only authorization; no non-direct downgrade.
    /// - What: check the same captured provider route at physical POST, without new tools.
    /// - Dependencies: captured routes and direct request dispatch.
    package func admission(role: ModelRole, assignment: ModelAssignment, context: RoleTransportContext)
        throws -> (target: RotationTarget, authorize: DirectRequestDispatch.Authorization) {
        guard let target = routes.directRoleTarget(for: role),
              RoleRequestExecutor.matchesCapturedDirect(target, assignment: assignment,
                  kind: RoleTransportResolver.kind(for: assignment, context: context)) else {
            throw DirectRouteInvalidated()
        }
        return (target, { guard current(target) else { throw CancellationError() } })
    }
}
