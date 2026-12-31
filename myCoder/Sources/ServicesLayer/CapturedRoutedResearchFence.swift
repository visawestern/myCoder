import Foundation
import MyCoderCore

/// A delegated child belongs to one explicit research assignment from the
/// original routed writer. Missing or retired permissions cannot be recreated.
@MainActor
package final class CapturedRoutedResearchFence {
    package let routes: CapturedRoutedWriterRoutes
    package let target: RotationTarget
    private let observe: @MainActor @Sendable () -> (ModelRoutingConfiguration, RoleTransportContext)?
    private var retired = false

    /// - Input: immutable original routes and a live saved-owner route observation.
    /// - Output: child route fence, or nil when there was no explicit enabled research target.
    /// - What: do not ask the observer or substitute a role before the first physical writer admission.
    /// - Dependencies: exact delegatedResearchTarget and current retained writer owner.
    package init?(routes: CapturedRoutedWriterRoutes,
                  observe: @escaping @MainActor @Sendable () -> (ModelRoutingConfiguration, RoleTransportContext)?) {
        guard let target = routes.delegatedResearchTarget else { return nil }
        self.routes = routes
        self.target = target
        self.observe = observe
    }

    /// - Input: the same writer/human and original saved route observed by the host.
    /// - Output: a sticky denial after cancellation or an observed owner/role change.
    /// - What: revalidation is required before each physical call and before accepting any result.
    /// - Dependencies: current saved owner, same explicit role and exact live direct target.
    package func isCurrent() -> Bool {
        guard !retired else { return false }
        guard !Task.isCancelled, let (configuration, context) = observe(),
              routes.delegatedResearchCurrent(configuration: configuration, context: context) else {
            retired = true
            return false
        }
        return true
    }
}
