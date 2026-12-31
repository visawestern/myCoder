import Foundation
import MyCoderCore
import MyCoderStorage

/// Original app-local Serve connection authority, not a server startup grant.
/// The app supplies a denial-only witness of its existing selected connection.
package struct CapturedRoutedServeConnection: Sendable {
    package let port: Int
    private let current: @MainActor @Sendable () -> Bool

    /// - Input: original local port and owning connection witness.
    /// - Output: one retained app-local authorization, never another endpoint.
    /// - What: keep connection identity out of mutable graph selection.
    /// - Dependencies: original app connection epoch and client identity.
    package init(port: Int, current: @escaping @MainActor @Sendable () -> Bool) {
        self.port = port
        self.current = current
    }

    /// - Input: retained original app-local connection callback.
    /// - Output: live denial-only status.
    /// - What: recheck the same connection without new transport authority.
    /// - Dependencies: original owning connection witness.
    @MainActor package func isCurrent() -> Bool { current() }
}

/// The previously supported unguided registered-reader transport, frozen
/// before discovery. This value is never accepted for a guided non-direct
/// role, a writer, a fallback route or a new local tool authority.
package struct CapturedRoutedNonDirectReaderRoute: Sendable {
    private enum Transport: Sendable {
        case acp(endpoint: String, key: String)
        case mimo(CapturedRoutedServeConnection)
    }

    package let role: ModelRole
    package let assignment: ModelAssignment
    package let mode: AgentMode
    private let transport: Transport

    /// - Input: original resolved reader and already connected local Serve owner.
    /// - Output: exact non-direct transport or absence without permission expansion.
    /// - What: reject ambiguous/missing providers, unowned credentials and non-local Serve.
    /// - Dependencies: role resolver, the captured request domain and connection witness.
    init?(role: ModelRole, assignment: ModelAssignment, context: RoleTransportContext,
          serveConnection: CapturedRoutedServeConnection?) {
        // The local reader allowlist cannot constrain a server's autonomous
        // Build/Compose agent. Only its already supported Plan mode has the
        // intended read-only contract; never upgrade that remote capability.
        guard context.agentMode == .plan, context.requestDomain != nil,
              Self.exactCatalog(assignment, context: context) else { return nil }
        switch RoleTransportResolver.kind(for: assignment, context: context) {
        case .acp(let endpoint, let key, _):
            transport = .acp(endpoint: endpoint, key: key)
        case .mimoServe:
            guard let serveConnection, serveConnection.port == context.serverPort,
                  (1...65535).contains(serveConnection.port) else { return nil }
            transport = .mimo(serveConnection)
        case .openAICompatible, .unresolved: return nil
        }
        self.role = role
        self.assignment = assignment
        mode = context.agentMode
    }

    /// - Input: the actual graph role, assignment and live/frozen request domain.
    /// - Output: true only for the exact original provider, model, mode and endpoint/key.
    /// - What: reject a later transport replacement or Unicode-equivalent alias.
    /// - Dependencies: original typed route and the exact current catalog.
    package func matches(role: ModelRole, assignment: ModelAssignment, context: RoleTransportContext) -> Bool {
        guard role == self.role, assignment.providerID.utf8.elementsEqual(self.assignment.providerID.utf8),
              assignment.modelID.utf8.elementsEqual(self.assignment.modelID.utf8),
              assignment.parameters == self.assignment.parameters, mode == context.agentMode,
              context.requestDomain != nil, Self.exactCatalog(assignment, context: context) else { return false }
        switch (transport, RoleTransportResolver.kind(for: assignment, context: context)) {
        case let (.acp(endpoint, key), .acp(liveEndpoint, liveKey, model)):
            return endpoint.utf8.elementsEqual(liveEndpoint.utf8) && key.utf8.elementsEqual(liveKey.utf8)
                && assignment.modelID.utf8.elementsEqual(model.utf8)
        case let (.mimo(connection), .mimoServe(model, provider)):
            return connection.port == context.serverPort && assignment.modelID.utf8.elementsEqual(model.utf8)
                && assignment.providerID.utf8.elementsEqual(provider.utf8)
        default: return false
        }
    }

    /// - Input: the original connection owner, if this route uses Serve.
    /// - Output: false when that exact app-local connection has been revoked.
    /// - What: never treat a new same-port client as the original connection.
    /// - Dependencies: retained connection identity/epoch witness.
    @MainActor package func connectionCurrent() -> Bool {
        if case .mimo(let connection) = transport { return connection.isCurrent() }
        return true
    }

    /// - Input: a resolved role model and its provider catalog.
    /// - Output: one exact, advertised provider/model entry.
    /// - What: fail closed on duplicates or canonically equal but byte-different IDs.
    /// - Dependencies: the existing provider catalog (not a global credential fallback).
    private static func exactCatalog(_ assignment: ModelAssignment, context: RoleTransportContext) -> Bool {
        let id = assignment.providerID
        let local = context.localProviders.filter { $0.id == id }
        let custom = context.customProviders.filter { $0.id == id }
        let server = context.serverProviders.filter { $0.id == id }
        guard !id.isEmpty, !assignment.modelID.isEmpty, local.count + custom.count + server.count == 1 else { return false }
        if let provider = custom.first {
            return provider.id.utf8.elementsEqual(id.utf8) && provider.isEnabled
                && provider.models.contains { $0.utf8.elementsEqual(assignment.modelID.utf8) }
        }
        if let provider = server.first {
            return context.serverConnected && provider.id.utf8.elementsEqual(id.utf8)
                && provider.models.keys.contains { $0.utf8.elementsEqual(assignment.modelID.utf8) }
        }
        return false
    }
}
