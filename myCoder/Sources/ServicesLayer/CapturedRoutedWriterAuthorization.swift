import Foundation
import MyCoderCore
import MyCoderStorage

/// Original per-role writer transport identities resolved before context
/// discovery. Retains configured direct rotation without a mutable UI fallback.
package struct CapturedRoutedWriterRoutes {
    package let configuration: ModelRoutingConfiguration
    package let primary: ModelAssignment
    private let targets: [ModelRole: RotationTarget]
    private let rotation: [RotationTarget]

    /// - Input: actual original routing configuration, assignment and provider context.
    /// - Output: frozen writer and direct backup targets only.
    /// - What: later catalogue/UI changes cannot silently substitute a writer route.
    /// - Dependencies: the existing role transport resolver and direct rotation order.
    package init(configuration: ModelRoutingConfiguration, primary: ModelAssignment, context: RoleTransportContext) {
        self.configuration = configuration
        self.primary = primary
        let resolver = ModelRouteResolver(configuration: configuration, primary: primary)
        var targets: [ModelRole: RotationTarget] = [:]
        for role in [ModelRole.execution, .correction] {
            guard let assignment = resolver.assignment(for: role),
                  let writer = RoutedToolTurnLogic.writerTarget(
                    for: RoleTransportResolver.kind(for: assignment, context: context), providerID: assignment.providerID)
            else { continue }
            targets[role] = Self.target(writer)
        }
        self.targets = targets
        rotation = configuration.rotation.compactMap { assignment in
            guard let writer = RoutedToolTurnLogic.writerTarget(
                for: RoleTransportResolver.kind(for: assignment, context: context), providerID: assignment.providerID)
            else { return nil }
            return Self.target(writer)
        }
    }

    package var hasExecutionWriter: Bool { configuration.rolesUseTools && targets[.execution] != nil }

    /// - Input: actual routed graph snapshot before any node.
    /// - Output: true only for the original configuration and exact primary assignment.
    /// - What: reject a different visible route, not a different visible chat by itself.
    /// - Dependencies: immutable configuration and UTF-8 exact model/provider bytes.
    package func matches(_ snapshot: RoutedTurnSnapshot) -> Bool {
        snapshot.configuration == configuration && snapshot.primary.providerID.utf8.elementsEqual(primary.providerID.utf8)
            && snapshot.primary.modelID.utf8.elementsEqual(primary.modelID.utf8) && snapshot.primary.parameters == primary.parameters
    }

    /// - Input: actual graph writer role and resolved direct transport target.
    /// - Output: true for that role's exact originally captured provider/model/endpoint/key.
    /// - What: no replacement target can borrow a captured tool contract.
    /// - Dependencies: original direct target map and byte equality.
    package func permits(role: ModelRole, writer: RoutedToolTurnLogic.WriterTarget) -> Bool {
        targets[role].map { Self.same($0, Self.target(writer)) } == true
    }

    /// - Input: actual already admitted direct writer.
    /// - Output: its original configured rotation targets, or nil.
    /// - What: preserve authorized backups but never consult a later UI rotation.
    /// - Dependencies: same original primary and ModelRotationRunner.
    package func directTargets(for writer: RoutedToolTurnLogic.WriterTarget) -> [RotationTarget]? {
        let actual = Self.target(writer)
        guard targets.values.contains(where: { Self.same($0, actual) }) else { return nil }
        return ModelRotationRunner.targets(primary: actual, rotation: rotation)
    }

    /// - Input: a typed target from the initial role resolver.
    /// - Output: existing direct rotation target value; no transport or key export.
    /// - What: keep role identity and provider-specific route material together.
    /// - Dependencies: RoutedToolTurnLogic.WriterTarget and RotationTarget.
    private static func target(_ writer: RoutedToolTurnLogic.WriterTarget) -> RotationTarget {
        .init(providerID: writer.providerID, baseURL: writer.baseURL, apiKey: writer.apiKey, model: writer.model)
    }

    /// - Input: two in-memory direct route targets.
    /// - Output: byte-exact identity, including explicit optional key absence.
    /// - What: compares only; never logs or persists any key.
    /// - Dependencies: UTF-8 bytes.
    package static func same(_ lhs: RotationTarget, _ rhs: RotationTarget) -> Bool {
        let keys: Bool
        switch (lhs.apiKey, rhs.apiKey) {
        case (nil, nil): keys = true
        case let (a?, b?): keys = a.utf8.elementsEqual(b.utf8)
        default: keys = false
        }
        return lhs.providerID.utf8.elementsEqual(rhs.providerID.utf8)
            && lhs.baseURL.utf8.elementsEqual(rhs.baseURL.utf8)
            && lhs.model.utf8.elementsEqual(rhs.model.utf8) && keys
    }
}

/// The exact pre-discovery registry and routing witnesses for a routed writer.
package struct CapturedRoutedWriterAuthorization {
    package let registry: CapturedRoutedProjectRegistryWitness?
    package let routes: CapturedRoutedWriterRoutes

    package init(registry: CapturedRoutedProjectRegistryWitness?, routes: CapturedRoutedWriterRoutes) {
        self.registry = registry
        self.routes = routes
    }
}
