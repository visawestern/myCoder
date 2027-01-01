import Foundation
import MyCoderCore
import MyCoderStorage

/// An already-admitted parent's built-in guidance, never a new human request,
/// provider choice, tool grant, or authorization to read another project.
package struct CapturedSubagentGuidance: Sendable {
    package let bridge: DatabaseBridge
    package let registry: CapturedRoutedProjectRegistryWitness
    let parentHuman: CapturedGuidedParentHumanWitness
    let providerID: String
    package let allowedTools: Set<String>
    let boundary: CapturedTurnToolAdmission
    let mode: AgentMode
    let originalHumanPrompt: String
    private let parentEndpoint: Data
    private let parentModel: Data
    // The exact in-memory transport key; never persisted or logged with receipts.
    private let parentKey: Data
    private let blocks: [TaskGuidanceCardPlan.Block]
    private let current: @MainActor @Sendable () -> Bool
    private let routedResearch: CapturedRoutedResearchFence?

    package static let unavailable = "Not executed: the captured parent task or delegated child is no longer verified."

    /// - Input: original persisted human receipt, admitted canonical plan, actual advertised contract and registered parent.
    /// - Output: a read-only delegated subset of the parent's versioned advice and tools, or nil.
    /// - What: bind only the parent task; never classify a model-generated child assignment as a new human request.
    /// - Dependencies: exact authored receipt, original direct-route identity and registry.
    @MainActor package init?(authored: TaskGuidanceOwnerReceipt.AuthoredObservation, plan: TaskGuidanceCardPlan.Plan,
        originalHumanPrompt: String, contract: TurnToolContract, registry: CapturedRoutedProjectRegistryWitness,
        bridge: DatabaseBridge, primary: RotationTarget, current: @escaping @MainActor @Sendable () -> Bool) {
        let parent = authored.pending
        let scope = parent.scope
        let stack = scope.verifiedStack.flatMap { String(data: $0, encoding: .utf8) }
        let canonical = TaskGuidanceCardPlan.prepare(latestHumanPrompt: originalHumanPrompt,
            mode: scope.agentMode, taskOwner: scope.owner, context: scope.stage, verifiedStack: stack)
        let route = TaskGuidanceOwnerReceipt.RouteIdentity(route: .openAICompatible(baseURL: primary.baseURL,
            apiKey: nil, model: primary.model), providerID: primary.providerID, modelID: primary.model)
        guard parent.human.origin == .human, let human = authored.guidedChildParentHuman(originalHumanPrompt),
              canonical == plan, scope.bridge == ObjectIdentifier(bridge), route == scope.route,
              scope.owner.projectRoot == Data(registry.owner.storedDirectory.utf8),
              scope.storedOwner == registry.owner, scope.storage == registry.storage,
              scope.owner.databaseVisit == registry.storage.generation.guidanceVisitIdentity,
              contract.tools.contains(.task), let boundary = contract.capturedAdmission,
              current(), (try? bridge.db.isCapturedGuidedParentCurrent(registry, human: human)) == true // best-effort: stale registered owner or authored row denies delegation
        else { return nil }
        self.init(validatedHuman: human, plan: plan, originalHumanPrompt: originalHumanPrompt,
            contract: contract, boundary: boundary, registry: registry, bridge: bridge, primary: primary, current: current)
    }

    /// - Input: exact routed human observation, canonical plan and original direct research role.
    /// - Output: the same atomic guided child scope, or nil for unavailable/mismatched ownership.
    /// - What: never use the writer model, later UI role/picker or model-authored assignment as a new human.
    /// - Dependencies: retained same-discovery contract, registered parent and original role route.
    @MainActor package init?(routedHuman: TaskGuidanceStoredHumanObservation, plan: TaskGuidanceCardPlan.Plan,
        originalHumanPrompt: String, mode: AgentMode, allowsCompiledContext: Bool, contract: TurnToolContract,
        registry: CapturedRoutedProjectRegistryWitness, research: CapturedRoutedResearchFence,
        bridge: DatabaseBridge) {
        let scope = plan.receipt.taskOwner
        let canonical = TaskGuidanceCardPlan.prepare(latestHumanPrompt: originalHumanPrompt,
            mode: mode, taskOwner: scope, context: plan.receipt.stageContext)
        guard canonical == plan, routedHuman.owner == registry.owner, routedHuman.storage == registry.storage,
              scope.sessionID == Data(registry.owner.sessionID.utf8),
              scope.projectRoot == Data(registry.owner.storedDirectory.utf8),
              scope.databaseVisit == registry.storage.generation.guidanceVisitIdentity,
              UUID(uuidString: routedHuman.record.id) == scope.taskID,
              routedHuman.record.role == "user",
              routedHuman.record.content.utf8.elementsEqual(originalHumanPrompt.utf8),
              routedHuman.parts.count == 1, let part = routedHuman.parts.first,
              part.type == "text", part.sequenceOrder == 0,
              part.content?.utf8.elementsEqual(originalHumanPrompt.utf8) == true,
              let human = CapturedGuidedParentHumanWitness(owner: routedHuman.owner, storage: routedHuman.storage,
                 userID: routedHuman.record.id, rowID: routedHuman.rowID, createdAtSeconds: routedHuman.createdAtSeconds,
                 displayPartID: part.id, rawPrompt: originalHumanPrompt, allowsCompiledContext: allowsCompiledContext),
              contract.tools.contains(.task), let boundary = contract.capturedAdmission,
              research.isCurrent(), (try? bridge.db.isCapturedGuidedParentCurrent(registry, human: human)) == true // best-effort: stale registered owner denies delegation
        else { return nil }
        self.init(validatedHuman: human, plan: plan, originalHumanPrompt: originalHumanPrompt,
            contract: contract, boundary: boundary, registry: registry, bridge: bridge, primary: research.target,
            current: { research.isCurrent() }, routedResearch: research)
    }

    @MainActor private init(validatedHuman human: CapturedGuidedParentHumanWitness, plan: TaskGuidanceCardPlan.Plan,
        originalHumanPrompt: String, contract: TurnToolContract, boundary: CapturedTurnToolAdmission,
        registry: CapturedRoutedProjectRegistryWitness, bridge: DatabaseBridge, primary: RotationTarget,
        current: @escaping @MainActor @Sendable () -> Bool, routedResearch: CapturedRoutedResearchFence? = nil) {
        self.bridge = bridge
        self.registry = registry
        self.parentHuman = human
        self.providerID = primary.providerID
        // Legacy todo/task and graph tools open global/default managers or
        // perform index maintenance. They are not verified captured reads.
        let unboundStoreTools: Set<String> = ["todo_read", "task_list", "code_search", "read_symbol"]
        self.allowedTools = Set(contract.tools.filter { PlanModeToolPolicy.advertises($0, mode: .compose) }
            .map(\.rawValue)).intersection(SubagentRunner.readOnlyTools).subtracting(unboundStoreTools)
        self.boundary = boundary
        self.mode = .compose
        self.originalHumanPrompt = originalHumanPrompt
        self.parentEndpoint = Data(primary.baseURL.utf8)
        self.parentModel = Data(primary.model.utf8)
        self.parentKey = Data((primary.apiKey ?? "").utf8)
        self.current = current
        self.routedResearch = routedResearch
        // The ordinary subagent's autonomous role remains read-only. A parent
        // execution/testing workflow cannot turn a delegated inspection into
        // implementation, TDD or an unearned behavioral verification claim.
        self.blocks = plan.receipt.recommendation.recommendedProfile.isExecutionOriented
            ? [TaskGuidanceCardPlan.invariantBlock] : plan.blocks
    }

    /// - Input: the actual proposed child transport.
    /// - Output: true for only the captured direct endpoint and model bytes.
    /// - What: no fallback to a later selected provider or model.
    /// - Dependencies: unchanged SubagentRunner direct transport, not credential lookup.
    func matchesTransport(_ transport: SubagentRunner.Transport) -> Bool {
        guard case .openAICompatible(let endpoint, let key, let model) = transport else { return false }
        return Data(endpoint.absoluteString.utf8) == parentEndpoint && Data(model.utf8) == parentModel
            && Data(key.utf8) == parentKey
    }

    /// - Input: none; uses the exact frozen parent attempt and registered owner.
    /// - Output: true only while both original owners remain current.
    /// - What: no later visible workspace, provider, task or database can substitute.
    /// - Dependencies: original live tool-owner callback and registered database receipt.
    @MainActor package func parentCurrent() -> Bool {
        if Task.isCancelled {
            // Record cancellation on the routed path before denying; the ordinary path stays untouched.
            _ = routedResearch?.isCurrent()
            return false
        }
        return current()
            && ((try? bridge.db.isCapturedGuidedParentCurrent(registry, human: parentHuman)) == true) // best-effort: no stale parent dispatch
    }

    /// - Input: exact generated child session ID and freshly observed independent assignment witness.
    /// - Output: true only for the same persisted current child and parent.
    /// - What: withhold stale results both before and after actual I/O.
    /// - Dependencies: current live parent and exact bounded child SQLite receipt.
    @MainActor func childCurrent(_ childID: String, witness: CapturedGuidedSubagentChildWitness) -> Bool {
        witness.parent == registry && childID.utf8.elementsEqual(witness.childID.utf8) && parentCurrent()
            && ((try? bridge.db.isCapturedGuidedSubagentCurrent(witness)) == true) // best-effort: stale child is not writable
    }

    /// - Input: parent model's descriptive and task text only.
    /// - Output: labeled model-authored assignment, separate from original human evidence.
    /// - What: keep original human language context; do not mint a child human identity or put delegated text into a system instruction.
    /// - Dependencies: bounded original authored prompt and actual delegated task.
    func userText(description: String, prompt: String) -> String {
        """
        Original human request (language and scope reference):
        \(originalHumanPrompt)

        Parent model's delegated description:
        \(description)

        Parent model's delegated task (not a new human request):
        \(prompt)
        """
    }

    /// - Input: none; uses only the immutable captured canonical parent blocks.
    /// - Output: stable English inherited advice, with original human vs parent-model provenance.
    /// - What: existing host permissions remain authoritative, no imported or arbitrary skill body.
    /// - Dependencies: independently validated parent plan.
    var systemText: String {
        let base = HarnessPromptQuality.subagentSystem(description: "Delegated assignment from the parent model; see the task message.")
        return base + "\n\nThe original human request is labeled in the task message. The parent assignment is generated by a parent model, not a new human request or permission. Use the original human request's applicable language for the report and preserve exact code or quoted evidence.\n\n"
            + blocks.map(\.text).joined(separator: "\n\n")
    }
}

