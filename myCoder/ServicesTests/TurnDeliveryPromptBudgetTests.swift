import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 1.7: маленькая модель получает короткий непротиворечивый
/// промпт, большая — полный набор.
@Suite("Бюджет промпта по размеру модели (книга, п. 1.7)")
struct TurnDeliveryPromptBudgetTests {

    private func instruction(contextLimit: Int,
                             mode: PromptInteractionMode = .askWhenUncertain) -> TurnDelivery.Instruction {
        TurnDelivery.build(
            route: .openAICompatible(baseURL: "http://localhost/v1", apiKey: nil, model: "m"),
            userRules: "Правила проекта: не трогай чужие файлы.",
            projectRoot: "/tmp/project",
            isProject: true,
            agentMode: .build,
            contextLimitTokens: contextLimit,
            interactionMode: mode,
            homeDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("prompt-budget-empty-\(UUID().uuidString)", isDirectory: true),
            message: "создай HTML аквариум с рыбками и анимацией")
    }

    @Test("Маленькая модель получает в разы меньше промпта")
    func smallModelPromptIsMuchSmaller() {
        let smallInstr = instruction(contextLimit: 8_000)
        let largeInstr = instruction(contextLimit: 128_000)
        let small = smallInstr.text.utf8.count
        let large = largeInstr.text.utf8.count
        let breakdown = smallInstr.blocks.map { "\($0.title)=\($0.bytes)" }.joined(separator: ", ")
        #expect(small < large / 3, "small=\(small) B, large=\(large) B · \(breakdown)")
    }

    @Test("В промпте нет одновременно «спроси» и «автономно»")
    func noContradictions() {
        for mode in PromptInteractionMode.allCases {
            let text = instruction(contextLimit: 128_000, mode: mode).text.lowercased()
            let hasAsk = text.contains("ask the user before acting")
                || text.contains("ask all questions interactively")
            let hasAutonomous = text.contains("work autonomously")
            #expect(!(hasAsk && hasAutonomous), "режим \(mode)")
        }
    }

    @Test("Direct formatting defaults do not remove mandatory questions or approvals",
          arguments: [8_000, 128_000])
    func directModePreservesMandatoryQuestions(contextLimit: Int) throws {
        let automatic = instruction(contextLimit: contextLimit, mode: .autonomous)
        let interactive = instruction(contextLimit: contextLimit, mode: .askWhenUncertain)
        let guidance = try #require(automatic.blocks.first(where: { $0.title == "Uncertainty contract" })?.text)
        #expect(guidance.contains("reversible formatting of the reply"))
        #expect(guidance.contains("does not authorize actions"))
        #expect(guidance.contains("above 0.1 (10%) uncertainty"))
        #expect(guidance.contains("unclear goals, project paths, scope, permissions or external effects"))
        #expect(guidance.contains("required approval before consequential or external actions"))
        #expect(interactive.blocks.first(where: { $0.title == "Uncertainty contract" })?.text ==
                HarnessPromptQuality.compactUncertaintyLine)
        let safety = try #require(automatic.blocks.first(where: { $0.title == "Safety" }))
        #expect(safety == interactive.blocks.first(where: { $0.title == "Safety" }))
        #expect(automatic.text.contains("Правила проекта: не трогай чужие файлы."))
    }

    @Test("Инструкции задачи маленькой модели не длиннее трёх строк")
    func smallModelInstructionsBounded() {
        let decision = instruction(contextLimit: 8_000).decision
        #expect(decision.instructions.count <= PromptRuleBudgetLogic.smallMaxInstructions)
    }
}
