import Foundation
import MyCoderCore
import MyCoderStorage

/// Saved plain-text composer-only provisional guidance. Never sends, grants
/// tools or replaces ordinary history. Actual phase and dispatch binding remain
/// mandatory for any future use of this evidence.
package struct ComposerTaskGuidanceCapture: Sendable {
    package let pending: TaskGuidanceOwnerReceipt.Pending
    package var userID: String { pending.scope.owner.taskID.uuidString }

    package enum SavedRoot: Sendable, Equatable {
        case standalone
        case project(Data)

        package var value: Data? {
            if case .project(let path) = self { return path }
            return nil
        }
    }

    /// - Input: exact live project ID/path and current exact saved SQLite owner.
    /// - Output: verified projectless or project root, never a fallback owner.
    /// - What: the real standalone workspace uses both sentinel values; either both
    ///   nil or both exact sentinels is valid, never a mixed/foreign alias.
    /// - Dependencies: ChatSession.standaloneProjectKey and byte-exact UTF-8.
    package static func savedRoot(projectID: String?, projectPath: String?,
                                  owner: OrdinaryStoredHistoryOwner) -> SavedRoot? {
        let standalone = ChatSession.standaloneProjectKey
        if owner.storedProjectID.utf8.elementsEqual(standalone.utf8) {
            let nilPair = projectID == nil && projectPath == nil
            let sentinelPair = projectID?.utf8.elementsEqual(standalone.utf8) == true
                && projectPath?.utf8.elementsEqual(standalone.utf8) == true
            guard nilPair || sentinelPair,
                  owner.storedDirectory.isEmpty || owner.storedDirectory.utf8.elementsEqual(standalone.utf8)
            else { return nil }
            return .standalone
        }
        guard !owner.storedProjectID.isEmpty,
              projectID?.utf8.elementsEqual(owner.storedProjectID.utf8) == true,
              let projectPath, !projectPath.isEmpty,
              projectPath.utf8.elementsEqual(owner.storedDirectory.utf8) else { return nil }
        return .project(Data(projectPath.utf8))
    }

    /// - Input: actual selected route settings before task capture.
    /// - Output: key-free direct identity; non-direct routes absent.
    /// - What: reuse actual routing precedence without secure credential lookup or returning a transport.
    /// - Dependencies: SendRouteResolver (identity-only credentialLookup nil).
    package static func directRouteIdentity(provider: String, model: String,
                                            serverConnected: Bool, isACP: Bool,
                                            custom: [CustomProvider], local: [LocalProviderConfig],
                                            serverProviderIDs: [String]) -> TaskGuidanceOwnerReceipt.RouteIdentity? {
        let route = SendRouteResolver.route(selectedProviderID: provider, selectedModel: model,
            serverConnected: serverConnected, isACP: isACP, customProviders: custom, localProviders: local,
            serverProviderIDs: serverProviderIDs, credentialLookup: nil)
        guard let identity = TaskGuidanceOwnerReceipt.RouteIdentity(route: route, providerID: provider, modelID: model),
              identity.kind == .direct else { return nil }
        return identity
    }

    package struct Prepared: Sendable {
        package let authored: TaskGuidanceOwnerReceipt.AuthoredObservation
        package let plan: TaskGuidanceCardPlan.Plan
        package var priorLineage: TaskGuidanceLineageRecord? = nil
        package var continuationHuman: TaskGuidanceStoredHumanObservation? = nil
        package var continuationLegacySubject: String? = nil
    }

    /// - Input: exact registered project owner, current authored request and actual mode.
    /// - Output: only a first engineering planning/test phase supported by the request.
    /// - What: this is applicability, not proof of a completed stage, stack or assigned atom.
    ///   A broad implementation retains the unspecified stage until a real atom is selected.
    /// - Dependencies: TaskGuidanceProfileSelection and exact registered project ownership.
    package static func initialStage(projectRoot: Data?, prompt: String, mode: AgentMode) -> TaskGuidanceStageContext {
        guard let projectRoot, !projectRoot.isEmpty else { return .init() }
        let recommendation = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
                                                                      mode: mode, isSoftwareProject: true)
        switch (mode, recommendation.recommendedProfile) {
        case (.plan, .projectArchitecture):
            if TaskGuidanceProfileSelection.isExplicitNewSaaS(prompt) {
                return .init(scope: .newProduct, stage: .requirements, saasInScope: true)
            }
            return .init(scope: .existingChange, stage: .architectureEvidence)
        case (.plan, .atomicTaskPlanning):
            return .init(scope: .existingChange, stage: .atomicDecomposition)
        case (.build, .implementation), (.build, .repair):
            return .init(scope: .existingChange)
        case (.build, .testing):
            return .init(scope: .existingChange, stage: .verifyAtom)
        default: return .init()
        }
    }

    /// - Input: actual pre-suspension host scope and unchanged plain human text.
    /// - Output: pending capture with preassigned user row ID, or none.
    /// - What: only this initial direct composer; no unverified stage or stack.
    /// - Dependencies: TaskGuidanceOwnerReceipt and actual storage generation.
    package static func capture(scope: TaskGuidanceOwnerReceipt.Scope, prompt: String) -> Self? {
        guard scope.route.kind == .direct,
              scope.owner.databaseVisit == scope.storage.generation.guidanceVisitIdentity,
              scope.stage == initialStage(projectRoot: scope.owner.projectRoot, prompt: prompt, mode: scope.agentMode),
              scope.verifiedStack == nil || scope.stackEvidence != nil,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"),
              let pending = TaskGuidanceOwnerReceipt.capture(scope: scope, origin: .human,
                  userID: scope.owner.taskID.uuidString, prompt: prompt)
        else { return nil }
        return .init(pending: pending)
    }

    /// - Input: actual captured composer payload, original target and attachment presence.
    /// - Output: whether this is still the exact preassigned text-only request.
    /// - What: a handoff can retain but not replace the original task identity.
    /// - Dependencies: TaskGuidanceOwnerReceipt.Pending.
    package func matchesPayload(text: String, sessionID: String?, hasAttachments: Bool) -> Bool {
        !hasAttachments && sessionID?.utf8.elementsEqual(pending.scope.storedOwner.sessionID.utf8) == true
            && pending.matchesBeforeAdmission(scope: pending.scope, userID: userID, prompt: text)
    }

    /// - Input: freshly observed same-owner scope, original human bytes and actual bridge after append.
    /// - Output: bounded provisional authored observation and pure profile plan.
    /// - What: one indexed read after the final live scope observation, no intervening callback
    ///   or full history read; no assistant nonce or execution grant.
    /// - Dependencies: TaskGuidanceLatestHumanStorage and exact owner receipt.
    @MainActor package func prepare(scope current: TaskGuidanceOwnerReceipt.Scope,
                                    prompt: String, bridge: DatabaseBridge) throws -> Prepared? {
        guard !Task.isCancelled, ObjectIdentifier(bridge) == current.bridge,
              pending.matchesBeforeAdmission(scope: current, userID: userID, prompt: prompt)
        else { return nil }
        let observation = try bridge.db.readTaskGuidanceLatestHuman(owner: current.storedOwner,
            expectedStorage: current.storage, userID: userID, rawAuthoredText: prompt)
        guard !Task.isCancelled,
              let authored = TaskGuidanceOwnerReceipt.observePersistedHuman(pending, scope: current,
                  observation: observation) else { return nil }
        let explicitTransition = TaskGuidanceExplicitStageTransition.recognize(prompt)
        if current.contextMode == .normal, TaskGuidanceLineageRecord.isEligibleContinuationRequest(prompt),
           let prior = try bridge.db.readOrdinaryTaskGuidanceLineageBeforeHuman(observation, prompt: prompt),
           prior.plan.modeRaw == current.agentMode.rawValue,
           let legacySubject = try bridge.db.ordinaryTaskGuidanceRootRequest(owner: current.storedOwner,
               expectedStorage: current.storage, prior: prior),
           let profile = TaskGuidanceProfile(rawValue: prior.plan.profileRaw),
           let inheritedStage = proposedStage(prior: prior, mode: current.agentMode, profile: profile,
                                             explicitTransition: explicitTransition),
           sameVerifiedPredecessorStack(prior: prior, current: current, profile: profile, stage: inheritedStage),
           let inherited = TaskGuidanceOwnerReceipt.Scope(owner: current.owner,
               backendProjectEpoch: current.backendProjectEpoch, backendChatEpoch: current.backendChatEpoch,
               bridge: current.bridge, storedOwner: current.storedOwner, storage: current.storage,
               contextMode: current.contextMode, agentMode: current.agentMode, route: current.route,
               stage: inheritedStage, verifiedStack: inheritedStage.scope == .newProduct ? nil : current.verifiedStackLabel,
               stackEvidence: inheritedStage.scope == .newProduct ? nil : current.stackEvidence),
           let nextPending = TaskGuidanceOwnerReceipt.capture(scope: inherited, origin: .human,
               userID: userID, prompt: prompt),
           let nextAuthored = TaskGuidanceOwnerReceipt.observePersistedHuman(nextPending, scope: inherited, observation: observation) {
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: current.agentMode,
                taskOwner: current.owner, context: inherited.stage, verifiedStack: inherited.verifiedStackLabel,
                continuation: explicitTransition == nil ? .init(owner: current.owner, priorProfile: profile) : nil,
                approvedStageTransition: explicitTransition)
            if !Task.isCancelled, TaskGuidanceLineagePlanEvidence(plan: plan, continuing: prior) != nil {
                return .init(authored: nextAuthored, plan: plan, priorLineage: prior, continuationHuman: observation,
                    continuationLegacySubject: legacySubject)
            }
        }
        // An unsupported or unproven explicit next-stage request must not
        // masquerade as a new neutral guided task in ordinary or Point modes.
        if explicitTransition != nil { return nil }
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: current.agentMode,
            taskOwner: current.owner, context: current.stage, verifiedStack: current.verifiedStackLabel)
        return .init(authored: authored, plan: plan)
    }

    /// - Input: exact persisted predecessor, newly verified live scope and relevant profile.
    /// - Output: whether the same software stack and exact manifest contents remain supported.
    /// - What: ignore project stack for nonsoftware/new product profiles; changed or unknown evidence cannot inherit older guidance.
    /// - Dependencies: owner-bound manifest fingerprint and canonical lineage.
    private func sameVerifiedPredecessorStack(prior: TaskGuidanceLineageRecord, current: TaskGuidanceOwnerReceipt.Scope,
        profile: TaskGuidanceProfile, stage: TaskGuidanceStageContext) -> Bool {
        let label: String?
        switch profile {
        case .conversation, .brainstorm, .research, .deepResearch: label = nil
        default: label = stage.scope == .newProduct ? nil : current.verifiedStackLabel
        }
        guard prior.plan.verifiedStack.map({ Data($0.utf8) }) == label.map({ Data($0.utf8) })
        else { return false }
        let digest = label == nil ? nil : current.stackEvidence?.manifestIdentitySHA256
        return prior.stackEvidenceSHA256 == digest && (label == nil || digest != nil)
    }

    /// - Input: independently reobserved predecessor and literal newly authored stage command.
    /// - Output: same previous stage for bare continuation, otherwise only its explicitly requested next stage.
    /// - What: no model-authored completion, change of mode or guessed stack makes a new stage.
    /// - Dependencies: verified local lineage and narrow explicit stage policy.
    private func proposedStage(prior: TaskGuidanceLineageRecord, mode: AgentMode, profile: TaskGuidanceProfile,
        explicitTransition: TaskGuidanceExplicitStageTransition?) -> TaskGuidanceStageContext? {
        guard let explicitTransition else { return prior.plan.stageContext }
        return explicitTransition.destination(from: prior.plan.stageContext, mode: mode, priorProfile: profile)
    }
}