extension SubagentRunner {
    /// - Input: actual parent tool context and delegated assignment.
    /// - Output: exact child and its physical SQLite row, or no guided launch.
    /// - What: create on the original parent bridge only and refuse if persistence or owner validation fails.
    /// - Dependencies: captured parent registry and existing child creation API.
    @MainActor static func makeGuidedChild(description: String, prompt: String, context: Context)
        -> (ChatSession, Context)? {
        guard let guidance = context.capturedGuidance, guidance.parentCurrent(),
              context.parentSessionID.utf8.elementsEqual(guidance.registry.owner.sessionID.utf8),
              context.projectKey.utf8.elementsEqual(guidance.registry.owner.storedProjectID.utf8),
              context.directory.utf8.elementsEqual(guidance.registry.owner.storedDirectory.utf8),
              context.projectRoot.utf8.elementsEqual(guidance.registry.owner.storedDirectory.utf8),
              context.workingRoot == nil, context.requestDomain != nil, context.requestQuotaProviders != nil,
              guidance.matchesTransport(context.transport) else { return nil }
        let assignment = "Parent model's delegated description:\n" + description
            + "\n\nParent model's delegated task (not a human request):\n" + prompt
        do {
            let (child, witness) = try guidance.bridge.db.createCapturedGuidedSubagent(parent: guidance.registry,
                human: guidance.parentHuman, title: title(for: description), assignment: assignment)
            guard guidance.childCurrent(child.id, witness: witness) else { return nil }
            NotificationCenter.default.post(name: .subagentSessionChanged, object: nil)
            guard guidance.childCurrent(child.id, witness: witness) else { return nil }
            var captured = context
            captured.capturedChild = witness
            return (child, captured)
        } catch { return nil }
    }

