import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие WebSessionLimitLogic и WebPromptChunker (чистая семантика чанкинга).
@MainActor
@Suite("WebPromptChunker + WebSessionLimitLogic")
struct WebPromptChunkerTests {

    // MARK: - WebSessionLimitLogic

    @Test("isSessionLimitReached: маркеры, регистронезависимость")
    func sessionLimitMarkers() {
        #expect(WebSessionLimitLogic.isSessionLimitReached(responseText: "This conversation is getting too long."))
        #expect(WebSessionLimitLogic.isSessionLimitReached(responseText: "Try starting a new session please."))
        #expect(WebSessionLimitLogic.isSessionLimitReached(responseText: "最大 context length exceeded"))
        #expect(WebSessionLimitLogic.isSessionLimitReached(responseText: "会话过长"))
        #expect(!WebSessionLimitLogic.isSessionLimitReached(responseText: "All good, answer: 42."))
        #expect(!WebSessionLimitLogic.isSessionLimitReached(responseText: ""))
    }

    @Test("carryOverSeed: преамбула + цель + саммари")
    func carryOverCases() {
        let seed = WebSessionLimitLogic.carryOverSeed(
            systemPreamble: "PRE", goal: "Goal", recentSummary: "Summary")
        #expect(seed.contains("PRE"))
        #expect(seed.contains("Current goal: Goal"))
        #expect(seed.contains("Context so far (continue from here):\nSummary"))
        let noGoal = WebSessionLimitLogic.carryOverSeed(
            systemPreamble: "PRE", goal: "", recentSummary: "")
        #expect(noGoal == "PRE")
        let noSummary = WebSessionLimitLogic.carryOverSeed(
            systemPreamble: "PRE", goal: "G", recentSummary: "  ")
        #expect(noSummary.contains("Current goal: G"))
        // "  " — непустая строка, поэтому секция контекста добавляется.
        #expect(noSummary.contains("Context so far"))
    }

    // MARK: - split

    @Test("split: короткий промпт — один кусок")
    func splitShort() {
        #expect(WebPromptChunker.split("hello") == ["hello"])
        #expect(WebPromptChunker.split("", budget: 10) == [""])
    }

    @Test("split: длинный промпт делится по абзацам")
    func splitByParagraphs() {
        let big = String(repeating: "a", count: 100) + "\n\n" + String(repeating: "b", count: 100)
        let parts = WebPromptChunker.split(big, budget: 120)
        #expect(parts.count == 2)
        #expect(parts[0].contains("aaa"))
        #expect(parts[1].contains("bbb"))
    }

    @Test("split: код-фенс не разрывается")
    func splitKeepsFenceIntact() {
        let fence = "```swift\nlet x = 1\n```"
        let text = fence + "\n\n" + String(repeating: "c", count: 50)
        let parts = WebPromptChunker.split(text, budget: 60)
        let fencePart = parts.first { $0.contains("```swift") }
        #expect(fencePart != nil)
        #expect(fencePart?.contains("```swift\nlet x = 1\n```") == true, "фенс целиком")
    }

    @Test("split: нераскрытый фенс остаётся куском")
    func splitUnterminatedFence() {
        let text = "```python\nprint(1)\n" + String(repeating: "x", count: 50)
        let parts = WebPromptChunker.split(text, budget: 40)
        #expect(parts.count > 1)
    }

    @Test("hardSplitByLines: длинные строки режутся по байтам")
    func hardSplitLines() {
        let longLine = String(repeating: "A", count: 300)
        let parts = WebPromptChunker.hardSplitByLines(longLine, budget: 100)
        #expect(parts.count == 3)
        #expect(parts.allSatisfy { $0.utf8.count <= 100 })
        // Многобайтовые символы не рвутся.
        let cyr = String(repeating: "я", count: 200) // 2 байта на символ
        let cyrParts = WebPromptChunker.hardSplitByLines(cyr, budget: 100)
        #expect(cyrParts.allSatisfy { $0.utf8.count <= 100 })
        #expect(cyrParts.allSatisfy { $0.utf8.count % 2 == 0 })
    }

    @Test("semanticSegments: пустой текст → пусто")
    func semanticEmpty() {
        #expect(WebPromptChunker.semanticSegments("").isEmpty)
        #expect(WebPromptChunker.semanticSegments("   \n  ").isEmpty)
    }

    // MARK: - wrapForContinuation / chunkedMessages

    @Test("wrapForContinuation: один кусок не оборачивается")
    func wrapSingle() {
        #expect(WebPromptChunker.wrapForContinuation(["a"]) == ["a"])
    }

    @Test("wrapForContinuation: несколько кусков получают заголовки")
    func wrapMulti() {
        let wrapped = WebPromptChunker.wrapForContinuation(["one", "two"])
        #expect(wrapped.count == 2)
        #expect(wrapped[0].hasPrefix("[PART 1/2"))
        #expect(wrapped[1].hasPrefix("[FINAL PART 2/2"))
        #expect(wrapped[0].contains("one"))
        #expect(wrapped[1].contains("two"))
    }

    @Test("chunkedMessages: в пределах бюджета — один кусок")
    func chunkedSingle() {
        #expect(WebPromptChunker.chunkedMessages("short").count == 1)
    }

    @Test("chunkedMessages: большой промпт разбивается с протоколом продолжения")
    func chunkedMulti() {
        let big = String(repeating: "A", count: 10_000)
        let parts = WebPromptChunker.chunkedMessages(big)
        #expect(parts.count > 1)
        #expect(parts.last?.hasPrefix("[FINAL PART") == true)
        // Каждый кусок в пределах бюджета (3800 с учётом заголовка).
        for part in parts {
            #expect(part.utf8.count <= WebPromptChunker.defaultBudget + 80)
        }
    }

    @Test("split: сегмент ровно на бюджет не даёт пустого первого куска (F44)")
    func noEmptyChunkForBudgetSizedSegment() {
        let budget = 100
        let first = String(repeating: "a", count: budget - 1)
        let second = String(repeating: "b", count: 50)
        let parts = WebPromptChunker.split(first + "\n\n" + second, budget: budget)
        #expect(parts == [first, second])
        #expect(!parts.contains { $0.isEmpty })
    }
}
