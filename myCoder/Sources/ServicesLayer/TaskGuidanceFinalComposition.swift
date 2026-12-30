import Foundation
import MyCoderCore
import MyCoderStorage

/// Final owner-bound G-A2 composition seam. No caller is installed here.
/// A host supplies its already-admitted H05 shell and one coherent current
/// snapshot before wire projection. No new history read, phase, tool grant,
/// model invocation, or mutation. The actual host still authorizes dispatch.
package enum TaskGuidanceFinalComposition {
    package enum Refusal: Equatable, Sendable {
        case ownerOrRouteChanged
        case phaseUnavailable
        case authoredRowUnavailable
        case planMismatch
        case toolContractChanged
        case compositionRefused
    }

    /// Exact system and advertised-schema prefix only. It says nothing about
    /// prior message ordering, provider caching, token counts or billed cost.
    /// No task ID/nonce is rendered into any instruction.
    package struct WirePrefix: Equatable, Sendable {
        package let systemBytes: Data
        package let nativeSchemaBytes: Data?
        private let owner: OrdinaryStoredHistoryOwner
        private let storage: LocalCommandStorageStamp
        private let route: TaskGuidanceOwnerReceipt.RouteIdentity
        private let mode: ContextMode

        fileprivate init(scope: TaskGuidanceOwnerReceipt.Scope, systemBytes: Data,
                         nativeSchemaBytes: Data?) {
            owner = scope.storedOwner
            storage = scope.storage
            route = scope.route
            mode = scope.contextMode
            self.systemBytes = systemBytes
            self.nativeSchemaBytes = nativeSchemaBytes
        }

        /// - Input: actual previous retained system/schema prefix, if observed.
        /// - Output: exact equality limited to the same ordinary owner and route.
        /// - What: no stale profile reuse or provider KV-hit claim; the history
        ///   projection and actual provider metadata are independent evidence.
        /// - Dependencies: exact owner/storage/route and serialized bytes.
        package func matchesOrdinaryPrefix(_ previous: WirePrefix?) -> Bool {
            guard let previous, mode == .normal, previous.mode == .normal else { return false }
            return self == previous
        }
    }

    package struct Prepared {
        package let bound: TaskGuidanceOwnerReceipt.Bound
        package let guidance: TaskGuidanceCardPlan.Receipt
        package let instruction: TurnDelivery.Instruction
        package let advertisedNativeTools: [ToolSchema]?
        package let wirePrefix: WirePrefix
        package var priorLineage: TaskGuidanceLineageRecord? = nil

        /// - Input: retained admitted scope, actual current route and schemas,
        ///   fresh coherent owner-bound snapshot and exact live phase.
        /// - Output: true only while the original composition is usable.
        /// - What: deny changed route/owner/phase/schema; never recompose on a
        ///   continuation or move task advice after the original capture.
        /// - Dependencies: final H05 receipt and owner-bound schema identity.
        @MainActor package func matchesRetained(scope current: TaskGuidanceOwnerReceipt.Scope,
                                                actualRoute: TaskGuidanceOwnerReceipt.RouteIdentity,
                                                actualNativeTools: [ToolSchema]?,
                                                bridge: DatabaseBridge,
                                                snapshot: OrdinaryStoredHistorySnapshot,
                                                turn: TurnPhaseCenter.Turn,
                                                phases: TurnPhaseCenter) -> Bool {
            guard TaskGuidanceFinalComposition.ownerCurrent(current, route: actualRoute,
                      bridge: bridge, snapshot: snapshot),
                  phases.isActive(turn), !phases.isOrdinaryTerminalReserved(turn),
                  bound.matchesRetained(scope: current, snapshot: snapshot, turn: turn, phases: phases)
            else { return false }
            do {
                return try TaskGuidanceFinalComposition.schemaBytes(actualNativeTools) == wirePrefix.nativeSchemaBytes
            } catch { return false }
        }
    }

    package enum Outcome {
        case ready(Prepared)
        case refused(Refusal)

        package var prepared: Prepared? {
            if case .ready(let result) = self { return result }
            return nil
        }

        package var refusal: Refusal? {
            if case .refused(let reason) = self { return reason }
            return nil
        }
    }

    /// - Input: actual provisional human evidence and plan, retained verified
    ///   scope, content-free physical route, actual already advertised schemas,
    ///   coherent H05 human/shell snapshot and existing admitted turn.
    /// - Output: one deterministic composed instruction/receipt, or refusal;
    ///   never a legacy fallback disguised as active guidance.
    /// - What: preserve existing actual tool contract and decision metadata,
    ///   replace only model-facing instruction blocks on successful binding.
    ///   A refused optional guidance path must not modify the ordinary send.
    /// - Dependencies: TaskGuidanceOwnerReceipt, TaskGuidanceSystemComposition.
    @MainActor package static func bindAndCompose(
        authored: TaskGuidanceOwnerReceipt.AuthoredObservation,
        plan: TaskGuidanceCardPlan.Plan, latestHumanPrompt: String,
        scope current: TaskGuidanceOwnerReceipt.Scope,
        actualRoute: TaskGuidanceOwnerReceipt.RouteIdentity,
        bridge: DatabaseBridge, snapshot: OrdinaryStoredHistorySnapshot,
        turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
        existing: TurnDelivery.Instruction,
        actualNativeTools: [ToolSchema]?,
        toolInterface: TaskGuidanceSystemComposition.ToolInterface,
        environment: TaskGuidanceSystemComposition.Environment, ownerRules: String,
        interactionMode: PromptInteractionMode,
        projectPolicy: TaskGuidanceProjectEngineeringPolicy? = nil,
        priorLineage: TaskGuidanceLineageRecord? = nil,
        continuationHuman: TaskGuidanceStoredHumanObservation? = nil
    ) -> Outcome {
        guard ownerCurrent(current, route: actualRoute, bridge: bridge, snapshot: snapshot)
        else { return .refused(.ownerOrRouteChanged) }
        guard phases.isActive(turn), !phases.isOrdinaryTerminalReserved(turn)
        else { return .refused(.phaseUnavailable) }
        guard let bound = TaskGuidanceOwnerReceipt.bind(authored, scope: current,
                  snapshot: snapshot, turn: turn, phases: phases)
        else { return .refused(.authoredRowUnavailable) }
        guard bound.identifies(plan), projectPolicy.map({ $0.matches(existing: existing, plan: plan) }) != false,
              (plan.receipt.recommendation.source == .continuationReceipt || plan.receipt.explicitStageTransition != nil) == (priorLineage != nil)
        else { return .refused(.planMismatch) }
        if let priorLineage {
            guard let evidence = TaskGuidanceLineagePlanEvidence(plan: plan, continuing: priorLineage),
                  evidence.matchesOriginalRequest(latestHumanPrompt), let continuationHuman, let assistantID = turn.assistantID,
                  let userID = String(data: authored.pending.human.rowID, encoding: .utf8)
            else { return .refused(.planMismatch) }
            do {
                guard try bridge.db.matchesOrdinaryTaskGuidancePredecessor(owner: current.storedOwner,
                    expectedStorage: current.storage, userID: userID, assistantID: assistantID,
                    prompt: latestHumanPrompt, expected: priorLineage, authored: continuationHuman) else { return .refused(.planMismatch) }
            } catch { return .refused(.planMismatch) }
        }
        do {
            let composition = try TaskGuidanceSystemComposition.compose(guidance: plan,
                latestHumanPrompt: latestHumanPrompt, currentOwner: current.owner, mode: current.agentMode,
                contract: existing.contract, toolInterface: toolInterface, environment: environment,
                ownerRules: ownerRules, interactionMode: interactionMode, projectPolicy: projectPolicy)
            let actualBytes = try schemaBytes(actualNativeTools)
            guard try schemaBytes(composition.nativeTools) == actualBytes,
                  composition.actualToolNames.map({ Data($0.utf8) }) == existing.contract.names.map({ Data($0.utf8) })
            else { return .refused(.toolContractChanged) }
            let blocks = composition.blocks.map {
                HarnessPromptQuality.NamedBlock(title: $0.id, text: $0.text)
            }
            // Existing decision is dispatch/console metadata, not the model
            // profile. The new guidance receipt and exact blocks describe wire.
            let instruction = TurnDelivery.Instruction(text: composition.text,
                decision: existing.decision, blocks: blocks, contract: existing.contract,
                directProjectEnvironment: existing.directProjectEnvironment)
            let result = Prepared(bound: bound, guidance: composition.guidanceReceipt,
                instruction: instruction, advertisedNativeTools: actualNativeTools,
                wirePrefix: .init(scope: current, systemBytes: Data(instruction.text.utf8),
                                  nativeSchemaBytes: actualBytes), priorLineage: priorLineage)
            guard result.matchesRetained(scope: current, actualRoute: actualRoute,
                actualNativeTools: actualNativeTools, bridge: bridge, snapshot: snapshot,
                turn: turn, phases: phases) else { return .refused(.ownerOrRouteChanged) }
            return .ready(result)
        } catch { return .refused(.compositionRefused) }
    }

    /// - Input: retained scope, actual current content-free route and caller's coherent snapshot.
    /// - Output: matching bridge/prepared generation/schema stamp, or refusal.
    /// - What: only one read-only current schema cookie check; no raw history re-read.
    /// - Dependencies: LocalCommandStorageStamp, H05 snapshot identity.
    @MainActor private static func ownerCurrent(_ current: TaskGuidanceOwnerReceipt.Scope,
                                                route: TaskGuidanceOwnerReceipt.RouteIdentity,
                                                bridge: DatabaseBridge,
                                                snapshot: OrdinaryStoredHistorySnapshot) -> Bool {
        current.route.kind == .direct && current.route == route
            && current.bridge == ObjectIdentifier(bridge)
            && current.owner.databaseVisit == current.storage.generation.guidanceVisitIdentity
            && bridge.db.localCommandStorageStamp(expectedGeneration: current.storage.generation) == current.storage
            && snapshot.owner == current.storedOwner && snapshot.storage == current.storage
            && (current.contextMode != .normal || snapshot.includesOrdinaryWireLedger)
    }

    /// - Input: exactly the native schema array the actual host will advertise.
    /// - Output: canonical ordered bytes, including distinction between nil and empty.
    /// - What: compare real schema/description/argument changes, not names alone.
    /// - Dependencies: existing JSONValue exact encoder.
    private static func schemaBytes(_ tools: [ToolSchema]?) throws -> Data? {
        try tools.map { try JSONValue.array($0.map(\.json)).encoded() }
    }
}
