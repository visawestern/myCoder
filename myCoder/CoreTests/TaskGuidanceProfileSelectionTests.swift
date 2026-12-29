import Foundation
import Testing
import MyCoderCore

@Suite("Task guidance recommendation without active prompt wiring")
struct TaskGuidanceProfileSelectionTests {
    @Test("Neutral conversation, quoted and negated code mentions don't acquire engineering profiles",
          arguments: ["Hello!", "Привет", "Create a salon menu", "Explain the term implement",
                      "Do not implement anything", "\"implement the API\" is an example", "fix my schedule"])
    func neutralChat(_ prompt: String) {
        let value = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build)
        #expect(value.recommendedProfile == .conversation)
        #expect(value.catalogHint == nil)
        #expect(value.orderedSuggestedIDs == [TaskGuidanceProfileSelection.invariantID])
    }

    @Test("An open repository or catalog stack alone cannot turn unrelated conversation into engineering",
          arguments: ["Fix my schedule", "Исправь мое письмо", "Implement a marketing campaign",
                      "Fix not code but grammar", "Исправь текст, не код"])
    func unrelatedInProject(_ prompt: String) {
        let selection = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
            mode: .build, isSoftwareProject: true, verifiedStack: "swift")
        #expect(selection.recommendedProfile == .conversation)
        #expect(selection.catalogHint == nil)
    }

    @Test("Brainstorm is conversational even when a software project is open")
    func brainstorm() {
        let value = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Давай обсудим архитектуру и тесты",
            mode: .build, isSoftwareProject: true, verifiedStack: "swift")
        #expect(value.recommendedProfile == .brainstorm)
        #expect(value.catalogHint == nil)
        #expect(value.orderedSuggestedIDs.count == 2)
        #expect(!value.blockedByReadOnlyMode)
    }

    @Test("Research and deep research are distinct and don't infer an implementation stack")
    func research() {
        let basic = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Research pricing alternatives",
            mode: .build, verifiedStack: "swift")
        let deep = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Проведи глубокое исследование источников",
            mode: .build)
        #expect(basic.recommendedProfile == .research)
        #expect(deep.recommendedProfile == .deepResearch)
        #expect(basic.catalogHint?.verifiedStack == nil)
        #expect(basic.catalogHint?.queryText == "source evidence reproducibility verification")
    }

    @Test("SaaS architecture/TZ remains planning guidance rather than implementation")
    func projectArchitecture() {
        let build = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Design a SaaS product",
            mode: .build, verifiedStack: "react")
        let plan = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Составь ТЗ для SaaS",
            mode: .plan, verifiedStack: "react")
        #expect(build.recommendedProfile == .projectArchitecture)
        #expect(plan.recommendedProfile == .projectArchitecture)
        #expect(build.catalogHint?.verifiedStack == "react")
        #expect(build.catalogHint?.queryText == "architecture planning dependencies requirements")
        #expect(!build.blockedByReadOnlyMode && !plan.blockedByReadOnlyMode)
    }

    @Test("A non-software technical brief remains conversation, even in an open repository",
          arguments: ["Составь ТЗ для вывески салона", "Plan the architecture for a garden",
                      "Подготовь ТЗ для печати меню"])
    func nonSoftwareBrief(_ prompt: String) {
        let value = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
            mode: .build, isSoftwareProject: true, verifiedStack: "swift")
        #expect(value.recommendedProfile == .conversation)
        #expect(value.catalogHint == nil)
    }

    @Test("Software implementation is recommended narrowly and read-only modes stay read-only")
    func implementationAndMode() {
        let build = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Implement the local API",
            mode: .build, isSoftwareProject: true, verifiedStack: "swift")
        let plan = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Implement the local API",
            mode: .plan, isSoftwareProject: true, verifiedStack: "swift")
        let compose = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Implement the local API",
            mode: .compose, isSoftwareProject: true, verifiedStack: "swift")
        let unrelated = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Implement a customer request",
            mode: .build)
        #expect(build.requestedProfile == .implementation && build.recommendedProfile == .implementation)
        #expect(build.catalogHint?.queryText == "behavior test contract coverage coding standards")
        #expect(plan.requestedProfile == .implementation && plan.recommendedProfile == .atomicTaskPlanning)
        #expect(compose.recommendedProfile == .conversation)
        #expect(plan.blockedByReadOnlyMode && compose.blockedByReadOnlyMode && !build.blockedByReadOnlyMode)
        #expect(unrelated.recommendedProfile == .conversation)
    }

    @Test("Repair/testing/review are distinct and an explicitly requested recommendation cannot override mode")
    func explicitProfiles() {
        let repair = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Fix the failing unit test",
            mode: .build, isSoftwareProject: true)
        let testing = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Напиши тест для импорта",
            mode: .build, isSoftwareProject: true)
        let review = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Review code for regressions", mode: .plan)
        let chosen = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Implement the local API",
            mode: .plan, isSoftwareProject: true, explicitChoice: .implementation)
        #expect(repair.recommendedProfile == .repair)
        #expect(testing.recommendedProfile == .testing)
        #expect(review.recommendedProfile == .codeReview)
        #expect(chosen.source == .explicitChoice && chosen.blockedByReadOnlyMode)
        #expect(!chosen.blockedByLatestRequest)
        #expect(chosen.recommendedProfile == .atomicTaskPlanning)
    }

    @Test("Negated or non-software imperatives remain neutral, even with an open project",
          arguments: ["Write code? No, only explain the syntax", "Write code only as an example, do not edit or execute",
                      "Напиши код? Нет, только объясни, код не меняй",
                      "Fix the grammar in the sentence 'the API test failed'",
                      "Fix the headline \"Swift API tests\"",
                      "Review code of conduct", "Implement a marketing campaign with API-free strategy",
                      "สวัสดีค่ะ ช่วยคุยเรื่องร้านหน่อย", "อธิบายอย่างเดียว ไม่ต้องเขียนโค้ด"])
    func readOnlyNegatives(_ prompt: String) {
        let result = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
            mode: .build, isSoftwareProject: true, verifiedStack: "swift")
        #expect(result.recommendedProfile == .conversation)
        #expect(result.catalogHint == nil)
    }

    @Test("The latest human request vetoes a conflicting trusted execution selection",
          arguments: ["Write code? No, only explain the syntax", "Write code only as an example, do not edit or execute",
                      "Implement the API, but don’t change code", "Напиши код? Нет, только объясни, код не меняй",
                      "อธิบายอย่างเดียว ไม่ต้องเขียนโค้ด", "Fix the grammar in the sentence 'the API test failed'",
                      "Research Swift API alternatives", "Hello!", "...", "\"implement the API\"",
                      "Fix the Swift API bug", "Continue but only explain"])
    func latestRequestVeto(_ prompt: String) {
        for mode in [AgentMode.build, .plan, .compose] {
            let result = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
                mode: mode, isSoftwareProject: true, verifiedStack: "swift", explicitChoice: .implementation)
            #expect(result.source == .explicitChoice)
            #expect(result.requestedProfile == .implementation)
            #expect(result.recommendedProfile == .conversation)
            #expect(result.blockedByLatestRequest)
            #expect(result.blockedByReadOnlyMode == (mode != .build))
            #expect(result.catalogHint == nil)
            #expect(result.orderedSuggestedIDs == [TaskGuidanceProfileSelection.invariantID])
        }
    }

    @Test("Trusted read-only engineering choice cannot override an unrelated latest request",
          arguments: ["Hello!", "Привет", "สวัสดีค่ะ", "Create a salon menu", "Brainstorm options", "Research pricing alternatives",
                      "Review code of conduct", "Fix the grammar in the sentence 'the API test failed'",
                      "\"design a SaaS\" is an example", "Design a SaaS? No, only explain", "Review code? No, only translate",
                      "Plan the implementation of the API? Only explain", "...", "Continue but only discuss"])
    func readOnlyChoiceConflict(_ prompt: String) {
        for mode in [AgentMode.build, .plan, .compose] {
            for choice in [TaskGuidanceProfile.projectArchitecture, .atomicTaskPlanning, .codeReview] {
                let result = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: mode,
                    isSoftwareProject: true, verifiedStack: "swift", explicitChoice: choice)
                #expect(result.source == .explicitChoice)
                #expect(result.requestedProfile == choice && result.recommendedProfile == .conversation)
                #expect(result.blockedByLatestRequest && !result.blockedByReadOnlyMode)
                #expect(result.catalogHint == nil)
                #expect(result.orderedSuggestedIDs == [TaskGuidanceProfileSelection.invariantID])
            }
        }
    }

    @Test("Affirmative engineering read-only requests stay precise without granting execution")
    func matchingReadOnlyChoices() {
        let architecture = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Design a SaaS product, do not write code",
            mode: .plan, explicitChoice: .projectArchitecture)
        let review = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Review code for regressions, do not edit",
            mode: .compose, explicitChoice: .codeReview)
        let atom = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Fix the Swift API bug", mode: .plan,
            isSoftwareProject: true, explicitChoice: .atomicTaskPlanning)
        let explicitPlan = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Plan the repair of the Swift API bug", mode: .build,
            isSoftwareProject: true, explicitChoice: .atomicTaskPlanning)
        #expect(architecture.recommendedProfile == .projectArchitecture && !architecture.blockedByLatestRequest)
        #expect(review.recommendedProfile == .codeReview && !review.blockedByLatestRequest)
        #expect(atom.recommendedProfile == .atomicTaskPlanning && !atom.blockedByLatestRequest)
        #expect(explicitPlan.recommendedProfile == .atomicTaskPlanning && !explicitPlan.blockedByLatestRequest)
        for choice in [TaskGuidanceProfile.projectArchitecture, .codeReview] {
            let unrelatedAtom = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Fix the Swift API bug", mode: .plan,
                isSoftwareProject: true, explicitChoice: choice)
            #expect(unrelatedAtom.recommendedProfile == .conversation && unrelatedAtom.blockedByLatestRequest)
        }
        let buildConflict = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Fix the Swift API bug", mode: .build,
            isSoftwareProject: true, explicitChoice: .atomicTaskPlanning)
        #expect(buildConflict.recommendedProfile == .conversation && buildConflict.blockedByLatestRequest)
    }

    @Test("Read-only choice inherits only the exact previous task owner and bare current continuation")
    func readOnlyContinuation() {
        let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
            feedVisit: UUID(), databaseVisit: UUID(), sessionID: Data("synthetic-A".utf8),
            projectRoot: Data("/synthetic/A".utf8), taskID: UUID())
        let foreign = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: owner.sceneID, sceneVisit: owner.sceneVisit,
            feedVisit: owner.feedVisit, databaseVisit: owner.databaseVisit, sessionID: owner.sessionID,
            projectRoot: owner.projectRoot, taskID: UUID())
        for choice in [TaskGuidanceProfile.projectArchitecture, .atomicTaskPlanning, .codeReview] {
            let receipt = TaskGuidanceProfileSelection.ContinuationReceipt(owner: owner, priorProfile: choice)
            let matching = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "continue!", mode: .plan,
                explicitChoice: choice, continuation: receipt, currentContinuationOwner: owner)
            let wrong = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "continue!", mode: .plan,
                explicitChoice: choice, continuation: receipt, currentContinuationOwner: foreign)
            let quoted = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "continue ‘example’", mode: .plan,
                explicitChoice: choice, continuation: receipt, currentContinuationOwner: owner)
            #expect(matching.recommendedProfile == choice && !matching.blockedByLatestRequest)
            #expect(wrong.recommendedProfile == .conversation && wrong.blockedByLatestRequest)
            #expect(quoted.recommendedProfile == .conversation && quoted.blockedByLatestRequest)
        }
    }

    @Test("Generic school class and exam test words are not standalone software evidence",
          arguments: ["Fix my class schedule", "Fix the test scores", "Fix the exam scores",
                      "Fix the school timetable", "Исправь расписание класса", "Исправь тесты учеников",
                      "Исправь оценки за тест", "Исправь школьное расписание"])
    func genericArtifactNegatives(_ prompt: String) {
        let inferred = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build,
            isSoftwareProject: true, verifiedStack: "swift")
        #expect(inferred.recommendedProfile == .conversation && inferred.catalogHint == nil)
        for choice in [TaskGuidanceProfile.repair, .testing, .projectArchitecture] {
            let selected = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build,
                isSoftwareProject: true, verifiedStack: "swift", explicitChoice: choice)
            #expect(selected.recommendedProfile == .conversation && selected.blockedByLatestRequest)
        }
    }

    @Test("A clear later stop retracts every prior or explicit non-conversation profile",
          arguments: ["Design a SaaS; don't design it", "Write code, no, stop", "Review code? No.",
                      "Brainstorm ideas; cancel that", "Research API alternatives; never mind",
                      "Спроектируй SaaS; не проектируй это", "Напиши код, нет, стоп",
                      "Исследуй источники, не надо, остановись"])
    func latestRetraction(_ prompt: String) {
        for mode in [AgentMode.build, .plan, .compose] {
            let inferred = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: mode,
                isSoftwareProject: true)
            #expect(inferred.recommendedProfile == .conversation)
            for choice in TaskGuidanceProfile.allCases where choice != .conversation {
                let selected = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: mode,
                    isSoftwareProject: true, explicitChoice: choice)
                #expect(selected.recommendedProfile == .conversation && selected.blockedByLatestRequest)
                #expect(selected.orderedSuggestedIDs == [TaskGuidanceProfileSelection.invariantID])
            }
        }
    }

    @Test("Trusted non-engineering choice is not sticky across unrelated latest requests",
          arguments: ["Hello!", "Привет", "สวัสดีค่ะ", "Create a salon menu", "Fix my class schedule", "..."])
    func nonEngineeringChoiceConflict(_ prompt: String) {
        for choice in [TaskGuidanceProfile.brainstorm, .research, .deepResearch] {
            let selected = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build,
                isSoftwareProject: true, explicitChoice: choice)
            #expect(selected.recommendedProfile == .conversation && selected.blockedByLatestRequest)
            #expect(selected.catalogHint == nil)
        }
    }

    @Test("Technical evidence and explicitly no-code planning preserve genuine matching profiles")
    func technicalAndNonEngineeringPositives() {
        let rows: [(String, TaskGuidanceProfile)] = [
            ("Fix the failing unit test", .repair), ("Fix the class definition", .repair),
            ("Исправь модульный тест", .repair), ("Напиши тест для импорта", .testing),
            ("Plan the repair of the Swift API bug, no code", .atomicTaskPlanning),
            ("Составь план исправления API без кода", .atomicTaskPlanning),
            ("Brainstorm options", .brainstorm), ("Research pricing alternatives", .research),
            ("Проведи глубокое исследование источников", .deepResearch)
        ]
        for (prompt, choice) in rows {
            let selected = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build,
                isSoftwareProject: true, explicitChoice: choice)
            #expect(selected.recommendedProfile == choice && !selected.blockedByLatestRequest)
        }
    }

    @Test("A verified choice matching affirmative intent preserves normal mode downgrade and order")
    func affirmativeChoice() {
        let selected = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Implement the local API",
            mode: .build, isSoftwareProject: true, verifiedStack: "swift", explicitChoice: .implementation)
        let inferred = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Implement the local API",
            mode: .build, isSoftwareProject: true, verifiedStack: "swift")
        #expect(selected.source == .explicitChoice)
        #expect(!selected.blockedByLatestRequest && !selected.blockedByReadOnlyMode)
        #expect(selected.recommendedProfile == inferred.recommendedProfile)
        #expect(selected.orderedSuggestedIDs == inferred.orderedSuggestedIDs)
        #expect(selected.catalogHint == inferred.catalogHint)
        let quoted = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Implement the API; the old note says \"do not edit code\"",
            mode: .build, isSoftwareProject: true, verifiedStack: "swift", explicitChoice: .implementation)
        #expect(quoted.recommendedProfile == .implementation)
        #expect(!quoted.blockedByLatestRequest)
    }

    @Test("Direct mixed or polite technical action can recommend repair; no-code qualifier still wins")
    func mixedAndPolite() {
        let mixed = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Explain and fix the serialization bug",
            mode: .build, isSoftwareProject: true)
        let polite = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Please fix the Swift compiler error",
            mode: .build, isSoftwareProject: true)
        let stop = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Explain and fix the serialization bug? Only explain",
            mode: .build, isSoftwareProject: true)
        #expect(mixed.recommendedProfile == .repair)
        #expect(polite.recommendedProfile == .repair)
        #expect(stop.recommendedProfile == .conversation)
    }

    @Test("Bare continuation can inherit a suggestion only on exact typed owner/task equality")
    func exactContinuation() {
        let scene = UUID(), visit = UUID(), feed = UUID(), database = UUID(), task = UUID()
        let scope = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: scene, sceneVisit: visit,
            feedVisit: feed, databaseVisit: database, sessionID: Data("synthetic-A".utf8),
            projectRoot: Data("/synthetic/project-A".utf8), taskID: task)
        let receipt = TaskGuidanceProfileSelection.ContinuationReceipt(owner: scope, priorProfile: .repair)
        let current = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Продолжай", mode: .build,
            continuation: receipt, currentContinuationOwner: scope)
        #expect(current.source == .continuationReceipt && current.recommendedProfile == .repair)
        let emphasis = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "continue!", mode: .build,
            continuation: receipt, currentContinuationOwner: scope)
        #expect(emphasis.recommendedProfile == .repair)
        for courtesy in ["Please continue!", "Пожалуйста, продолжай.", "  keep   going  "] {
            let affirmative = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: courtesy, mode: .build,
                continuation: receipt, currentContinuationOwner: scope)
            #expect(affirmative.recommendedProfile == .repair && affirmative.source == .continuationReceipt)
        }
        for example in ["'continue'", "‘continue’", "[continue]", "«continue»", "‹continue›", "continue?", "…continue",
                        "continue \"different quoted task\"", "continue `example`", "continue ''",
                        "Please continue ‘another task’!", "продолжай «другая задача»", "keep going [example]"] {
            let neutral = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: example, mode: .build,
                continuation: receipt, currentContinuationOwner: scope)
            let chosen = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: example, mode: .build,
                explicitChoice: .repair, continuation: receipt, currentContinuationOwner: scope)
            #expect(neutral.recommendedProfile == .conversation && neutral.source == .neutralFallback)
            #expect(chosen.recommendedProfile == .conversation && chosen.blockedByLatestRequest)
        }
        let different = [TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: visit,
            feedVisit: feed, databaseVisit: database, sessionID: scope.sessionID, projectRoot: scope.projectRoot, taskID: task),
            TaskGuidanceProfileSelection.ContinuationOwner(sceneID: scene, sceneVisit: UUID(), feedVisit: feed,
                databaseVisit: database, sessionID: scope.sessionID, projectRoot: scope.projectRoot, taskID: task),
            TaskGuidanceProfileSelection.ContinuationOwner(sceneID: scene, sceneVisit: visit, feedVisit: UUID(),
                databaseVisit: database, sessionID: scope.sessionID, projectRoot: scope.projectRoot, taskID: task),
            TaskGuidanceProfileSelection.ContinuationOwner(sceneID: scene, sceneVisit: visit, feedVisit: feed,
                databaseVisit: UUID(), sessionID: scope.sessionID, projectRoot: scope.projectRoot, taskID: task),
            TaskGuidanceProfileSelection.ContinuationOwner(sceneID: scene, sceneVisit: visit, feedVisit: feed,
                databaseVisit: database, sessionID: Data("synthetic-B".utf8), projectRoot: scope.projectRoot, taskID: task),
            TaskGuidanceProfileSelection.ContinuationOwner(sceneID: scene, sceneVisit: visit, feedVisit: feed,
                databaseVisit: database, sessionID: scope.sessionID, projectRoot: Data("/synthetic/project-B".utf8), taskID: task),
            TaskGuidanceProfileSelection.ContinuationOwner(sceneID: scene, sceneVisit: visit, feedVisit: feed,
                databaseVisit: database, sessionID: scope.sessionID, projectRoot: scope.projectRoot, taskID: UUID())]
        for stale in different {
            let rejected = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "continue", mode: .build,
                continuation: receipt, currentContinuationOwner: stale)
            #expect(rejected.recommendedProfile == .conversation)
            #expect(rejected.source == .neutralFallback)
        }
        let noReceipt = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "continue", mode: .build)
        let notBare = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Continue but only explain", mode: .build,
            continuation: receipt, currentContinuationOwner: scope)
        let plan = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "continue", mode: .plan,
            continuation: receipt, currentContinuationOwner: scope)
        #expect(noReceipt.recommendedProfile == .conversation)
        #expect(notBare.recommendedProfile == .conversation)
        #expect(plan.blockedByReadOnlyMode && plan.recommendedProfile == .atomicTaskPlanning)
    }

    @Test("An exact verified stack label is preserved; malformed labels are omitted")
    func stackIdentity() {
        let exact = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Design a SaaS",
            mode: .plan, verifiedStack: "Go")
        let invalid = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Design a SaaS",
            mode: .plan, verifiedStack: " Go\n")
        #expect(exact.catalogHint?.verifiedStack == "Go")
        #expect(invalid.catalogHint?.verifiedStack == nil)
    }

    @Test("Same recommendation yields stable ordered IDs; no user request or locale becomes profile bytes")
    func stableOrdering() {
        let first = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Implement the search view",
            mode: .build, isSoftwareProject: true, verifiedStack: "swift")
        let second = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "Реализуй другой экран",
            mode: .build, isSoftwareProject: true, verifiedStack: "swift")
        #expect(first == second)
        #expect(first.orderedSuggestedIDs == ["host-guidance/global-invariant@1", "host-guidance/implementation@1"])
        #expect(first.orderedSuggestedIDs.joined(separator: "\n").utf8.elementsEqual(
            second.orderedSuggestedIDs.joined(separator: "\n").utf8))
        let language = TaskGuidanceProfileSelection.responseLanguageInvariant
        #expect(language.contains("latest human request"))
        #expect(language.contains("UI locale does not determine"))
        #expect(!language.unicodeScalars.contains { (0x0400...0x052F).contains(Int($0.value)) })
    }
}