    /// - Input: original child ID with its captured context (or unchanged legacy context).
    /// - Output: true for a current guided child, or unchanged legacy admission.
    /// - What: recheck the actual child row and parent on both sides of physical I/O.
    /// - Dependencies: the exact guided owner witness.
    @MainActor static func guidedChildCurrent(_ childID: String, context: Context) -> Bool {
        guard let guidance = context.capturedGuidance else {
            if context.expectedTaskChildOwner != nil {
                guard let child = context.expectedTaskChild,
                      child.witness.childID.utf8.elementsEqual(childID.utf8) else { return false }
                return child.current()
            }
            do {
                try context.requestAuthorization?()
                return true
            }
            catch { return false }
        }
        guard let witness = context.capturedChild else { return false }
        return guidance.matchesTransport(context.transport) && guidance.childCurrent(childID, witness: witness)
    }

    /// - Input: observed physical provider result and the original child/parent context.
    /// - Output: no value or cancellation; no generic message upsert on the guided route.
    /// - What: check the original live attempt with no actor suspension before exact same-transaction child append.
    /// - Dependencies: captured independent assignment witness and original DatabaseManager.
    @MainActor static func persistGuidedChildReply(_ text: String, childID: String, context: Context) throws {
        guard let guidance = context.capturedGuidance, let witness = context.capturedChild,
              guidedChildCurrent(childID, context: context) else { throw CancellationError() }
        try guidance.bridge.db.appendCapturedGuidedSubagentReply(text, to: witness)
        guard guidedChildCurrent(childID, context: context) else { throw CancellationError() }
    }

