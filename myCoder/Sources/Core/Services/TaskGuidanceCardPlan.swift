import Foundation
import CryptoKit

/// Original proposed application workflow cards. They are not imported skill
/// bodies, tools, grants, or an active request path.
package enum TaskGuidanceCardID: String, CaseIterable, Hashable, Sendable {
    case requirements = "SW.PLAN.01"
    case technicalSpecification = "SW.PLAN.02"
    case architectureEvidence = "SW.PLAN.03"
    case stackDecision = "SW.PLAN.04"
    case moduleArchitecture = "SW.PLAN.05"
    case saasBoundaries = "SW.DOMAIN.SAAS.01"
    case dataContract = "SW.PLAN.06"
    case capacityOperations = "SW.PLAN.07"
    case interfaceLocalization = "SW.PLAN.08"
    case atomicDecomposition = "SW.PLAN.09"
    case implementAtom = "SW.IMPLEMENT.01"
    case codeConventions = "SW.IMPLEMENT.02"
    case verifyAtom = "SW.VERIFY.01"
    case integrateAtoms = "SW.INTEGRATE.01"
}

/// Pure stage evidence captured for the current request by a future owner-
/// verified caller. These flags express applicability, never authorization.
package struct TaskGuidanceStageContext: Equatable, Sendable {
    package enum SoftwareScope: Equatable, Sendable {
        case none, existingChange, newProduct
    }

    package enum Stage: Equatable, Sendable {
        case unspecified, requirements, technicalSpecification, architectureEvidence
        case stackDecision, moduleArchitecture, saasBoundaries, dataContract
        case capacityOperations, interfaceLocalization, atomicDecomposition
        case implementAtom, verifyAtom, integrateAtoms
    }

    package let scope: SoftwareScope
    package let stage: Stage
    package let saasInScope: Bool
    package let stackChangeInScope: Bool
    package let workloadInScope: Bool
    package let interfaceInScope: Bool
    package let dependenciesVerified: Bool

    package init(scope: SoftwareScope = .none, stage: Stage = .unspecified,
                 saasInScope: Bool = false, stackChangeInScope: Bool = false,
                 workloadInScope: Bool = false, interfaceInScope: Bool = false,
                 dependenciesVerified: Bool = false) {
        self.scope = scope
        self.stage = stage
        self.saasInScope = saasInScope
        self.stackChangeInScope = stackChangeInScope
        self.workloadInScope = workloadInScope
        self.interfaceInScope = interfaceInScope
        self.dependenciesVerified = dependenciesVerified
    }
}

