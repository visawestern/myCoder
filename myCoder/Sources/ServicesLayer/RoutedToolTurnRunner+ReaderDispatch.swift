import Foundation
import MyCoderCore
import MyCoderStorage

extension RoutedToolTurnRunner {
    struct ReaderDispatchBoundary: Sendable {
        let target: RotationTarget?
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
        return .init(target: target, required: scope != nil || guidedPhysical != nil, current: {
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
