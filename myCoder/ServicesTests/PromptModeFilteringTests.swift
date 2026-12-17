import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 1.7: «спроси пользователя» и «работай автономно» не
/// уходят в одном промпте.
@Suite("Режим взаимодействия в промпте (книга, п. 1.7)")
struct PromptModeFilteringTests {

    private func blocks() -> [HarnessPromptQuality.NamedBlock] {
        [
            HarnessPromptQuality.NamedBlock(
                title: "Conduct",
                text: "Work autonomously and hand back a result.\nState the main point first."),
            HarnessPromptQuality.NamedBlock(
                title: "Questions",
                text: "Ask all questions interactively.\nAsk the user before acting when unsure."),
        ]
    }

    @Test("Режим «спросить» убирает автономность")
    func askModeRemovesAutonomy() {
        let filtered = HarnessPromptQuality.applyingInteractionMode(.askWhenUncertain, to: blocks())
        let text = filtered.map(\.text).joined(separator: "\n")
        #expect(!text.lowercased().contains("work autonomously"))
        #expect(text.contains("State the main point first."))
        #expect(text.contains("Ask all questions interactively."))
    }

    @Test("Режим «автономно» убирает настойчивые вопросы")
    func autonomousModeRemovesAskLines() {
        let filtered = HarnessPromptQuality.applyingInteractionMode(.autonomous, to: blocks())
        let text = filtered.map(\.text).joined(separator: "\n")
        #expect(text.contains("Work autonomously"))
        #expect(!text.lowercased().contains("ask all questions interactively"))
        #expect(!text.lowercased().contains("ask the user before acting"))
    }

    @Test("После фильтра противоречащих пар не остаётся")
    func noContradictionsAfterFiltering() {
        for mode in PromptInteractionMode.allCases {
            let filtered = HarnessPromptQuality.applyingInteractionMode(mode, to: blocks())
            let rules = filtered.map(\.text)
                + [mode.questionsRule]
            #expect(PromptRuleBudgetLogic.contradictions(in: rules).isEmpty,
                    "режим \(mode)")
        }
    }

    @Test("Заголовки и порядок блоков сохраняются")
    func blockShapePreserved() {
        let filtered = HarnessPromptQuality.applyingInteractionMode(.askWhenUncertain, to: blocks())
        #expect(filtered.map(\.title) == ["Conduct", "Questions"])
    }
}
