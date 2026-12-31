import Foundation

/// Owner-supplied credential storage; no implicit global preference fallback.
package protocol ProviderCredentialBackend: Sendable {
    /// - Input: typed namespace and exact identifier.
    /// - Output: stored string or nil; throws on unavailable ownership.
    /// - What: Reads only the supplied namespace in the backend owner.
    /// - Dependencies: ProviderCredentialKind.
    func value(kind: ProviderCredentialKind, identifier: String) throws -> String?
    /// - Input: value, typed namespace and exact identifier.
    /// - Output: none; throws if the owner cannot persist it.
    /// - What: Writes only the exact supplied credential.
    /// - Dependencies: ProviderCredentialKind.
    func store(_ value: String, kind: ProviderCredentialKind, identifier: String) throws
    /// - Input: typed namespace and exact identifier.
    /// - Output: none; throws if the owner cannot remove it.
    /// - What: Removes only the named credential and namespace.
    /// - Dependencies: ProviderCredentialKind.
    func remove(kind: ProviderCredentialKind, identifier: String) throws
    /// - Input: none; reads this backend owner.
    /// - Output: API-key identifiers; throws on unavailable ownership.
    /// - What: Lists API-key identifiers without returning secrets.
    /// - Dependencies: backend owner.
    func apiKeyIdentifiers() throws -> [String]
}

/// Identically named API keys and local passwords occupy different namespaces.
package enum ProviderCredentialKind: Int64, Sendable {
    case apiKey = 1
    case secret = 2
}

/// Explicit inspection cannot fall back to an unrelated global preference domain.
package enum ProviderCredentialOwnerError: Error, Equatable {
    case notExplicitOwner
}
