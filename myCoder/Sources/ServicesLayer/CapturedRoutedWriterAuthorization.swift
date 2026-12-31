import Foundation
import MyCoderCore
import MyCoderStorage

/// Original per-role writer transport identities resolved before context
/// discovery. Retains configured direct rotation without a mutable UI fallback.
package struct CapturedRoutedWriterRoutes: Sendable {
    package let configuration: ModelRoutingConfiguration
    package let primary: ModelAssignment
    package let requestContext: RoleTransportContext
    private let targets: [ModelRole: RotationTarget]
    private let readerTargets: [ModelRole: RotationTarget]
    private let nonDirectReaders: [ModelRole: CapturedRoutedNonDirectReaderRoute]
    private let rotation: [RotationTarget]
    package let toolCallRepairRoute: CapturedRoutedToolRepairRoute?

    /// - Input: actual original routing configuration, assignment and provider context.
    /// - Output: frozen writer and direct backup targets only.
    /// - What: later catalogue/UI changes cannot silently substitute a writer route.
    /// - Dependencies: the existing role transport resolver and direct rotation order.
    package init(configuration: ModelRoutingConfiguration, primary: ModelAssignment, context: RoleTransportContext,
                 serveConnection: CapturedRoutedServeConnection? = nil) {
        self.configuration = configuration
        self.primary = primary
        self.requestContext = context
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
        var readers: [ModelRole: RotationTarget] = [:]
        var nonDirect: [ModelRole: CapturedRoutedNonDirectReaderRoute] = [:]
        // These are the only nonwriting graph nodes in the actual routed
        // tool runner. Freeze the original resolved assignment, not a later picker.
        for role in [ModelRole.dispatch, .planning, .research, .review, .vision, .finalResponse] {
            guard let assignment = resolver.assignment(for: role) else { continue }
            if let direct = RoutedToolTurnLogic.writerTarget(
                for: RoleTransportResolver.kind(for: assignment, context: context), providerID: assignment.providerID) {
                readers[role] = Self.target(direct)
            } else if configuration.rolesUseTools {
                nonDirect[role] = .init(role: role, assignment: assignment, context: context,
                    serveConnection: serveConnection)
            }
        }
        self.readerTargets = readers
        self.nonDirectReaders = nonDirect
        toolCallRepairRoute = targets[.execution] == nil ? nil : .init(configuration: configuration, context: context)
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

    /// - Input: original immutable role configuration and same-discovery routes.
    /// - Output: the one explicitly selected research assignment, or none.
    /// - What: delegation cannot use the graph's primary fallback or a disabled role.
    /// - Dependencies: existing role switches and the captured requesting domain.
    private var delegatedResearchAssignment: ModelAssignment? {
        guard configuration.mode == .perRole, hasExecutionWriter,
              configuration.isRoleEnabled(.research),
              let assignment = configuration.assignments[.research], assignment.isComplete else { return nil }
        return assignment
    }

    /// - Input: exact original directed research role and its captured provider catalog.
    /// - Output: one eligible explicit initial child target; never another model.
    /// - What: a missing requester domain or ambiguous provider identity refuses delegation.
    /// - Dependencies: exact scoped route resolver and retained role snapshot.
    package var delegatedResearchTarget: RotationTarget? {
        guard let assignment = delegatedResearchAssignment,
              let target = readerTargets[.research],
              Self.matchesDelegatedTarget(target, assignment: assignment, context: requestContext)
        else { return nil }
        return target
    }

    /// - Input: original explicit target and current routing for that saved parent.
    /// - Output: whether the original enabled assignment still resolves identically.
    /// - What: no later picker, primary fallback, Unicode alias or replacement credentials.
    /// - Dependencies: exact assignment bytes, parameters, direct target and owning domain.
    package func delegatedResearchCurrent(configuration current: ModelRoutingConfiguration,
                                          context: RoleTransportContext) -> Bool {
        guard current.mode == .perRole, current.rolesUseTools, current.isRoleEnabled(.research),
              let original = delegatedResearchAssignment, let live = current.assignments[.research],
              original.providerID.utf8.elementsEqual(live.providerID.utf8),
              original.modelID.utf8.elementsEqual(live.modelID.utf8),
              original.parameters == live.parameters, let target = readerTargets[.research] else { return false }
        return Self.matchesDelegatedTarget(target, assignment: live, context: context)
    }

    /// - Input: previously chosen target and an exact assignment in a known request domain.
    /// - Output: true only for a unique byte-identical current provider and direct route.
    /// - What: prevent identical-looking provider aliases from borrowing the original child.
    /// - Dependencies: existing direct resolver and captured comparison.
    private static func matchesDelegatedTarget(_ target: RotationTarget, assignment: ModelAssignment,
                                               context: RoleTransportContext) -> Bool {
        guard context.requestDomain != nil else { return false }
        let local = context.localProviders.filter { $0.id == assignment.providerID }
        let custom = context.customProviders.filter { $0.id == assignment.providerID }
        guard local.count + custom.count == 1,
              let id = local.first?.id ?? custom.first?.id,
              id.utf8.elementsEqual(assignment.providerID.utf8) else { return false }
        return RoleRequestExecutor.matchesCapturedDirect(target, assignment: assignment,
            kind: RoleTransportResolver.kind(for: assignment, context: context))
    }

    /// - Input: actual graph writer role and resolved direct transport target.
    /// - Output: true for that role's exact originally captured provider/model/endpoint/key.
    /// - What: no replacement target can borrow a captured tool contract.
    /// - Dependencies: original direct target map and byte equality.
    package func permits(role: ModelRole, writer: RoutedToolTurnLogic.WriterTarget) -> Bool {
        targets[role].map { Self.same($0, Self.target(writer)) } == true
    }

    /// - Input: actual reader graph role.
    /// - Output: that role's original direct target, or nil for a non-direct role.
    /// - What: retain the original provider/model/endpoint/key before any context-discovery suspension.
    /// - Dependencies: exact pre-discovery role resolver, never current selected UI.
    package func directReaderTarget(for role: ModelRole) -> RotationTarget? {
        readerTargets[role]
    }

    /// - Input: actual nonwriting role.
    /// - Output: original non-direct registered-reader descriptor, or none.
    /// - What: cannot create a guided route or borrow the primary after capture.
    /// - Dependencies: frozen per-role resolution and original request domain.
    package func nonDirectReaderTarget(for role: ModelRole) -> CapturedRoutedNonDirectReaderRoute? {
        nonDirectReaders[role]
    }

    /// - Input: actual graph role, including a text-only execution/correction.
    /// - Output: its same pre-discovery direct target, never a replacement.
    /// - What: text-only and reader stages use the exact same role assignment snapshot.
    /// - Dependencies: immutable writer and reader route maps.
    package func directRoleTarget(for role: ModelRole) -> RotationTarget? {
        readerTargets[role] ?? targets[role]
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

/// The same captured registered project, now for a reader-only role. A
/// standalone chat is deliberately not a registered-project reader scope.
package struct CapturedRoutedReaderScope: Sendable {
    package let registry: CapturedRoutedProjectRegistryWitness
    package let predecessor: OrdinaryStoredHistoryScope

    /// - Input: original captured registry, exact saved predecessor and intended chat.
    /// - Output: one immutable registered reader scope, never the current visible/home directory.
    /// - What: bind the same saved project/session/physical storage before any reader tool.
    /// - Dependencies: exact owner and storage witnesses.
    package init?(registry: CapturedRoutedProjectRegistryWitness?, predecessor: OrdinaryStoredHistoryScope?,
                  sessionID: String?, isProjectless: Bool) {
        guard !isProjectless, let registry, let predecessor, let sessionID,
              registry.owner == predecessor.owner, registry.storage == predecessor.storage,
              registry.owner.sessionID.utf8.elementsEqual(sessionID.utf8),
              registry.owner.storedDirectory.hasPrefix("/"), registry.owner.storedDirectory != "/"
        else { return nil }
        self.registry = registry
        self.predecessor = predecessor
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