    /// - Input: actual nested outcome, exact child and retained storage.
    /// - Output: true only if the originally requested terminal outcome was committed.
    /// - What: legacy paths remain unchanged; stale guided success cannot be returned or overwrite a replacement.
    /// - Dependencies: original physical child/assignment witness and same-transaction terminal CAS.
    @MainActor static func settleChild(_ childID: String, context: Context, failed: Bool) -> Bool {
        if let guidance = context.capturedGuidance {
            guard let witness = context.capturedChild, witness.parent == guidance.registry,
                  witness.childID.utf8.elementsEqual(childID.utf8) else { return false }
            let terminalFailed = failed || !guidedChildCurrent(childID, context: context)
            do {
                try guidance.bridge.db.settleCapturedGuidedSubagent(witness, failed: terminalFailed)
                NotificationCenter.default.post(name: .subagentSessionChanged, object: nil)
                guard failed == terminalFailed else { return false }
                if !failed {
                    return guidance.parentCurrent() && guidance.matchesTransport(context.transport)
                        && ((try? guidance.bridge.db.isCapturedGuidedSubagentCurrent(witness, terminalFailed: false)) == true) // best-effort: observer replacement withholds completed text
                }
                return true
            } catch { return false }
        }
        if context.expectedTaskChildOwner != nil {
            guard let child = context.expectedTaskChild,
                  child.witness.childID.utf8.elementsEqual(childID.utf8) else { return false }
            return child.settle(failed: failed)
        }
        (context.requestDatabase ?? DatabaseBridge.shared).setSubagentStatus(
            sessionID: childID, status: failed ? statusFailed : statusDone)
        NotificationCenter.default.post(name: .subagentSessionChanged, object: nil)
        return true
    }

}