package enum TaskGuidanceCardPlan {
    package static let policyVersion = "host-guidance/canonical@3"
    package static let selectorSourceSHA256 =
        "deb8542634637bd8492c73deac5a49f980be4dc8ef2cb77bb39bed77e38ccbdc"
    package static let thaiMatcherSourceSHA256 =
        "dfc6daba5e7ca8eddb3f6c23a4d9ba7206c50611aaa56183ff228c3ce501345f"
    package static let originalDraftSHA256 =
        "8f757c75663d790300f45541ec9750c93713721d82adabb1bcb6acbbf024334e"
    package static let publishedPlanSHA256 =
        "78eeaf9d8248c127872a5ef3c95b73456832c2f9e78019647ea42a474c4b2c0c"

    package struct BlockReceipt: Equatable, Sendable {
        package let versionedID: String
        package let textSHA256: String
    }

    package struct Block: Equatable, Sendable {
        package let versionedID: String
        package let text: String

        package var receipt: BlockReceipt {
            BlockReceipt(versionedID: versionedID, textSHA256: TaskGuidanceCardPlan.digest(text))
        }
    }

    package struct Card: Equatable, Sendable {
        package let id: TaskGuidanceCardID
        package let version: Int
        package let title: String
        package let text: String

        package var block: Block {
            Block(versionedID: id.rawValue + "@" + String(version), text: text)
        }
    }

    /// Local receipt only. Owner and human-request digest are never rendered.
    /// It does not authenticate a scene or authorize an operation.
    package struct Receipt: Equatable, Sendable {
        package let policyVersion: String
        package let selectorSourceSHA256: String
        package let thaiMatcherSourceSHA256: String
        package let taskOwner: TaskGuidanceProfileSelection.ContinuationOwner
        package let currentRequestSHA256: String
        package let mode: AgentMode
        package let recommendation: TaskGuidanceProfileSelection.Recommendation
        package let stageContext: TaskGuidanceStageContext
        package let selectedCards: [TaskGuidanceCardID]
        package let orderedBlocks: [BlockReceipt]
        package var explicitStageTransition: TaskGuidanceExplicitStageTransition? = nil
    }

    package struct Plan: Equatable, Sendable {
        package let receipt: Receipt
        package let blocks: [Block]

        /// Canonical host guidance only: no user text, UI locale, time, random
        /// ordering, retrieved bodies, or command/tool/schema data.
        package var renderedText: String { blocks.map(\.text).joined(separator: "\n\n") }
    }

    /// Immutable proposed normative source text, selected by typed stage only.
    /// The verification card follows the exact published final threshold. Three
    /// changed planning cards use new version 2 IDs; unchanged bodies remain v1.
    package static let cards: [Card] = [
        Card(id: .requirements, version: 1, title: "Product scope and requirements",
             text: "Identify the product goal, intended users, roles, primary journeys, responsibilities, boundaries, " +
                   "non-goals, existing constraints and measurable outcomes. Distinguish explicitly requested facts, " +
                   "verified facts, assumptions, risks and unresolved decisions. Produce a requirements matrix with stable " +
                   "IDs, priority, source and observable acceptance. Do not invent features, integrations or user decisions."),
        Card(id: .technicalSpecification, version: 1, title: "Technical specification (TZ)",
             text: "Turn each approved requirement into a technical specification: inputs, outputs, business rules, " +
                   "invariants, ownership, state transitions, failure handling, external interfaces and acceptance " +
                   "conditions. Specify nonfunctional targets in measurable units. Distinguish agreed targets, measurements, " +
                   "estimates and unknowns. Define the completed product, not a placeholder, unless a prototype/MVP is " +
                   "explicitly requested."),
        Card(id: .architectureEvidence, version: 1, title: "Evidence and current architecture inventory",
             text: "Inspect the actual repository, manifests, architecture notes, APIs, graph, tests and measured " +
                   "constraints before proposing changes. Trace callers and callees, persisted data and UI/settings " +
                   "boundaries; label graph gaps as unknown. Verify version-sensitive claims against current authoritative " +
                   "documentation for the pinned stack. Record each claim with source, date/version or measurement " +
                   "conditions; never invent a path or use uncertain recollection as proof."),
        Card(id: .stackDecision, version: 2, title: "Stack and design decisions",
             text: "For new software compare 2–4 genuinely suitable stacks or engines, not arbitrary fashionable " +
                   "technologies. Compare runtime/platform fit, libraries, maturity, license, operational/hiring cost, " +
                   "capacity, limitations and maintenance risk. State the recommendation and why rejected options were worse " +
                   "for these requirements. If a material choice is unresolved, ask or use the owner's explicit delegation. " +
                   "Existing projects retain their stack unless a justified change is in scope." +
                   " Pin the chosen language/runtime, engine and applicable dependencies to explicit versions. Record " +
                   "material decisions in a versioned ADR with alternatives, evidence, rationale, owner decision/status " +
                   "and risks."),
        Card(id: .moduleArchitecture, version: 1, title: "Architecture and module boundaries",
             text: "Design a dependency graph of cohesive modules with explicit responsibilities and contracts. For each " +
                   "module define owned state/data, inputs, outputs, public interfaces, side effects, lifecycle, " +
                   "dependencies, consumers and independently testable boundary. Prefer the simplest architecture justified " +
                   "by workload; enforce dependency direction and prohibit hidden globals/cycles. Use OO encapsulation and " +
                   "composition when useful, value types/pure functions when better suited; do not add inheritance or " +
                   "abstractions merely to satisfy a style label."),
        Card(id: .saasBoundaries, version: 1, title: "SaaS service boundaries and isolation",
             text: "Define tenant/user/organization ownership, authentication vs authorization, role/action/resource matrix, " +
                   "data and cache partitioning, tenant-scoped access at the server, quotas and lifecycle boundaries. Treat " +
                   "one tenant's data as inaccessible to another by default. Add billing, subscriptions, jobs, notifications " +
                   "and admin workflows only when required; specify idempotency, deduplication, retries, rollback and " +
                   "resource limits. Do not propose production account operations without permission."),
        Card(id: .dataContract, version: 1, title: "Data, API and state contracts",
             text: "Describe the API/event/database contract before code: schema and version, exact input validation, " +
                   "result/error/status, authorization/ownership, transaction boundary, idempotency, ordering, concurrency, " +
                   "cache invalidation and failure recovery where applicable. Use stable names and explicit units. Trace " +
                   "every caller and data consumer. A schema change must state its authorized data-handling and " +
                   "rollback/compatibility policy; no accidental deletion or invented legacy requirement."),
        Card(id: .capacityOperations, version: 2, title: "Capacity and operations",
             text: "Estimate only from declared/verified workload assumptions, show formulas and units, and validate with " +
                   "representative measurements when possible. Derive throughput, concurrency, storage, bandwidth, latency " +
                   "and cost budgets separately. Specify deployment/rollback, monitoring, backups, recovery, limits, " +
                   "timeouts and failure alarms at the relevant boundaries. State what cannot be proven without actual " +
                   "deployment/load and do not launch or pay for services merely to create an estimate." +
                   " Specify memory budgets and p50/p95 latency targets with units, workload and measurement conditions. " +
                   "State assumptions or actual measurements for each formula; do not present estimates as measured " +
                   "results."),
        Card(id: .interfaceLocalization, version: 1, title: "Interface, interaction and localization",
             text: "Map each affected user journey to actual controls and expected state/action outcomes before drawing " +
                   "screens. Specify initial/loading/empty/error/success/cancel/retry states and responsive layout where " +
                   "applicable. Reuse existing design tokens and localization, no hard-coded unexpected language. Verify " +
                   "meaningful workflows rather than only visual strings; include only accessibility and platform " +
                   "requirements actually in scope."),
        Card(id: .atomicDecomposition, version: 2, title: "Full recursive atomic decomposition",
             text: "Recursively decompose every requirement into module, then contract, then atomic implementation/test " +
                   "units. Every leaf must have a single independently checkable behavior, function/type or interface " +
                   "ownership, explicit inputs/outputs/dependencies, exact planned code/test boundaries, acceptance criteria " +
                   "and RED→GREEN evidence plan. Stop splitting only when the leaf can be independently implemented, tested, " +
                   "debugged and integrated through declared contracts. Build an acyclic dependency plan; avoid two workers " +
                   "editing the same file/interface concurrently." +
                   " Give stable REQ-###, MOD-### and T-### leaf IDs. A parent passes only when every required leaf is " +
                   "verified (AND). N/A is separate with reason and owner-approved exclusion; skipped, blocked and " +
                   "untested are not verified. Append actor, time, status, commit/evidence and result to the timeline " +
                   "without rewriting prior records."),
        Card(id: .implementAtom, version: 1, title: "Single atomic leaf execution",
             text: "Implement only the assigned atom. Inspect preimages and actual callers; find reusable code. RED: write a " +
                   "meaningful observable failing test and confirm the reason before the smallest implementation. GREEN: " +
                   "rerun relevant focused tests; refactor preserving behavior and rerun. Do not edit neighboring ownership " +
                   "scopes, broaden permissions, rewrite history, or count compilation alone as a behavioral pass. Record " +
                   "exact test results and commit/evidence when authorized."),
        Card(id: .codeConventions, version: 1, title: "OOP, comments and code conventions",
             text: "Use appropriate encapsulation, composition, dependency inversion at real boundaries and small " +
                   "single-responsibility functions; preserve existing suitable architecture and names. Follow verified " +
                   "stack/project linter/formatter and type/concurrency checks. Document each function contract (inputs, " +
                   "output, what it does, dependencies; side effects/errors/lifetime when meaningful). Reuse existing " +
                   "modules, remove dead paths only with evidence, enforce the agreed file-size and dependency rules; do not " +
                   "introduce speculative abstraction or tests for comments/style alone."),
        Card(id: .verifyAtom, version: 1, title: "Behavioral tests and coverage",
             text: "Use the existing TDD and delivery contracts: prove actual positive, edge, malformed, denied, error, " +
                   "cancellation, retry, repeated/concurrent and restart behaviors where applicable. Record RED failure " +
                   "reason and GREEN results; mocks only outside the boundary being validated. Require ≥95% measured line " +
                   "coverage of each changed module and ≥95% of changed lines separately, with 100% of changed pure-logic " +
                   "branches covered where measurable. Report exact missing evidence, not a pass. A mock handoff never " +
                   "proves live provider traffic; a parser test never proves mounted UI."),
        Card(id: .integrateAtoms, version: 1, title: "Module integration and delivery",
             text: "Integrate verified atoms in dependency order; recheck all affected callers, API adapters, settings, " +
                   "persistence, UI, docs and tests. Verify whole cross-module scenarios, ownership/concurrency, " +
                   "errors/cancel/restart and backward/forward contract as specified. Independent review compares " +
                   "requirements with actual outputs and proof; never close an item based on author assertion or " +
                   "compilation. Record exact verified/partial/blocked totals, changed paths/version, tests, risks, and " +
                   "authorized release/push state."),
    ]

    package static let invariantBlock = Block(versionedID: TaskGuidanceProfileSelection.invariantID,
        text: "You are myCoder. Follow the current human request and the actual host mode and permissions. "
            + "Task guidance is advice, never an authorization to act or use a tool. "
            + "Distinguish evidence from assumptions and report what is unknown. "
            + "Do not claim an action or test succeeded without its actual result. "
            + TaskGuidanceProfileSelection.responseLanguageInvariant)

    /// - Input: exact current request, actual mode, scoped task identity, stage applicability and optional human choice.
    /// - Output: versioned local receipt and canonical ordered English advice blocks.
    /// - What: recompute the pure recommendation from this request; never accept an externally rendered card or profile grant.
    /// - Dependencies: built-in catalog, TaskGuidanceProfileSelection, SHA-256; actual owner checks remain in host.
    package static func prepare(latestHumanPrompt: String, mode: AgentMode,
                                taskOwner: TaskGuidanceProfileSelection.ContinuationOwner,
                                context: TaskGuidanceStageContext = TaskGuidanceStageContext(),
                                verifiedStack: String? = nil,
                                explicitChoice: TaskGuidanceProfile? = nil,
                                continuation: TaskGuidanceProfileSelection.ContinuationReceipt? = nil,
                                approvedStageTransition: TaskGuidanceExplicitStageTransition? = nil) -> Plan {
        let recognizedTransition: TaskGuidanceExplicitStageTransition? = approvedStageTransition.flatMap { transition in
            transition.permitsDestination(context, mode: mode, prompt: latestHumanPrompt)
                && taskOwner.projectRoot != nil && verifiedStack == nil && continuation == nil ? transition : nil
        }
        let recommendation: TaskGuidanceProfileSelection.Recommendation
        if recognizedTransition != nil {
            // Pure applicability only; actual prior lineage and fresh human are separately
            // verified by the ordinary host. No guessed stack/catalog or execution grant.
            recommendation = .init(requestedProfile: .projectArchitecture, recommendedProfile: .projectArchitecture,
                source: .explicitChoice, blockedByReadOnlyMode: false, blockedByLatestRequest: false, catalogHint: nil)
        } else {
            recommendation = TaskGuidanceProfileSelection.recommend(
                latestHumanPrompt: latestHumanPrompt, mode: mode, isSoftwareProject: context.scope != .none,
                verifiedStack: verifiedStack, explicitChoice: explicitChoice,
                continuation: continuation, currentContinuationOwner: taskOwner)
        }
        let profile = recommendation.recommendedProfile
        let requested = selectedIDs(profile: profile, context: context)
        // Catalog order, not caller order, governs selection and serialization.
        let selected = cards.filter { requested.contains($0.id) }
        var blocks = [invariantBlock]
        if let profile = profileBlock(profile) { blocks.append(profile) }
        blocks.append(contentsOf: selected.map(\.block))
        let receipt = Receipt(policyVersion: policyVersion, selectorSourceSHA256: selectorSourceSHA256,
            thaiMatcherSourceSHA256: thaiMatcherSourceSHA256, taskOwner: taskOwner,
            currentRequestSHA256: digest(latestHumanPrompt), mode: mode,
            recommendation: recommendation, stageContext: context,
            selectedCards: selected.map(\.id), orderedBlocks: blocks.map(\.receipt),
            explicitStageTransition: recognizedTransition)
        return Plan(receipt: receipt, blocks: blocks)
    }

    /// Text-only advice is intentionally separate from mounted continuation ownership.
    package struct TextOnlyAdvice: Equatable, Sendable {
        package let policyVersion: String
        package let selectorSourceSHA256: String
        package let thaiMatcherSourceSHA256: String
        package let recommendation: TaskGuidanceProfileSelection.Recommendation
        package let blocks: [Block]
    }

    /// - Input: original plain-text request of an unattended no-tool host.
    /// - Output: same canonical English invariant and relevant non-executing profile, no mounted receipt.
    /// - What: Compose is a conservative selector constraint for a no-tool host, not an observed UI mode.
    ///   No unverified software stage, continuation or catalog body is inferred.
    /// - Dependencies: canonical invariant, same pure selector and profile block.
    package static func textOnlyAdvice(latestHumanPrompt: String) -> TextOnlyAdvice {
        let recommendation = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: latestHumanPrompt, mode: .compose)
        var blocks = [invariantBlock]
        if let profile = profileBlock(recommendation.recommendedProfile) { blocks.append(profile) }
        return .init(policyVersion: policyVersion, selectorSourceSHA256: selectorSourceSHA256,
            thaiMatcherSourceSHA256: thaiMatcherSourceSHA256, recommendation: recommendation, blocks: blocks)
    }

    /// - Input: the already recommended profile and typed current stage.
    /// - Output: at most two relevant built-in card IDs; empty for unproven scope.
    /// - What: a conversation, brainstorm or research remains non-engineering even with an open repository.
    /// - Dependencies: profile is an advisory classification, context is applicability only.
    private static func selectedIDs(profile: TaskGuidanceProfile,
                                    context: TaskGuidanceStageContext) -> Set<TaskGuidanceCardID> {
        guard context.scope != .none else { return [] }
        switch profile {
        case .conversation, .brainstorm, .research, .deepResearch:
            return []
        case .projectArchitecture:
            return planningIDs(context)
        case .atomicTaskPlanning:
            switch context.stage {
            case .architectureEvidence: return [.architectureEvidence]
            case .dataContract: return [.dataContract]
            case .atomicDecomposition: return [.atomicDecomposition]
            default: return []
            }
        case .codeReview:
            return context.stage == .architectureEvidence ? [.architectureEvidence] : []
        case .implementation, .repair:
            switch context.stage {
            case .implementAtom: return [.implementAtom, .codeConventions]
            case .verifyAtom: return [.verifyAtom]
            case .integrateAtoms: return context.dependenciesVerified ? [.integrateAtoms] : []
            default: return []
            }
        case .testing:
            return context.stage == .verifyAtom ? [.verifyAtom] : []
        }
    }

    /// - Input: explicitly applicable software planning scope/stage.
    /// - Output: the one planning card or no card if its prerequisite is absent.
    /// - What: do not assume SaaS, a new stack, capacity or an interface merely because a repository is open.
    /// - Dependencies: typed caller evidence and fixed built-in card vocabulary.
    private static func planningIDs(_ context: TaskGuidanceStageContext) -> Set<TaskGuidanceCardID> {
        switch context.stage {
        case .requirements: return [.requirements]
        case .technicalSpecification: return [.technicalSpecification]
        case .architectureEvidence: return [.architectureEvidence]
        case .stackDecision:
            return context.scope == .newProduct || context.stackChangeInScope ? [.stackDecision] : []
        case .moduleArchitecture: return [.moduleArchitecture]
        case .saasBoundaries: return context.saasInScope ? [.saasBoundaries] : []
        case .dataContract: return [.dataContract]
        case .capacityOperations: return context.workloadInScope ? [.capacityOperations] : []
        case .interfaceLocalization: return context.interfaceInScope ? [.interfaceLocalization] : []
        case .atomicDecomposition: return [.atomicDecomposition]
        default: return []
        }
    }

    /// - Input: a canonical pure recommendation.
    /// - Output: one stable short English profile block, or nil for ordinary conversation.
    /// - What: keep general discussion and research free of irrelevant engineering workflow and source quotas.
    /// - Dependencies: fixed versioned profile vocabulary and current stage guidance.
    private static func profileBlock(_ profile: TaskGuidanceProfile) -> Block? {
        let text: String
        switch profile {
        case .conversation: return nil
        case .brainstorm:
            text = "Explore distinct ideas, constraints and tradeoffs. State useful options and assumptions; do not turn discussion into unrequested implementation."
        case .research:
            text = "Investigate the actual question. Prefer relevant authoritative evidence; distinguish verified facts, inference and gaps. Compare relevant alternatives."
        case .deepResearch:
            text = "Define the research question and material assumptions. Follow relevant primary evidence, check current versions and conflicting findings, and explain limitations. Do not invent sources or impose an unrelated source-count quota."
        case .projectArchitecture:
            text = "Plan the requested software scope. Use only the current applicable stage and existing evidence; do not implement or invent a product decision from a plan."
        case .atomicTaskPlanning:
            text = "Plan the specific requested change and its dependency and acceptance boundaries; do not convert it into a new product design or an execution grant."
        case .implementation:
            text = "Focus on the current authorized implementation atom and its observable contract. Report remaining verification evidence."
        case .repair:
            text = "Focus on the actual reported defect, its cause, the narrowest repair and its regression evidence; avoid unrelated changes."
        case .testing:
            text = "Focus on meaningful behavior and actual verification evidence for the current scope. Do not count a mock as proof of a different boundary."
        case .codeReview:
            text = "Review the requested evidence, report concrete findings and their severity, and distinguish defects from unknowns. Do not edit merely because a review found a problem."
        }
        return Block(versionedID: profile.versionedID, text: text)
    }

    /// - Input: the exact UTF-8 text of the current human request or a built-in block.
    /// - Output: stable lowercase SHA-256, not the original text.
    /// - What: bind a local receipt without putting owner/request information into canonical guidance bytes.
    /// - Dependencies: Foundation and CryptoKit.
    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
