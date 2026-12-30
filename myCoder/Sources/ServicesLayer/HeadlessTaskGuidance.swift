import Foundation
import MyCoderCore
import MyCoderStorage

/// Guidance for the actual no-tool API host. A saved-session witness and actual
/// headless phase replace neither mounted ownership nor ordinary H05 history.
package enum HeadlessTaskGuidance {
    package struct Pending: Sendable {
        let session: HeadlessTaskGuidanceStoredSession
        let bridgeIdentity: ObjectIdentifier
        let route: TaskGuidanceOwnerReceipt.RouteIdentity
        let userID: String
        let prompt: String

        /// - Input: real reserved phase and original API request.
        /// - Output: exact atomically saved original human and bound text-only guidance.
        /// - What: check the session inside the actual initial write transaction; never a separate advisory check.
        /// - Dependencies: committed bounded Storage witness and canonical no-tool advice.
        @MainActor func saveAndPrepare(bridge: DatabaseBridge, turn: TurnPhaseCenter.Turn,
                                      phases: TurnPhaseCenter, ownerRules: String?) throws -> Prepared {
            guard !Task.isCancelled, phases.isActive(turn), ObjectIdentifier(bridge) == bridgeIdentity,
                  turn.sessionID?.utf8.elementsEqual(session.owner.sessionID.utf8) == true,
                  let assistantID = turn.assistantID, !assistantID.isEmpty else { throw CancellationError() }
            let human = try bridge.saveHeadlessTaskGuidanceUser(session: session, userID: userID, text: prompt)
            guard phases.isActive(turn), !Task.isCancelled else { throw CancellationError() }
            let advice = TaskGuidanceCardPlan.textOnlyAdvice(latestHumanPrompt: prompt)
            let system = Self.compose(advice, ownerRules: ownerRules)
            return .init(pending: self, turn: turn, authored: human, advice: advice, systemPrompt: system)
        }

        /// - Input: versioned canonical no-tool task advice and original configured system prompt.
        /// - Output: English guidance, scoped configured rules, and explicit absence of tools.
        /// - What: retain owner rules without advertising schemas or pretending any execution interface exists.
        /// - Dependencies: same canonical task blocks and TurnRulePrompt scope.
        private static func compose(_ advice: TaskGuidanceCardPlan.TextOnlyAdvice, ownerRules: String?) -> String {
            var blocks = advice.blocks.map(\.text)
            if let ownerRules, !ownerRules.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append("Owner rules (scoped to this text-only interface):\n" + TurnRulePrompt.scoped(ownerRules, allowed: []))
            }
            blocks.append("This unattended API turn has no tools or project access. Answer with text using the available conversation evidence only. Do not emit executable tool calls, request approvals, or claim actions, tests or retrieval that did not occur.")
            return blocks.joined(separator: "\n\n")
        }
    }

    package struct Prepared: Sendable {
        fileprivate let pending: Pending
        fileprivate let turn: TurnPhaseCenter.Turn
        fileprivate let authored: TaskGuidanceStoredHumanObservation
        package let advice: TaskGuidanceCardPlan.TextOnlyAdvice
        package let systemPrompt: String

        /// - Input: original live turn, bridge and phase center.
        /// - Output: no value or refusal of changed ownership/physical source.
        /// - What: before any physical post deny cancellation, later human rows, replaced parts or stale phase.
        /// - Dependencies: same exact bounded headless human reread, physical identities.
        @MainActor func admit(bridge: DatabaseBridge, turn current: TurnPhaseCenter.Turn,
                              phases: TurnPhaseCenter) throws {
            guard current == turn, phases.isActive(turn), ObjectIdentifier(bridge) == pending.bridgeIdentity,
                  !Task.isCancelled else { throw CancellationError() }
            let human = try bridge.db.readHeadlessTaskGuidanceHuman(session: pending.session, userID: pending.userID,
                originalText: pending.prompt)
            guard human.rowID == authored.rowID, human.createdAtSeconds == authored.createdAtSeconds,
                  human.parts.first.map({ Data($0.id.utf8) }) == authored.parts.first.map({ Data($0.id.utf8) }),
                  phases.isActive(turn), !Task.isCancelled else { throw CancellationError() }
        }

        /// - Input: original live phase and actual terminal reply/usage.
        /// - Output: committed assistant or stale owner refusal.
        /// - What: Storage compares the same authored witness in the actual write transaction, including local Stop.
        /// - Dependencies: headless atomic terminal CAS and exact reserved assistant identifier.
        @MainActor func commitReply(bridge: DatabaseBridge, turn current: TurnPhaseCenter.Turn,
            phases: TurnPhaseCenter, reply: Message) throws {
            guard current == turn, phases.isActive(turn), ObjectIdentifier(bridge) == pending.bridgeIdentity,
                  turn.assistantID?.utf8.elementsEqual(reply.id.utf8) == true else { throw CancellationError() }
            try bridge.saveHeadlessTaskGuidanceReply(session: pending.session, authored: authored,
                assistantID: reply.id, text: reply.content, usage: reply.usage)
        }

        /// - Input: actual physical direct provider target from existing rotation authorization.
        /// - Output: no value or refusal; existing provider validation remains mandatory.
        /// - What: do not move a captured initially single-route request to a newly configured backup.
        /// - Dependencies: content-free route identity and exact live unattended owner.
        @MainActor package func authorizeTarget(_ target: RotationTarget, bridge: DatabaseBridge,
            turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) throws {
            guard TaskGuidanceOwnerReceipt.RouteIdentity(route: .openAICompatible(baseURL: target.baseURL,
                apiKey: nil, model: target.model), providerID: target.providerID, modelID: target.model) == pending.route
            else { throw DirectRouteInvalidated() }
            do {
                try admit(bridge: bridge, turn: turn, phases: phases)
            } catch {
                throw DirectRouteInvalidated()
            }
        }
    }

    /// - Input: real API plain text.
    /// - Output: whether the initial bounded headless profile path supports this payload.
    /// - What: leave slash/empty/oversized legacy requests unchanged, not falsely reported as guided.
    /// - Dependencies: bounded latest-human storage contract.
    package static func supports(_ prompt: String) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("/") && prompt.utf8.count <= 65_536
    }

    /// - Input: original request and already selected content-free direct route.
    /// - Output: provisional exact physical session/author capture before its write.
    /// - What: no manufactured scene/feed IDs or assistant history; a real API-generated human identifier is retained.
    /// - Dependencies: headless saved-session read and already captured direct route.
    @MainActor static func capture(bridge: DatabaseBridge, sessionID: String, model: String, userID: String,
                                  prompt: String, route: TaskGuidanceOwnerReceipt.RouteIdentity) throws -> Pending {
        guard !Task.isCancelled, supports(prompt), route.kind == .direct, route.model == Data(model.utf8),
              let generation = bridge.db.startupReadReceipt else { throw DirectRouteInvalidated() }
        let session = try bridge.db.readHeadlessTaskGuidanceSession(sessionID: sessionID, expectedGeneration: generation)
        return .init(session: session, bridgeIdentity: ObjectIdentifier(bridge), route: route, userID: userID, prompt: prompt)
    }
}
