import Foundation
import CryptoKit

/// Local, non-authoritative lineage of an already completed guided ordinary
/// request. No transcript, provider credential, new human prompt or action
/// grant is stored. Future readers must reobserve the exact current ledger.
package struct TaskGuidanceLineagePlanEvidence: Codable, Hashable, Sendable {
    package struct Block: Codable, Hashable, Sendable {
        package let versionedID: String
        package let sha256: String
    }

    package enum SoftwareScope: String, Codable, Hashable, Sendable {
        case none, existingChange, newProduct

        /// - Input: original admitted stage scope. Output: stable persisted tag.
        /// - What: encode applicability, never a new product decision.
        /// - Dependencies: TaskGuidanceStageContext.
        init(_ scope: TaskGuidanceStageContext.SoftwareScope) {
            switch scope {
            case .none: self = .none
            case .existingChange: self = .existingChange
            case .newProduct: self = .newProduct
            }
        }

        var context: TaskGuidanceStageContext.SoftwareScope {
            switch self {
            case .none: .none
            case .existingChange: .existingChange
            case .newProduct: .newProduct
            }
        }
    }

    package enum Stage: String, Codable, Hashable, Sendable, CaseIterable {
        case unspecified, requirements, technicalSpecification, architectureEvidence
        case stackDecision, moduleArchitecture, saasBoundaries, dataContract
        case capacityOperations, interfaceLocalization, atomicDecomposition
        case implementAtom, verifyAtom, integrateAtoms

        /// - Input: actual admitted stage. Output: matching stable tag.
        /// - What: only existing stage vocabulary is persisted.
        /// - Dependencies: TaskGuidanceStageContext.Stage.
        init?(_ stage: TaskGuidanceStageContext.Stage) {
            guard let matched = Self.allCases.first(where: { $0.context == stage }) else { return nil }
            self = matched
        }

        var context: TaskGuidanceStageContext.Stage {
            switch self {
            case .unspecified: .unspecified
            case .requirements: .requirements
            case .technicalSpecification: .technicalSpecification
            case .architectureEvidence: .architectureEvidence
            case .stackDecision: .stackDecision
            case .moduleArchitecture: .moduleArchitecture
            case .saasBoundaries: .saasBoundaries
            case .dataContract: .dataContract
            case .capacityOperations: .capacityOperations
            case .interfaceLocalization: .interfaceLocalization
            case .atomicDecomposition: .atomicDecomposition
            case .implementAtom: .implementAtom
            case .verifyAtom: .verifyAtom
            case .integrateAtoms: .integrateAtoms
            }
        }
    }

    package struct Previous: Codable, Hashable, Sendable {
        package let rootTaskID: UUID
        package let previousTaskID: UUID
        package let profileRaw: String
        package let recordSHA256: String
        package let rootRecordSHA256: String
        package var stageTransition: TaskGuidanceExplicitStageTransition? = nil
    }

    package let previous: Previous?
    package var rootTaskID: UUID { previous?.rootTaskID ?? taskID }
    package let taskID: UUID
    private let originalSceneID: UUID
    private let originalSceneVisit: UUID
    private let originalFeedVisit: UUID
    private let originalDatabaseVisit: UUID
    package let originalSessionID: Data
    package let originalProjectRoot: Data?
    package let verifiedStack: String?
    package let policyVersion: String
    package let selectorSHA256: String
    package let thaiMatcherSHA256: String
    package let profileRaw: String
    package let modeRaw: String
    package let softwareScope: SoftwareScope
    package let stage: Stage
    package let saasInScope: Bool
    package let stackChangeInScope: Bool
    package let workloadInScope: Bool
    package let interfaceInScope: Bool
    package let dependenciesVerified: Bool
    package let originalPromptSHA256: String
    package let canonicalGuidanceSHA256: String
    package let selectedCardIDs: [String]
    package let orderedBlocks: [Block]

    /// - Input: the already bound canonical guidance plan.
    /// - Output: only versioned digests and typed stage evidence, or nil.
    /// - What: keep prior advice auditable without copying its body.
    /// - Dependencies: TaskGuidanceCardPlan current version and exact block receipts.
    package init?(plan: TaskGuidanceCardPlan.Plan, continuing prior: TaskGuidanceLineageRecord? = nil) {
        if let prior {
            guard let digest = prior.identitySHA256, prior.plan.current, prior.plan.rootTaskID != plan.receipt.taskOwner.taskID,
                  prior.plan.profileRaw == plan.receipt.recommendation.recommendedProfile.rawValue,
                  prior.plan.modeRaw == plan.receipt.mode.rawValue,
                  prior.plan.verifiedStack.map({ Data($0.utf8) }) == (plan.receipt.recommendation.catalogHint?.verifiedStack).map({ Data($0.utf8) }),
                  Self.permitsStageLink(from: prior.plan, to: plan.receipt.stageContext,
                                       transition: plan.receipt.explicitStageTransition)
            else { return nil }
            self.init(plan: plan, previous: .init(rootTaskID: prior.plan.rootTaskID, previousTaskID: prior.plan.taskID,
                profileRaw: prior.plan.profileRaw, recordSHA256: digest,
                rootRecordSHA256: prior.plan.previous?.rootRecordSHA256 ?? digest,
                stageTransition: plan.receipt.explicitStageTransition))
        } else {
            self.init(plan: plan, previous: nil)
        }
    }

    /// - Input: a canonical plan with an optional already observed predecessor link.
    /// - Output: stable historical evidence, without a live task owner or execution grant.
    /// - What: distinguish an initial selection from an inherited exact bare continuation.
    /// - Dependencies: immutable card receipt and same-profile lineage.
    private init?(plan: TaskGuidanceCardPlan.Plan, previous: Previous?) {
        let receipt = plan.receipt
        let inherited = receipt.recommendation.source == .continuationReceipt
        let approved = receipt.explicitStageTransition != nil && receipt.recommendation.source == .explicitChoice
        guard (inherited || approved) == (previous != nil),
              receipt.explicitStageTransition == previous?.stageTransition else { return nil }
        self.previous = previous
        guard plan.blocks.map({ $0.receipt }) == receipt.orderedBlocks,
              plan.blocks.first?.receipt == TaskGuidanceCardPlan.invariantBlock.receipt
        else { return nil }
        taskID = receipt.taskOwner.taskID
        originalSceneID = receipt.taskOwner.sceneID
        originalSceneVisit = receipt.taskOwner.sceneVisit
        originalFeedVisit = receipt.taskOwner.feedVisit
        originalDatabaseVisit = receipt.taskOwner.databaseVisit
        originalSessionID = receipt.taskOwner.sessionID
        originalProjectRoot = receipt.taskOwner.projectRoot
        verifiedStack = receipt.recommendation.catalogHint?.verifiedStack
        policyVersion = receipt.policyVersion
        selectorSHA256 = receipt.selectorSourceSHA256
        thaiMatcherSHA256 = receipt.thaiMatcherSourceSHA256
        profileRaw = receipt.recommendation.recommendedProfile.rawValue
        modeRaw = receipt.mode.rawValue
        let context = receipt.stageContext
        softwareScope = .init(context.scope)
        guard let stageTag = Stage(context.stage) else { return nil }
        stage = stageTag
        saasInScope = context.saasInScope
        stackChangeInScope = context.stackChangeInScope
        workloadInScope = context.workloadInScope
        interfaceInScope = context.interfaceInScope
        dependenciesVerified = context.dependenciesVerified
        originalPromptSHA256 = receipt.currentRequestSHA256
        canonicalGuidanceSHA256 = Self.digest(plan.renderedText)
        selectedCardIDs = receipt.selectedCards.map { $0.rawValue }
        orderedBlocks = receipt.orderedBlocks.map { .init(versionedID: $0.versionedID, sha256: $0.textSHA256) }
        guard current else { return nil }
    }

    package var stageContext: TaskGuidanceStageContext {
        .init(scope: softwareScope.context, stage: stage.context, saasInScope: saasInScope,
              stackChangeInScope: stackChangeInScope, workloadInScope: workloadInScope,
              interfaceInScope: interfaceInScope, dependenciesVerified: dependenciesVerified)
    }

    /// - Input: the actual persisted original human text, not a new request.
    /// - Output: true only for a freshly derived matching initial profile/card/phase receipt.
    /// - What: historical owner fields reconstruct only the original advisory plan; they do not authorize a new live scene.
    /// - Dependencies: exact original prompt and canonical versioned task guidance.
    package func matchesOriginalRequest(_ prompt: String) -> Bool {
        guard current, let mode = AgentMode(rawValue: modeRaw), Self.digest(prompt) == originalPromptSHA256 else { return false }
        let historical = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: originalSceneID,
            sceneVisit: originalSceneVisit, feedVisit: originalFeedVisit, databaseVisit: originalDatabaseVisit,
            sessionID: originalSessionID, projectRoot: originalProjectRoot, taskID: taskID)
        let continuation: TaskGuidanceProfileSelection.ContinuationReceipt? = previous.flatMap { link in
            guard link.stageTransition == nil else { return nil }
            return TaskGuidanceProfile(rawValue: link.profileRaw).map {
                TaskGuidanceProfileSelection.ContinuationReceipt(owner: historical, priorProfile: $0)
            }
        }
        let canonical = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: mode,
            taskOwner: historical, context: stageContext, verifiedStack: verifiedStack, continuation: continuation,
            approvedStageTransition: previous?.stageTransition)
        return Self(plan: canonical, previous: previous) == self
    }

    /// Unknown policy versions are not usable for a future continuation.
    package var current: Bool {
        policyVersion == TaskGuidanceCardPlan.policyVersion
            && selectorSHA256 == TaskGuidanceCardPlan.selectorSourceSHA256
            && thaiMatcherSHA256 == TaskGuidanceCardPlan.thaiMatcherSourceSHA256
            && !originalSessionID.isEmpty && originalSessionID.count <= 4096 && !originalSessionID.contains(0)
            && originalProjectRoot.map({ !$0.isEmpty && $0.count <= 4096 && !$0.contains(0) }) != false
            && TaskGuidanceProfile(rawValue: profileRaw) != nil && AgentMode(rawValue: modeRaw) != nil
            && previous.map({ $0.rootTaskID != taskID && $0.previousTaskID != taskID
                && $0.profileRaw == profileRaw && Self.validDigest($0.recordSHA256) && Self.validDigest($0.rootRecordSHA256)
                && ($0.stageTransition == nil || (stage == .technicalSpecification && softwareScope == .newProduct
                    && modeRaw == AgentMode.plan.rawValue && profileRaw == TaskGuidanceProfile.projectArchitecture.rawValue)) }) != false
            && Self.validDigest(originalPromptSHA256) && Self.validDigest(canonicalGuidanceSHA256)
            && (1...4).contains(orderedBlocks.count) && selectedCardIDs.count <= 2
            && selectedCardIDs.allSatisfy { TaskGuidanceCardID(rawValue: $0) != nil }
            && Set(selectedCardIDs).count == selectedCardIDs.count
            && orderedBlocks.first?.versionedID == TaskGuidanceProfileSelection.invariantID
            && orderedBlocks.first?.sha256 == TaskGuidanceCardPlan.invariantBlock.receipt.textSHA256
            && orderedBlocks.allSatisfy { !$0.versionedID.isEmpty && $0.versionedID.utf8.count <= 128 && Self.validDigest($0.sha256) }
            && Set(orderedBlocks.map { $0.versionedID }).count == orderedBlocks.count
    }

    /// - Input: previous exact plan, proposed destination, optional explicit transition.
    /// - Output: same stage for bare continuation, or the one authorized planning step.
    /// - What: never advance based on an assistant answer or an unverified phase change.
    /// - Dependencies: explicit stage vocabulary and original mode/profile.
    package static func permitsStageLink(from prior: Self, to stage: TaskGuidanceStageContext,
        transition: TaskGuidanceExplicitStageTransition?) -> Bool {
        guard let transition else { return prior.stageContext == stage }
        guard let mode = AgentMode(rawValue: prior.modeRaw), let profile = TaskGuidanceProfile(rawValue: prior.profileRaw)
        else { return false }
        return transition.destination(from: prior.stageContext, mode: mode, priorProfile: profile) == stage
    }

    /// - Input: exact bytes as text. Output: stable lowercase digest.
    /// - What: no normalization or duplicate transcript.
    /// - Dependencies: SHA256.
    package static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// - Input: stored digest label. Output: true for canonical SHA256.
    /// - What: reject damaged or ambiguous labels before comparison.
    /// - Dependencies: ASCII hex.
    package static func validDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

