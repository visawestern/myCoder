import Foundation
import MyCoderCore

/// Stable facts about one eligible persisted part of a visible lite message.
package struct ToolResultPartIdentity: Hashable, Sendable {
    package let recordID: String
    package let ordinal: Int
    package let callID: String
    package let toolName: String
    package let storedLength: Int
}

/// A memory-only receipt for an inspector result. The snapshot identity
/// distinguishes reloaded bytes even if physical ID, name and length match.
package struct ToolResultReadReceipt: Hashable, Sendable {
    package let snapshotID: UUID
    package let part: ToolResultPartIdentity

    package init(snapshotID: UUID, part: ToolResultPartIdentity) {
        self.snapshotID = snapshotID
        self.part = part
    }
}

package enum ToolResultReadLogic {
    /// - Input: current visible lite message, never a tool/provider reply.
    /// - Output: only stored, unloaded, uniquely owned logical calls.
    /// - What: maps original part positions to existing persisted row IDs; rejects duplicate identities.
    /// - Dependencies: `Message.litePartRecordIDs`, `ToolResultMeta`.
    package static func eligibleParts(in message: Message) -> [String: ToolResultPartIdentity] {
        guard !message.isStreaming, message.isFinished,
              let recordIDs = message.litePartRecordIDs, recordIDs.count == message.parts.count,
              Set(recordIDs).count == recordIDs.count else { return [:] }
        var seen: Set<String> = []
        var eligible: [String: ToolResultPartIdentity] = [:]
        for (index, part) in message.parts.enumerated() {
            guard case .toolCall(let name, _, let result, let callID) = part,
                  let callID, !callID.isEmpty else { continue }
            guard seen.insert(callID).inserted else {
                eligible.removeValue(forKey: callID)
                continue
            }
            guard result == nil, let stored = message.toolResultMeta[callID],
                  stored.hasStoredResult, stored.callID == callID,
                  !recordIDs[index].isEmpty else { continue }
            eligible[callID] = ToolResultPartIdentity(recordID: recordIDs[index], ordinal: index, callID: callID,
                                                      toolName: name, storedLength: stored.length)
        }
        return eligible
    }

    /// - Input: rendered steps and current owner-bound availability.
    /// - Output: newly confirmed stored flags on exact unloaded steps only.
    /// - What: refreshes a cached row's absent→present metadata without changing inline results or renderer-wide caches.
    /// - Dependencies: `ToolCallInspectorStep`.
    package static func refreshingOwnedAvailability(in steps: [ToolCallInspectorStep],
                                                     eligible: [String: ToolResultPartIdentity],
                                                     snapshotID: UUID?) -> [ToolCallInspectorStep] {
        guard snapshotID != nil, !eligible.isEmpty else { return steps }
        return steps.map { step in
            guard !step.hasStoredResult, step.result == nil, let callID = step.callID,
                  eligible[callID]?.toolName == step.name else { return step }
            return ToolCallInspectorStep(id: step.id, name: step.name, args: step.args, result: nil,
                                         callID: callID, hasStoredResult: true)
        }
    }

    /// - Input: displayed step, current eligible parts and current lite snapshot.
    /// - Output: exact matching receipt, or no permission to load/reuse.
    /// - What: checks the same typed facts in the read path and on every cache projection.
    /// - Dependencies: `ToolCallInspectorStep`.
    package static func receipt(for step: ToolCallInspectorStep, eligible: [String: ToolResultPartIdentity],
                                snapshotID: UUID?) -> ToolResultReadReceipt? {
        guard let snapshotID, let callID = step.callID, step.result == nil, step.hasStoredResult,
              let part = eligible[callID], part.toolName == step.name else { return nil }
        return ToolResultReadReceipt(snapshotID: snapshotID, part: part)
    }

    /// - Input: currently drawn steps and their owned receipt-scoped memo.
    /// - Output: those same steps with only their own eligible stored results.
    /// - What: stays typed through display and Copy; a fallback step ID cannot borrow another step's call ID.
    /// - Dependencies: `receipt`, `ToolCallInspectorStep`.
    package static func projectMemo(onto steps: [ToolCallInspectorStep], eligible: [String: ToolResultPartIdentity],
                                    snapshotID: UUID?, memo: [ToolResultReadReceipt: String]) -> [ToolCallInspectorStep] {
        guard !memo.isEmpty else { return steps }
        return steps.map { step in
            guard let receipt = receipt(for: step, eligible: eligible, snapshotID: snapshotID),
                  let value = memo[receipt] else { return step }
            return ToolCallInspectorStep(id: step.id, name: step.name, args: step.args,
                                         result: value, callID: step.callID, hasStoredResult: step.hasStoredResult)
        }
    }
}
