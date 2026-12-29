import Foundation
import MyCoderCore

/// Explicit transition from the old visible-feed compaction to the installed
/// complete ordinary history + bounded direct recovery path. Merely having a
/// full-history loader, model name, or compiled module is NOT activation.
package enum OrdinaryCompactionLegacyGate {
    package enum RouteKind: Equatable, Sendable {
        case directOpenAICompatible
        case other
    }

    /// A host-bound route/visit snapshot. No API key or user settings are
    /// resolved here. All text identities are exact raw bytes.
    package struct Capture: Equatable, Sendable {
        package let mode: ContextMode
        package let routeKind: RouteKind
        package let perRoleRouting: Bool
        package let sessionID: Data
        package let providerID: Data
        package let modelID: Data
        package let endpoint: Data
        package let visitID: UUID
        package let routeEpochID: UUID

        package init(mode: ContextMode, routeKind: RouteKind, perRoleRouting: Bool,
                     sessionID: Data, providerID: Data, modelID: Data, endpoint: Data,
                     visitID: UUID, routeEpochID: UUID) {
            self.mode = mode
            self.routeKind = routeKind
            self.perRoleRouting = perRoleRouting
            self.sessionID = sessionID
            self.providerID = providerID
            self.modelID = modelID
            self.endpoint = endpoint
            self.visitID = visitID
            self.routeEpochID = routeEpochID
        }

        var applicable: Bool { mode == .normal && routeKind == .directOpenAICompatible && !perRoleRouting }

        var completeIdentity: Bool {
            !sessionID.isEmpty && !providerID.isEmpty && !modelID.isEmpty && !endpoint.isEmpty
        }

        /// - Input: complete actual direct scope captured for a physical request.
        /// - Output: true only for the matching normal route/visit identity.
        /// - What: compare host owner, provider/model and route epoch, without
        ///   retaining API credentials or inferring a route from a model label.
        /// - Dependencies: exact Data and UUID identity.
        @MainActor
        package func matches(_ scope: OrdinaryCompactionRecovery.Scope) -> Bool {
            applicable && completeIdentity && scope.mode == mode && scope.routeKind == .directOpenAICompatible
                && sessionID == scope.owner.chatID && providerID == scope.owner.providerID
                && modelID == scope.owner.modelID && visitID == scope.visitID
                && routeEpochID == scope.owner.routeEpochID
        }
    }

    /// The installed pipeline supplies this value, not a heuristic or UI
    /// flag. Do not construct the last case until both the actual full
    /// history sender AND bounded compaction hook are enabled for this capture.
    package enum RuntimePath: Equatable, Sendable {
        case legacy
        case fullHistoryOnly
        case fullHistoryWithBoundedRecovery(Capture)
    }

    package struct Admission: Equatable, Sendable {
        package let captured: Capture
        package let current: Capture
        package let path: RuntimePath

        package init(captured: Capture, current: Capture, path: RuntimePath) {
            self.captured = captured
            self.current = current
            self.path = path
        }
    }

    package enum Disposition: Equatable, Sendable {
        /// Unintegrated, nonordinary, server-managed or per-role path.
        case legacyHandling
        /// New actual route owns preflight/recovery; skip old auto selectors.
        case boundedOrdinaryRecovery
        /// An installed ordinary route was invalidated. Refuse its send;
        /// do not fall back to the old history trimmer or a different route.
        case staleOrdinaryAdmission
    }

    /// - Input: optional explicit actual runtime admission.
    /// - Output: legacy behavior, a matching new route, or fail-closed stale admission.
    /// - What: nil/default/full-history-only does not disable the old
    ///   safety path; only exact installed normal-direct selection can.
    /// - Dependencies: Capture and RuntimePath.
    package static func disposition(_ admission: Admission?) -> Disposition {
        guard let admission, admission.captured.applicable,
              case .fullHistoryWithBoundedRecovery(let installed) = admission.path
        else { return .legacyHandling }
        guard admission.captured.completeIdentity, admission.captured == admission.current,
              installed == admission.captured else { return .staleOrdinaryAdmission }
        return .boundedOrdinaryRecovery
    }
}
