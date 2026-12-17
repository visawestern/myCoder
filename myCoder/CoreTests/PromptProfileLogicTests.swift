import Testing
import Foundation
@testable import MyCoderCore

@Suite("Бюджет и профили системного промпта (книга, п. 1.7)")
struct PromptProfileLogicTests {

    @Test("Профиль задачи из интента")
    func profileFromIntent() {
        #expect(PromptTaskProfile.from(intent: .research) == .research)
        #expect(PromptTaskProfile.from(intent: .review) == .review)
        #expect(PromptTaskProfile.from(intent: .explain) == .explain)
        #expect(PromptTaskProfile.from(intent: .fix) == .editCode)
        #expect(PromptTaskProfile.from(intent: .add) == .editCode)
        #expect(PromptTaskProfile.from(intent: .other) == .other)
    }

    @Test("Размер модели по окну контекста")
    func sizeClass() {
        #expect(PromptSizeClass.from(contextLimitTokens: 8_000) == .small)
        #expect(PromptSizeClass.from(contextLimitTokens: 32_000) == .small)
        #expect(PromptSizeClass.from(contextLimitTokens: 32_001) == .large)
        #expect(PromptSizeClass.from(contextLimitTokens: 128_000) == .large)
        // Неизвестное окно не режет промпт.
        #expect(PromptSizeClass.from(contextLimitTokens: 0) == .large)
    }

    @Test("Маленькая модель получает ядро и не больше трёх строк")
    func smallBudget() {
        let rules = ["ядро-1", "ядро-2", "профиль", "лишнее-4", "лишнее-5"]
        #expect(PromptRuleBudgetLogic.bounded(rules, size: .small) == ["ядро-1", "ядро-2", "профиль"])
        #expect(PromptRuleBudgetLogic.bounded(rules, size: .large).count == 5)
        // Порядок исходный, дубли убраны.
        #expect(PromptRuleBudgetLogic.bounded(["a", "b", "a"], size: .large) == ["a", "b"])
    }

    @Test("Спросить и автономно не отправляются вместе: у каждого режима одна строка")
    func interactionModesExclusive() {
        for mode in PromptInteractionMode.allCases {
            let rules = [mode.questionsRule]
            #expect(PromptRuleBudgetLogic.contradictions(in: rules).isEmpty,
                    "режим \(mode) сам себе не противоречит")
        }
        let both = [PromptInteractionMode.askWhenUncertain.questionsRule,
                    PromptInteractionMode.autonomous.questionsRule]
        #expect(PromptRuleBudgetLogic.contradictions(in: both).count == 1)
        #expect(PromptInteractionMode.askWhenUncertain.toggled == .autonomous)
        #expect(PromptInteractionMode.autonomous.toggled == .askWhenUncertain)
    }

    @Test("Матрица профилей и режимов не содержит противоречащих пар")
    func profileMatrixHasNoContradictions() {
        for profile in PromptTaskProfile.allCases {
            for size in PromptSizeClass.allCases {
                for mode in PromptInteractionMode.allCases {
                    var rules = [mode.questionsRule]
                    // Ядро каждого профиля: одна строка, характерная профилю.
                    switch profile {
                    case .createArtifact, .editCode: rules.append("TDD: contract test before implementation.")
                    case .research: rules.append("Cite a source for every assumption.")
                    case .review: rules.append("Do not change code in a review.")
                    case .explain: rules.append("Point at file and line for every claim.")
                    case .other: break
                    }
                    let bounded = PromptRuleBudgetLogic.bounded(rules, size: size)
                    #expect(PromptRuleBudgetLogic.contradictions(in: bounded).isEmpty,
                            "профиль \(profile), размер \(size), режим \(mode)")
                }
            }
        }
    }

    @Test("Промпт маленькой модели не длиннее бюджета большой")
    func smallPromptIsShorter() {
        let long = (1...40).map { "правило номер \($0): " + String(repeating: "деталь ", count: 20) }
        let small = PromptRuleBudgetLogic.bounded(long, size: .small)
        let large = PromptRuleBudgetLogic.bounded(long, size: .large)
        #expect(small.count == PromptRuleBudgetLogic.smallMaxInstructions)
        #expect(large.count == PromptRuleBudgetLogic.largeMaxInstructions)
        #expect(small.joined().count < large.joined().count)
    }
}
