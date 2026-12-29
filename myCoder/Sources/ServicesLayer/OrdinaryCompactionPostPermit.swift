import Foundation
import MyCoderCore

/// An exact one-POST admission capability supplied only to the host transport
/// adapter. It is not a file-tool permission, provider request or receipt.
@MainActor
package final class OrdinaryCompactionPostPermit {
    package enum PermitFailure: Error, Equatable {
        case revoked
        case staleOwner
        case changedBody
        case alreadyClaimed
        case invalidResponse
    }

    private let scope: OrdinaryCompactionRecovery.Scope
    private let expectedBody: Data
    private let currentScope: OrdinaryCompactionRecovery.CurrentScope
    private var revoked = false
    package private(set) var wasClaimed = false
    private let physicalCapture: OrdinaryCompactionPhysicalEvidence.Capture
    private(set) var physicalClaim: OrdinaryCompactionPhysicalEvidence.Claim?
    private(set) var physicalResponse: OrdinaryCompactionPhysicalEvidence.Response?

    init(scope: OrdinaryCompactionRecovery.Scope, expectedBody: Data,
         currentScope: @escaping OrdinaryCompactionRecovery.CurrentScope,
         kind: OrdinaryCompactionPhysicalEvidence.Kind, commandID: UUID) {
        self.scope = scope
        self.expectedBody = expectedBody
        self.currentScope = currentScope
        physicalCapture = .init(owner: scope.owner, kind: kind, commandID: commandID, expectedBody: expectedBody)
    }

    /// - Input: none; consult exact live host scope and task cancellation.
    /// - Output: admission check only (repeatable during quota waits), or a throw.
    /// - What: revoke on stale scope; this is not a physical post claim.
    /// - Dependencies: MainActor scope and Task cancellation.
    package func authorize() throws {
        try Task.checkCancellation()
        guard !revoked else { throw PermitFailure.revoked }
        guard currentScope() == scope else {
            revoked = true
            throw PermitFailure.staleOwner
        }
    }

    /// - Input: actual encoded body about to be physically posted.
    /// - Output: a one-time claim, or throw without posting.
    /// - What: validate after all waits and routing; any mismatched body revokes.
    ///   Call immediately before the actual transport network invocation.
    /// - Dependencies: exact bytes, authorize and MainActor serialized state.
    package func claim(actualBody: Data) throws {
        try authorize()
        guard !wasClaimed else { throw PermitFailure.alreadyClaimed }
        guard actualBody == expectedBody else {
            revoked = true
            throw PermitFailure.changedBody
        }
        guard let claim = physicalCapture.claim(actualBody: actualBody) else {
            revoked = true
            throw PermitFailure.changedBody
        }
        physicalClaim = claim
        wasClaimed = true
    }

    /// - Input: strict terminal evidence from this actual physical response parser.
    /// - Output: paired one-use request/response witness, or refusal.
    /// - What: reject preclaim, duplicate, stale or unverified response admission.
    /// - Dependencies: physical capture and current-scope authorization.
    package func confirmVerifiedResponse(_ terminal: OrdinaryCompactionVerifiedTerminal) throws {
        try authorize()
        guard wasClaimed else {
            revoked = true
            throw PermitFailure.invalidResponse
        }
        guard physicalResponse == nil,
              let response = physicalCapture.confirmResponse(terminal) else { throw PermitFailure.invalidResponse }
        physicalResponse = response
    }

    /// - Input: none.
    /// - Output: no further authorization or claim.
    /// - What: revoke after completion/failure/cancellation so a late callback cannot post.
    /// - Dependencies: MainActor state.
    func revoke() { revoked = true }
}
