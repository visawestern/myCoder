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
    }

    /// - Input: actual pre-suspension host scope and unchanged plain human text.
    /// - Output: pending capture with preassigned user row ID, or none.
    /// - What: only this initial direct composer; no unverified stage or stack.
    /// - Dependencies: TaskGuidanceOwnerReceipt and actual storage generation.
    package static func capture(scope: TaskGuidanceOwnerReceipt.Scope, prompt: String) -> Self? {
        guard scope.route.kind == .direct,
              scope.owner.databaseVisit == scope.storage.generation.guidanceVisitIdentity,
              scope.stage == TaskGuidanceStageContext(), scope.verifiedStack == nil,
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
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: current.agentMode,
            taskOwner: current.owner, context: current.stage)
        return .init(authored: authored, plan: plan)
    }
}
