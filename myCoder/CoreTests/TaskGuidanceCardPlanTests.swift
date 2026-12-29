import Foundation
import Testing
import MyCoderCore

@Suite("Inactive versioned task guidance card plan")
struct TaskGuidanceCardPlanTests {
    private let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
        feedVisit: UUID(), databaseVisit: UUID(), sessionID: Data("synthetic-chat-A".utf8),
        projectRoot: Data("/synthetic/project-A".utf8), taskID: UUID())

    @Test("All 14 original versioned card contents and their order are exact")
    func versionedCards() {
        let cards = TaskGuidanceCardPlan.cards
        #expect(cards.map(\.id) == Array(TaskGuidanceCardID.allCases))
        #expect(cards.count == 14 && Set(cards.map(\.id)).count == 14)
        let expected: [TaskGuidanceCardID: String] = [
            .requirements: "1541cc5c20ac36bdd99864541e3994507f04319600fd8c4d649db684e976defb",
            .technicalSpecification: "ca511da6448aa917940edf1f4e3c4c0d882994f60af947c6b087421d45a2c69b",
            .architectureEvidence: "a55fb1a88d89b9a15ad721282cf372debfda4c8171b4bc5058b2a3fa413e21ab",
            .stackDecision: "9645aac2329abec4bf1552fe3c997f47bf0a6846ef0037a3577f5a40d0879eb1",
            .moduleArchitecture: "2e3a416c0a5c2ae17e0d2f3f3d679ec1ce4596972588b222ccd4d76853a76741",
            .saasBoundaries: "8c35e05bf3ec2f49efb3dd3959a336712a45fb35a7987b81c14b5d63f7f4d428",
            .dataContract: "fd563d8f0c20b7054ecbb72a175be57e4cf705f948e0a1d521fa8dab39b4f57b",
            .capacityOperations: "a65472e8311ed98852e1897a1a4d99a6a250fd4105df207f0bc009250ce0e456",
            .interfaceLocalization: "498e732185ed37fd392a18ad0fb8858af385ead8d2d45e99083c1b22dd142c14",
            .atomicDecomposition: "cd2bb40c5f4559636a69bbd1079638b8563e567b1f7ae9df66262548a5e0d627",
            .implementAtom: "5a37a991d4461872cca10d5857fa185056c0c136fbf16c6a5a1f81d5eb40b75d",
            .codeConventions: "ba8fcf627f1997435d8b4a85d79b9d958722cc3457c48b1c8e7b01a55824fa94",
            .verifyAtom: "a039a94804797a6cb7d0e7d3835f768be35cd5901f71ce6874ae9a03d4cc6b2f",
            .integrateAtoms: "565dac7ea7179994b7e4bafea441715561b47f752429c213e35578d5c7dfca1f",
        ]
        let revised: Set<TaskGuidanceCardID> = [.stackDecision, .capacityOperations, .atomicDecomposition]
        for card in cards {
            let version = revised.contains(card.id) ? 2 : 1
            #expect(card.version == version)
            #expect(card.block.versionedID == card.id.rawValue + "@" + String(version))
            #expect(card.block.receipt.textSHA256 == expected[card.id])
        }
        let verification = cards.first { $0.id == .verifyAtom }?.text ?? ""
        #expect(verification.contains("each changed module") && verification.contains("changed lines separately"))
        let stack = cards.first { $0.id == .stackDecision }?.text ?? ""
        let capacity = cards.first { $0.id == .capacityOperations }?.text ?? ""
        let atoms = cards.first { $0.id == .atomicDecomposition }?.text ?? ""
        #expect(stack.contains("explicit versions") && stack.contains("versioned ADR"))
        #expect(capacity.contains("memory budgets") && capacity.contains("p50/p95"))
        #expect(atoms.contains("REQ-###, MOD-### and T-###") && atoms.contains("(AND)"))
        #expect(atoms.contains("N/A") && atoms.contains("skipped, blocked and untested are not verified"))
        #expect(atoms.contains("actor, time, status, commit/evidence") && atoms.contains("without rewriting prior records"))
    }

    @Test("Conversation and brainstorm cannot pick software cards even if a project and execution stage are supplied",
          arguments: ["Hello!", "Привет", "สวัสดีค่ะ", "Create a salon menu", "Brainstorm options", "Давай обсудим архитектуру"])
    func neutralAndBrainstorm(_ prompt: String) {
        let context = TaskGuidanceStageContext(scope: .newProduct, stage: .implementAtom,
            saasInScope: true, workloadInScope: true, interfaceInScope: true, dependenciesVerified: true)
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build, taskOwner: owner, context: context)
        let profile = plan.receipt.recommendation.recommendedProfile
        #expect(profile == .conversation || profile == .brainstorm)
        #expect(plan.receipt.selectedCards.isEmpty)
        #expect(plan.blocks.map(\.versionedID) == plan.receipt.recommendation.orderedSuggestedIDs)
        #expect(plan.blocks.first == TaskGuidanceCardPlan.invariantBlock)
        #expect(!plan.renderedText.contains("TDD") && !plan.renderedText.contains("RED→GREEN"))
    }

    @Test("Research is evidence guidance, not a software kickoff", arguments: ["Research pricing alternatives", "Deep research current sources", "Исследуй источники"])
    func research(_ prompt: String) {
        let context = TaskGuidanceStageContext(scope: .newProduct, stage: .moduleArchitecture,
            saasInScope: true, workloadInScope: true)
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build, taskOwner: owner, context: context)
        let profile = plan.receipt.recommendation.recommendedProfile
        #expect(profile == .research || profile == .deepResearch)
        #expect(plan.receipt.selectedCards.isEmpty)
        #expect(plan.blocks.count == 2 && plan.blocks.first == TaskGuidanceCardPlan.invariantBlock)
        #expect(!plan.renderedText.contains("TDD") && !plan.renderedText.contains("RED→GREEN"))
    }

    @Test("A software architecture request picks only the applicable current stage")
    func currentArchitectureStage() {
        let stages: [(TaskGuidanceStageContext.Stage, TaskGuidanceCardID)] = [
            (.requirements, .requirements), (.technicalSpecification, .technicalSpecification),
            (.architectureEvidence, .architectureEvidence), (.stackDecision, .stackDecision),
            (.moduleArchitecture, .moduleArchitecture), (.saasBoundaries, .saasBoundaries),
            (.dataContract, .dataContract), (.capacityOperations, .capacityOperations),
            (.interfaceLocalization, .interfaceLocalization), (.atomicDecomposition, .atomicDecomposition)
        ]
        for (stage, expected) in stages {
            let context = TaskGuidanceStageContext(scope: .newProduct, stage: stage,
                saasInScope: true, workloadInScope: true, interfaceInScope: true)
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Design a SaaS product", mode: .plan,
                taskOwner: owner, context: context)
            #expect(plan.receipt.recommendation.recommendedProfile == .projectArchitecture)
            #expect(plan.receipt.selectedCards == [expected])
            let version = [TaskGuidanceCardID.stackDecision, .capacityOperations, .atomicDecomposition].contains(expected) ? 2 : 1
            #expect(Array(plan.blocks.map(\.versionedID).suffix(1)) == [expected.rawValue + "@" + String(version)])
            #expect(plan.blocks.count == 3 && plan.renderedText.utf8.count < 4_096)
        }
    }

    @Test("Planning prerequisites cannot be inferred from an open project or stage name")
    func deniedStagePrerequisites() {
        let denied: [TaskGuidanceStageContext] = [
            .init(scope: .none, stage: .requirements), .init(scope: .existingChange, stage: .stackDecision),
            .init(scope: .newProduct, stage: .saasBoundaries), .init(scope: .newProduct, stage: .capacityOperations),
            .init(scope: .newProduct, stage: .interfaceLocalization), .init(scope: .newProduct, stage: .implementAtom),
            .init(scope: .newProduct, stage: .integrateAtoms, dependenciesVerified: true)
        ]
        for context in denied {
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Design the software architecture", mode: .build,
                taskOwner: owner, context: context)
            #expect(plan.receipt.selectedCards.isEmpty)
        }
        let requestedStack = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Design the software architecture", mode: .plan,
            taskOwner: owner, context: .init(scope: .existingChange, stage: .stackDecision, stackChangeInScope: true))
        #expect(requestedStack.receipt.selectedCards == [.stackDecision])
    }

    @Test("Implementation, testing and integration are distinct scoped stages; Plan and no-code never select execution cards")
    func executionStages() {
        let implementation = TaskGuidanceStageContext(scope: .existingChange, stage: .implementAtom)
        let build = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Implement the local API", mode: .build,
            taskOwner: owner, context: implementation)
        #expect(build.receipt.selectedCards == [.implementAtom, .codeConventions])
        #expect(Array(build.blocks.map(\.versionedID).suffix(2)) == ["SW.IMPLEMENT.01@1", "SW.IMPLEMENT.02@1"])
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Implement the local API", mode: .plan,
            taskOwner: owner, context: implementation)
        #expect(plan.receipt.recommendation.recommendedProfile == .atomicTaskPlanning && plan.receipt.selectedCards.isEmpty)
        let decomposition = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Fix the Swift API bug", mode: .plan,
            taskOwner: owner, context: .init(scope: .existingChange, stage: .atomicDecomposition))
        #expect(decomposition.receipt.selectedCards == [.atomicDecomposition])
        let compose = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Implement the local API", mode: .compose,
            taskOwner: owner, context: implementation)
        #expect(compose.receipt.selectedCards.isEmpty && compose.blocks.count == 1)
        let veto = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Write code? No, only explain the syntax", mode: .build,
            taskOwner: owner, context: implementation, explicitChoice: .implementation)
        #expect(veto.receipt.recommendation.blockedByLatestRequest && veto.receipt.selectedCards.isEmpty)
        let verify = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Write tests for the API", mode: .build,
            taskOwner: owner, context: .init(scope: .existingChange, stage: .verifyAtom))
        #expect(verify.receipt.selectedCards == [.verifyAtom])
        let review = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Review code for regressions", mode: .build,
            taskOwner: owner, context: .init(scope: .existingChange, stage: .verifyAtom))
        #expect(review.receipt.selectedCards.isEmpty)
        let integration = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Implement the local API", mode: .build,
            taskOwner: owner, context: .init(scope: .existingChange, stage: .integrateAtoms, dependenciesVerified: true))
        #expect(integration.receipt.selectedCards == [.integrateAtoms])
        let blockedIntegration = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Implement the local API", mode: .build,
            taskOwner: owner, context: .init(scope: .existingChange, stage: .integrateAtoms))
        #expect(blockedIntegration.receipt.selectedCards.isEmpty)
    }

    @Test("Canonical English blocks stay byte-identical across human languages and distinct exact task receipts")
    func receiptAndStableBytes() {
        let context = TaskGuidanceStageContext(scope: .existingChange, stage: .implementAtom)
        let first = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Implement the local API", mode: .build,
            taskOwner: owner, context: context, verifiedStack: "swift")
        let again = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Implement the local API", mode: .build,
            taskOwner: owner, context: context, verifiedStack: "swift")
        let russian = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Реализуй другой экран", mode: .build,
            taskOwner: owner, context: context, verifiedStack: "swift")
        #expect(first == again)
        #expect(first.renderedText.utf8.elementsEqual(russian.renderedText.utf8))
        #expect(first.receipt.currentRequestSHA256 != russian.receipt.currentRequestSHA256)
        #expect(first.receipt.orderedBlocks == first.blocks.map(\.receipt))
        #expect(first.receipt.policyVersion == "host-guidance/canonical@3")
        #expect(first.receipt.selectorSourceSHA256 == "bb80fe18c9535e4817179bbfd560d7b5f5e48add84e806f287ad074f1e890cfd")
        #expect(first.receipt.thaiMatcherSourceSHA256 == "f339085408e59f3d982a40147fe7ee65459c075bac5c294d0ef6c3f587340ab3")
        let different = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: owner.sceneID, sceneVisit: UUID(),
            feedVisit: owner.feedVisit, databaseVisit: owner.databaseVisit, sessionID: owner.sessionID,
            projectRoot: owner.projectRoot, taskID: owner.taskID)
        let foreign = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Implement the local API", mode: .build,
            taskOwner: different, context: context, verifiedStack: "swift")
        #expect(first.receipt.taskOwner != foreign.receipt.taskOwner)
        #expect(first.renderedText.utf8.elementsEqual(foreign.renderedText.utf8))
        #expect(!first.renderedText.contains("synthetic-chat-A"))
        #expect(!first.renderedText.contains("/synthetic/project-A"))
        #expect(!first.renderedText.contains("Implement the local API"))
        #expect(TaskGuidanceCardPlan.invariantBlock.text.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(!first.renderedText.unicodeScalars.contains { (0x0400...0x052F).contains(Int($0.value)) })
        let previous = TaskGuidanceProfileSelection.ContinuationReceipt(owner: owner, priorProfile: .implementation)
        let ownContinuation = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "continue!", mode: .build,
            taskOwner: owner, context: context, continuation: previous)
        let staleContinuation = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "continue!", mode: .build,
            taskOwner: different, context: context, continuation: previous)
        #expect(ownContinuation.receipt.selectedCards == first.receipt.selectedCards)
        #expect(staleContinuation.receipt.selectedCards.isEmpty)
        let quotedTail = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "continue \"another task\"", mode: .build,
            taskOwner: owner, context: context, explicitChoice: .implementation, continuation: previous)
        #expect(quotedTail.receipt.recommendation.blockedByLatestRequest)
        #expect(quotedTail.receipt.selectedCards.isEmpty && quotedTail.blocks == [TaskGuidanceCardPlan.invariantBlock])
    }

    @Test("Invariant and all nine profile block versions pin exact canonical English bytes")
    func stableKernelAndProfilePins() {
        #expect(TaskGuidanceCardPlan.invariantBlock.receipt.versionedID == "host-guidance/global-invariant@1")
        #expect(TaskGuidanceCardPlan.invariantBlock.receipt.textSHA256 == "e32f225a8f1d44509f26bcc413c776beaeefd28401b77a0037888318f11b98ed")
        let rows: [(String, TaskGuidanceProfile, String)] = [
            ("Brainstorm options", .brainstorm, "76a4692e6f67b00769fc497be8bfcefd96d059d96be9675f7b10743181de950e"),
            ("Research pricing alternatives", .research, "f1b2138a9188eb19f6de1ed55ce4bc52be6dde52f463d2dc300c3fb901060f75"),
            ("Deep research current sources", .deepResearch, "5446dc2c285d225083bb5842940f1e6ff9f3cb8642d607cb8b824dd3c500789b"),
            ("Design a SaaS product", .projectArchitecture, "fdf61a89e021c0137bb5642d227ab03d148f3f61cdd26379ca6fc06b6a610108"),
            ("Plan the repair of the Swift API bug", .atomicTaskPlanning, "744c4a6afce8efdaf12ce97a8b1950b0e7ca25c6227c2b15331a0c624be0b71c"),
            ("Implement the local API", .implementation, "9c4aed2c166d0b3bf1d4761db8ef9be07d35cba7d708e46318eeccddd7ee4b1b"),
            ("Fix the Swift API bug", .repair, "c7b202d1cf56534852e53c9d695196098562801270da98a294ed1a055dfd8671"),
            ("Write tests for the API", .testing, "916ccb83d355c233f61ae51346c4c57ce5a2ba4b69ac00a60a0f3553aca08649"),
            ("Review code for regressions", .codeReview, "0e873013347c68301eacd3f91bc7fa13af627fb546d64ddc1a36bdbcb1b981a9"),
        ]
        for (prompt, profile, expectedSHA) in rows {
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build,
                taskOwner: owner, context: .init(scope: .existingChange))
            #expect(plan.receipt.recommendation.recommendedProfile == profile)
            #expect(plan.receipt.selectedCards.isEmpty)
            #expect(plan.blocks.map(\.versionedID) == [TaskGuidanceCardPlan.invariantBlock.versionedID, profile.versionedID])
            #expect(plan.blocks.last?.receipt.textSHA256 == expectedSHA)
        }
    }

    @Test("Real discussion and SaaS planning examples keep answer-language guidance and never imply execution")
    func practicalReadOnlyExamples() {
        let offeredStage = TaskGuidanceStageContext(scope: .newProduct, stage: .implementAtom,
            saasInScope: true, workloadInScope: true, interfaceInScope: true, dependenciesVerified: true)
        let brainstormEN = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Brainstorm SaaS architecture options, no code",
            mode: .build, taskOwner: owner, context: offeredStage)
        let brainstormRU = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Давай обсудим архитектуру SaaS без кода",
            mode: .build, taskOwner: owner, context: offeredStage)
        #expect(brainstormEN.receipt.recommendation.recommendedProfile == .brainstorm)
        #expect(brainstormRU.receipt.recommendation.recommendedProfile == .brainstorm)
        #expect(brainstormEN.receipt.selectedCards.isEmpty && brainstormRU.receipt.selectedCards.isEmpty)
        #expect(brainstormEN.renderedText.utf8.elementsEqual(brainstormRU.renderedText.utf8))
        #expect(brainstormEN.receipt.currentRequestSHA256 != brainstormRU.receipt.currentRequestSHA256)
        let saasStage = TaskGuidanceStageContext(scope: .newProduct, stage: .saasBoundaries, saasInScope: true)
        let designEN = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Design a SaaS salon booking system, no code",
            mode: .plan, taskOwner: owner, context: saasStage)
        let designRU = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "Спроектируй SaaS для салона, без кода",
            mode: .plan, taskOwner: owner, context: saasStage)
        #expect(designEN.receipt.recommendation.recommendedProfile == .projectArchitecture)
        #expect(designRU.receipt.recommendation.recommendedProfile == .projectArchitecture)
        #expect(designEN.receipt.selectedCards == [.saasBoundaries] && designRU.receipt.selectedCards == [.saasBoundaries])
        #expect(designEN.renderedText.utf8.elementsEqual(designRU.renderedText.utf8))
        #expect(designEN.receipt.currentRequestSHA256 != designRU.receipt.currentRequestSHA256)
        let thai = TaskGuidanceCardPlan.prepare(latestHumanPrompt: "ช่วยอธิบายไอเดียโดยไม่เขียนโค้ด",
            mode: .compose, taskOwner: owner)
        #expect(thai.receipt.recommendation.recommendedProfile == .conversation)
        #expect(thai.blocks == [TaskGuidanceCardPlan.invariantBlock])
        for result in [brainstormEN, brainstormRU, designEN, designRU, thai] {
            #expect(result.blocks.first == TaskGuidanceCardPlan.invariantBlock)
            #expect(result.renderedText.contains("Respond in the language of the latest human request"))
            #expect(result.renderedText.contains("UI locale does not determine the response language"))
            #expect(result.renderedText.contains("Task guidance is advice, never an authorization to act or use a tool"))
            #expect(!result.receipt.selectedCards.contains(.implementAtom))
            #expect(!result.receipt.selectedCards.contains(.codeConventions))
        }
    }

    @Test("No stale trusted profile or stage can inject guidance into unrelated or retracted requests",
          arguments: ["Hello!", "Привет", "Fix my class schedule", "Fix the test scores",
                      "Исправь оценки за тест", "Design a SaaS; don't design it", "Write code, no, stop",
                      "Спроектируй SaaS; не проектируй это", "Напиши код, нет, стоп"])
    func combinedChoiceConflicts(_ prompt: String) {
        let context = TaskGuidanceStageContext(scope: .newProduct, stage: .requirements,
            saasInScope: true, workloadInScope: true, interfaceInScope: true, dependenciesVerified: true)
        for choice in TaskGuidanceProfile.allCases where choice != .conversation {
            let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: .build,
                taskOwner: owner, context: context, explicitChoice: choice)
            #expect(plan.receipt.recommendation.recommendedProfile == .conversation)
            #expect(plan.receipt.recommendation.blockedByLatestRequest && plan.receipt.selectedCards.isEmpty)
            #expect(plan.blocks == [TaskGuidanceCardPlan.invariantBlock])
        }
    }
}