package struct TaskGuidanceLineageRecord: Codable, Hashable, Sendable {
    package static let currentVersion = 1
    package let version: Int
    package let plan: TaskGuidanceLineagePlanEvidence
    package let sessionID: Data
    package let projectID: Data
    package let directory: Data
    package let originalUserID: Data
    package let assistantID: Data
    package let userRowID: Int64
    package let assistantRowID: Int64
    package let userCreatedAt: Int64
    package let assistantCreatedAt: Int64
    package let attemptID: UUID
    package let ledgerIncarnation: UUID
    package let ledgerRevision: Int
    package let bodyRevision: Int
    package let authoredHash: Data
    package let ledgerPayloadHash: Data
    package let answerSHA256: String
    package let appliedSystemSHA256: String
    package let stackEvidenceSHA256: String?

    /// - Input: exact local ledger and pair identity supplied by Storage.
    /// - Output: validated persisted lineage value or nil.
    /// - What: leave physical-source authority with the transactional writer.
    /// - Dependencies: exact byte identifiers and plan evidence.
    package init?(plan: TaskGuidanceLineagePlanEvidence, sessionID: Data, projectID: Data, directory: Data,
                  originalUserID: Data, assistantID: Data, userRowID: Int64, assistantRowID: Int64,
                  userCreatedAt: Int64, assistantCreatedAt: Int64, attemptID: UUID, ledgerIncarnation: UUID,
                  ledgerRevision: Int, bodyRevision: Int, authoredHash: Data, ledgerPayloadHash: Data,
                  answerSHA256: String, appliedSystemSHA256: String, stackEvidenceSHA256: String? = nil) {
        version = Self.currentVersion
        self.plan = plan
        self.sessionID = sessionID
        self.projectID = projectID
        self.directory = directory
        self.originalUserID = originalUserID
        self.assistantID = assistantID
        self.userRowID = userRowID
        self.assistantRowID = assistantRowID
        self.userCreatedAt = userCreatedAt
        self.assistantCreatedAt = assistantCreatedAt
        self.attemptID = attemptID
        self.ledgerIncarnation = ledgerIncarnation
        self.ledgerRevision = ledgerRevision
        self.bodyRevision = bodyRevision
        self.authoredHash = authoredHash
        self.ledgerPayloadHash = ledgerPayloadHash
        self.answerSHA256 = answerSHA256
        self.appliedSystemSHA256 = appliedSystemSHA256
        self.stackEvidenceSHA256 = stackEvidenceSHA256
        guard current else { return nil }
    }

    package var current: Bool {
        version == Self.currentVersion && plan.current
            && [sessionID, projectID, originalUserID, assistantID].allSatisfy { Self.validIdentity($0) }
            && Self.validIdentity(directory, allowEmpty: true)
            && plan.originalSessionID == sessionID
            && plan.originalProjectRoot == (projectID == Data(ChatSession.standaloneProjectKey.utf8) ? nil : directory)
            && originalUserID == Data(plan.taskID.uuidString.utf8) && originalUserID != assistantID
            && userRowID > 0 && assistantRowID > 0 && userRowID != assistantRowID
            && userCreatedAt >= 0 && assistantCreatedAt >= userCreatedAt
            && ledgerRevision >= 0 && bodyRevision >= 0
            && authoredHash.count == 32 && ledgerPayloadHash.count == 32
            && TaskGuidanceLineagePlanEvidence.validDigest(answerSHA256)
            && TaskGuidanceLineagePlanEvidence.validDigest(appliedSystemSHA256)
            && (plan.verifiedStack == nil) == (stackEvidenceSHA256 == nil)
            && stackEvidenceSHA256.map(TaskGuidanceLineagePlanEvidence.validDigest) != false
    }

    /// - Input: this canonical local record. Output: deterministic digest of its typed persisted fields.
    /// - What: link a genuine successor to the exact preceding record without copying the earlier prompt or history.
    /// - Dependencies: sorted-key Codable encoding.
    package var identitySHA256: String? {
        guard current else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do { return SHA256.hash(data: try encoder.encode(self)).map { String(format: "%02x", $0) }.joined() }
        catch { return nil }
    }

    /// - Input: exact verified prior record; output: whether the current plan links to its same coherent task identity.
    /// - What: no phase promotion merely because the user says continue.
    /// - Dependencies: byte-exact canonical typed digest and stage/profile.
    package func isPrevious(of successor: TaskGuidanceLineagePlanEvidence) -> Bool {
        guard current, let link = successor.previous, let identity = identitySHA256 else { return false }
        return link.recordSHA256 == identity && link.rootTaskID == plan.rootTaskID && link.previousTaskID == plan.taskID
            && link.rootRecordSHA256 == (plan.previous?.rootRecordSHA256 ?? identity)
            && link.profileRaw == plan.profileRaw && successor.profileRaw == plan.profileRaw
            && successor.verifiedStack.map({ Data($0.utf8) }) == plan.verifiedStack.map({ Data($0.utf8) })
            && TaskGuidanceLineagePlanEvidence.permitsStageLink(from: plan, to: successor.stageContext,
                transition: link.stageTransition) && successor.modeRaw == plan.modeRaw
    }

    /// - Input: exact identity bytes. Output: well-formed UTF-8 identifier.
    /// - What: no normalization, NUL or unbounded identifier.
    /// - Dependencies: String UTF-8 round trip.
    private static func validIdentity(_ value: Data, allowEmpty: Bool = false) -> Bool {
        (allowEmpty || !value.isEmpty) && value.count <= 4096 && !value.contains(0)
            && String(data: value, encoding: .utf8).map({ Data($0.utf8) == value }) == true
    }

    /// - Input: exact current genuine human text.
    /// - Output: true only for same-stage continuation or the narrowly explicit next-stage request.
    /// - What: this is lexical preflight; previous completed owner/source and actual mode must still agree.
    /// - Dependencies: independent bare/explicit stage vocabularies.
    package static func isEligibleContinuationRequest(_ prompt: String) -> Bool {
        isExplicitBareContinuation(prompt) || TaskGuidanceExplicitStageTransition.recognize(prompt) != nil
    }

    /// - Input: newly authored human text, not a model-generated continuation.
    /// - Output: true only for an explicit, bare continuation command.
    /// - What: cannot infer consent from quotes, retractions or other subject text.
    /// - Dependencies: same bounded literal continuation vocabulary as the existing selector.
    package static func isExplicitBareContinuation(_ prompt: String) -> Bool {
        guard prompt.utf8.count <= 4096 else { return false }
        var bare = prompt.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        for prefix in ["please ", "пожалуйста, ", "пожалуйста "] where bare.hasPrefix(prefix) {
            bare = String(bare.dropFirst(prefix.count))
            break
        }
        while bare.last == "." || bare.last == "!" { bare.removeLast() }
        let allowed: Set<String> = ["continue", "proceed", "keep going", "продолжай", "продолжим", "дальше",
                                    "ทำต่อ", "ต่อเลย", "ช่วยทำต่อ", "กรุณาทำต่อ"]
        return allowed.contains(bare)
    }
}
