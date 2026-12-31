import Foundation
import MyCoderCore
import MyCoderStorage

/// Revocation is sticky once observed, even if the selected route is restored.
@MainActor
private final class RegisteredNonDirectReaderLifetime {
    private var revoked = false
    private let verify: @MainActor @Sendable () -> Bool

    init(verify: @escaping @MainActor @Sendable () -> Bool) { self.verify = verify }

    /// - Input: original live owner callback.
    /// - Output: whether the same registered attempt is still valid.
    /// - What: permanently retain any observed revocation.
    /// - Dependencies: captured owner and route witness.
    func current() -> Bool {
        guard !revoked, verify() else {
            revoked = true
            return false
        }
        return true
    }
}

extension RoutedToolTurnRunner {
    struct ReaderDispatchBoundary: Sendable {
        let target: RotationTarget?
        let nonDirect: CapturedRoutedNonDirectReaderRoute?
        let required: Bool
        let current: @MainActor @Sendable () -> Bool

        /// - Input: this same role's frozen target and live owner check.
        /// - Output: optional direct physical authorization, never a route grant.
        /// - What: keep the closure explicitly typed outside optional/ternary inference.
        /// - Dependencies: existing main-actor denial callback.
        var authorization: DirectRequestDispatch.Authorization? {
            guard target != nil else { return nil }
            let validate = current
            return { @MainActor in
                guard validate() else { throw CancellationError() }
            }
        }

        /// - Input: captured non-direct reader only.
        /// - Output: denial-only authorization for each physical provider request.
        /// - What: never reuse direct authorization or grant new tool access.
        /// - Dependencies: same registered owner lifetime.
        var nonDirectAuthorization: DirectRequestDispatch.Authorization? {
            guard nonDirect != nil else { return nil }
            let validate = current
            return { @MainActor in
                guard validate() else { throw CancellationError() }
            }
        }
    }

    /// - Input: actual graph reader, original registry and captured guidance owner.
    /// - Output: same graph target and denial-only live authorization.
    /// - What: keep physical checks separate from the reader loop; a legacy no-scope role has no tools.
    /// - Dependencies: exact retained registry, guidance fence and role resolver.
    func readerDispatchBoundary(role: ModelRole, assignment: ModelAssignment,
        scope: CapturedRoutedReaderScope?, context: RoleTransportContext) throws -> ReaderDispatchBoundary {
        let presentation = presenter
        let guidedPhysical = try snapshot.guidanceFence?.admission(role: role, assignment: assignment, context: context)
        let target = guidedPhysical?.target ?? (scope == nil ? nil : input.capturedRoleRoutes?.directReaderTarget(for: role))
        if let scope, target == nil {
            guard guidedPhysical == nil, input.roleGuidance?.plan == nil,
                  let nonDirect = input.capturedRoleRoutes?.nonDirectReaderTarget(for: role),
                  nonDirect.matches(role: role, assignment: assignment, context: context) else { throw DirectRouteInvalidated() }
            let lifetime = RegisteredNonDirectReaderLifetime(verify: {
                presentation.isCapturedReaderCurrent(scope)
                    && presentation.isCapturedReaderNonDirectRouteCurrent(nonDirect)
                    && nonDirect.matches(role: role, assignment: assignment, context: context)
                    && nonDirect.connectionCurrent()
            })
            return .init(target: nil, nonDirect: nonDirect, required: true, current: { lifetime.current() })
        }
        return .init(target: target, nonDirect: nil, required: scope != nil || guidedPhysical != nil, current: {
            if let guidedPhysical {
                do { try guidedPhysical.authorize() } catch { return false }
            }
            if let scope, !presentation.isCapturedReaderCurrent(scope) { return false }
            guard scope != nil || guidedPhysical != nil else { return false }
            guard let target else { return true }
            return presentation.isCapturedReaderDirectRouteCurrent(target)
                && RoleRequestExecutor.matchesCapturedDirect(target, assignment: assignment,
                    kind: RoleTransportResolver.kind(for: assignment, context: context))
        })
    }

}
