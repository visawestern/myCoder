import Foundation
import MyCoderCore
import MyCoderStorage

/// Read-only prerequisite for a future actual continuation host. This never
/// selects a new role, changes a stage, renders advice or dispatches a request.
package enum TaskGuidanceContinuationLineage {
    /// - Input: freshly captured genuine human authored receipt, exact retained scope and bare new request.
    /// - Output: one verified prior lineage observation or nil.
    /// - What: read adjacent preceding completed source only from the same physical new human owner.
    /// - Dependencies: bounded actual authored read and transactional lineage predecessor validation.
    @MainActor package static func observePrior(authored: TaskGuidanceOwnerReceipt.AuthoredObservation,
        scope current: TaskGuidanceOwnerReceipt.Scope, prompt: String, bridge: DatabaseBridge) throws
        -> TaskGuidanceLineageRecord? {
        let pending = authored.pending
        guard !Task.isCancelled, pending.human.origin == .human, current.contextMode == .normal,
              current.bridge == ObjectIdentifier(bridge),
              TaskGuidanceLineageRecord.isEligibleContinuationRequest(prompt),
              let id = String(data: pending.human.rowID, encoding: .utf8),
              pending.matchesBeforeAdmission(scope: current, userID: id, prompt: prompt)
        else { return nil }
        let observation = try bridge.db.readTaskGuidanceLatestHuman(owner: current.storedOwner,
            expectedStorage: current.storage, userID: id, rawAuthoredText: prompt)
        guard TaskGuidanceOwnerReceipt.observePersistedHuman(pending, scope: current, observation: observation) == authored,
              !Task.isCancelled else { return nil }
        return try bridge.db.readOrdinaryTaskGuidanceLineageBeforeHuman(observation, prompt: prompt)
    }
}
