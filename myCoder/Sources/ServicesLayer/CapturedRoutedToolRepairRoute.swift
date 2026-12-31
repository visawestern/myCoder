import Foundation
import MyCoderCore

/// One directly configured repair role captured before context/discovery can suspend.
package struct CapturedRoutedToolRepairRoute: Sendable {
    package let assignment: ModelAssignment
    package let target: RotationTarget

    /// - Input: original role configuration and original app's request domain.
    /// - Output: a single explicit enabled direct Tool calls target, or nil.
    /// - What: never use the primary model or another role as a repair fallback.
    /// - Dependencies: exact provider catalogue and existing direct resolver.
    init?(configuration: ModelRoutingConfiguration, context: RoleTransportContext) {
        guard configuration.mode == .perRole, configuration.rolesUseTools,
              configuration.isRoleEnabled(.toolCall), let assignment = configuration.assignments[.toolCall],
              assignment.isComplete, let target = Self.target(assignment, context: context) else { return nil }
        self.assignment = assignment
        self.target = target
    }

    /// - Input: the saved parent's live settings and its current request domain.
    /// - Output: true only while the same explicit role and direct target remain.
    /// - What: compare exact provider/model/endpoint/key bytes and call parameters.
    /// - Dependencies: original assignment and unique current provider identity.
    func matches(configuration: ModelRoutingConfiguration, context: RoleTransportContext) -> Bool {
        guard configuration.mode == .perRole, configuration.rolesUseTools,
              configuration.isRoleEnabled(.toolCall), let live = configuration.assignments[.toolCall],
              live.providerID.utf8.elementsEqual(assignment.providerID.utf8),
              live.modelID.utf8.elementsEqual(assignment.modelID.utf8), live.parameters == assignment.parameters,
              let resolved = Self.target(live, context: context) else { return false }
        return CapturedRoutedWriterRoutes.same(target, resolved)
    }

    /// - Input: one explicit complete assignment and its owned request domain.
    /// - Output: exact unique direct target, with no legacy credential lookup.
    /// - What: reject duplicate or canonical lookalike provider IDs.
    /// - Dependencies: RoleTransportResolver and exact provider ids.
    private static func target(_ assignment: ModelAssignment, context: RoleTransportContext) -> RotationTarget? {
        guard context.requestDomain != nil else { return nil }
        let locals = context.localProviders.filter { $0.id == assignment.providerID }
        let customs = context.customProviders.filter { $0.id == assignment.providerID }
        guard locals.count + customs.count == 1,
              let id = locals.first?.id ?? customs.first?.id, id.utf8.elementsEqual(assignment.providerID.utf8),
              case .openAICompatible(let endpoint, let key, let model) = RoleTransportResolver.kind(for: assignment, context: context)
        else { return nil }
        return .init(providerID: assignment.providerID, baseURL: endpoint, apiKey: key, model: model)
    }
}

/// Denial-only fence for the retained writer, original human and explicit repair role.
@MainActor
package final class CapturedRoutedToolRepairFence {
    package let route: CapturedRoutedToolRepairRoute
    private let observe: @MainActor @Sendable () -> (ModelRoutingConfiguration, RoleTransportContext)?
    private var retired = false

    /// - Input: immutable original route and current original-owner observation.
    /// - Output: a sticky route fence, independent of a later visible chat.
    /// - What: no state lookup can select a new route.
    /// - Dependencies: same saved parent configuration and physical writer phase.
    package init(route: CapturedRoutedToolRepairRoute,
                 observe: @escaping @MainActor @Sendable () -> (ModelRoutingConfiguration, RoleTransportContext)?) {
        self.route = route
        self.observe = observe
    }

    /// - Input: captured attempt; no mutable route selection.
    /// - Output: false after observed invalidation, including Stop.
    /// - What: revalidate on both sides of each physical request and settlement.
    /// - Dependencies: original owner, current own settings and exact route.
    package func isCurrent() -> Bool {
        guard !retired else { return false }
        guard !Task.isCancelled, let (configuration, context) = observe(),
              route.matches(configuration: configuration, context: context) else {
            retired = true
            return false
        }
        return true
    }

    /// - Input: no additional provider identity.
    /// - Output: throws rather than switching the selected repair route.
    /// - What: mandatory denial-only dispatch check.
    /// - Dependencies: isCurrent.
    package func authorize() throws {
        guard isCurrent() else { throw DirectRouteInvalidated() }
    }
}
