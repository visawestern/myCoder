import Synchronization
import Testing
import Foundation
@testable import MyCoderCore

/// Compaction keeps the conversation usable inside a smaller window: earlier
/// turns are replaced for the model by one factual summary, while the user
/// still sees the full chat.
@Suite("Conversation compaction")
struct ConversationCompactionLogicTests {

    private func message(_ role: MessageRole, _ content: String) -> Message {
        Message(role: role, content: content, isFinished: true)
    }

    private func conversation(_ count: Int) -> [Message] {
        (0..<count).map { i in
            message(i % 2 == 0 ? .user : .assistant, "turn \(i) payload")
        }
    }

    @Test func cannotCompactTinyConversation() {
        #expect(ConversationCompactionLogic.plan(messages: []) == nil)
        #expect(ConversationCompactionLogic.plan(messages: conversation(1)) == nil)
    }

    @Test func planSummarizesWholeModelHistory() {
        let plan = ConversationCompactionLogic.plan(messages: conversation(20))
        #expect(plan?.toSummarize.count == 20)
    }

    @Test func summaryMarkerIsDetectableAndSystemScoped() {
        let summary = ConversationCompactionLogic.summaryMessage(summary: "- user wants X")
        #expect(summary.role == .system)
        #expect(ConversationCompactionLogic.isSummary(summary))
        #expect(summary.content.contains("- user wants X"))
    }

    @Test func historyForModelStartsAtLastSummary() {
        let summary = ConversationCompactionLogic.summaryMessage(summary: "- prior work")
        let messages = [
            message(.user, "old question"),
            message(.assistant, "old answer"),
            summary,
            message(.user, "new question"),
            message(.assistant, "new answer"),
        ]
        let history = ConversationCompactionLogic.historyForModel(messages)
        #expect(history.count == 3)
        #expect(history.first.map(ConversationCompactionLogic.isSummary) == true)
        #expect(history.last?.content == "new answer")
    }

    @Test func historyWithoutSummaryIsUnchanged() {
        let messages = conversation(4)
        #expect(ConversationCompactionLogic.historyForModel(messages).count == 4)
    }

    @Test func recompactionIgnoresPreSummaryTurns() {
        let summary = ConversationCompactionLogic.summaryMessage(summary: "- prior")
        var messages: [Message] = [message(.user, "ancient"), summary]
        messages += conversation(12)
        let plan = ConversationCompactionLogic.plan(messages: messages)
        #expect(plan?.toSummarize.count == 13)
        #expect(plan?.toSummarize.contains(where: { $0.content == "ancient" }) == false)
        #expect(plan?.toSummarize.contains(where: ConversationCompactionLogic.isSummary) == true)
    }

    @Test func transcriptLabelsRolesAndKeepsNewestWhenCapped() {
        let messages = [
            message(.user, "OLDEST-MARKER " + String(repeating: "x", count: 100)),
            message(.assistant, "middle " + String(repeating: "y", count: 100)),
            message(.user, "NEWEST-MARKER"),
        ]
        let transcript = ConversationCompactionLogic.transcript(messages: messages, maxCharacters: 160)
        #expect(transcript.contains("NEWEST-MARKER"))
        #expect(!transcript.contains("OLDEST-MARKER"))
        #expect(transcript.contains("user:"))
        #expect(transcript.contains("assistant:"))
    }

    @Test func promptDemandsFactsWithoutInvention() {
        let prompt = ConversationCompactionLogic.summaryPrompt(
            messages: [message(.user, "fix the login bug")], maxCharacters: 10_000
        )
        #expect(prompt.lowercased().contains("do not invent"))
        #expect(prompt.contains("fix the login bug"))
        #expect(prompt.lowercased().contains("files"))
        #expect(prompt.lowercased().contains("next steps"))
    }

    @Test func summarizerRejectsEmptyTransportOutput() async {
        let summarizer = ConversationSummarizer(transport: { _ in "   " })
        await #expect(throws: ConversationSummarizerError.emptySummary) {
            _ = try await summarizer.summarize(messages: conversation(20))
        }
    }

    @Test func summarizerThrowsWhenNothingToCompact() async {
        let summarizer = ConversationSummarizer(transport: { _ in "unused" })
        await #expect(throws: ConversationSummarizerError.nothingToCompact) {
            _ = try await summarizer.summarize(messages: [])
        }
    }

    @Test func summarizerSendsPromptAndTrimsResult() async throws {
        let summarizer = ConversationSummarizer(transport: { prompt in
            #expect(prompt.contains("turn 0 payload"))
            return "  - summary line  \n"
        })
        let summary = try await summarizer.summarize(messages: conversation(20))
        #expect(summary == "- summary line")
    }

    @Test("Точечный контекст отключает автоматическую компакцию")
    func pointContextDisablesAutoCompaction() {
        let over = ContextUsage(usedTokens: 99_000, limitTokens: 100_000)
        #expect(ConversationCompactionLogic.shouldAutoCompact(
            isPointContextEnabled: false, usage: over))
        #expect(!ConversationCompactionLogic.shouldAutoCompact(
            isPointContextEnabled: true, usage: over))

        let under = ContextUsage(usedTokens: 50_000, limitTokens: 100_000)
        #expect(!ConversationCompactionLogic.shouldAutoCompact(
            isPointContextEnabled: false, usage: under))
    }

    @Test("Бюджет транскрипта растёт вместе с окном целевой модели")
    func summaryTranscriptBudgetFitsTheTargetWindow() {
        // An 8k model must not receive the default 48k-character transcript:
        // the request would not fit its window at all.
        let small = ConversationCompactionLogic.summaryTranscriptTokenBudget(
            contextWindowTokens: 8_192)
        #expect(small < 12_000)
        #expect(small >= 500)

        // An unknown window keeps the default budget.
        #expect(ConversationCompactionLogic.summaryTranscriptTokenBudget(
            contextWindowTokens: 0) == 12_000)

        // A huge window gets a huge transcript budget: a 425k-token history
        // must not be silently reduced to the newest 48k characters.
        let huge = ConversationCompactionLogic.summaryTranscriptTokenBudget(
            contextWindowTokens: 1_000_000)
        #expect(huge > 48_000 / 4)
        #expect(huge == 500_000)
    }

    @Test("Транскрипт честно сообщает, сколько сообщений попало в бюджет")
    func transcriptSelectionReportsCoverage() {
        let messages = (0..<40).map { index in
            message(index % 2 == 0 ? .user : .assistant,
                    String(repeating: "x", count: 400) + " turn \(index) payload")
        }
        let selection = ConversationCompactionLogic.transcriptSelection(
            messages: messages, maxTokens: 120)
        #expect(selection.includedCount + selection.omittedCount == messages.count)
        #expect(selection.includedCount > 0)
        #expect(selection.omittedCount > 0)
        #expect(selection.text.contains("turn 39 payload"))
        #expect(!selection.text.contains("turn 0 payload"))
    }

    @Test("Суммаризатор режет транскрипт по заданному бюджету")
    func summarizerBoundsTheTranscriptByTheRequestedBudget() async throws {
        let captured = Mutex("")
        let summarizer = ConversationSummarizer(transport: { prompt in
            captured.withLock { $0 = prompt }
            return "- summary"
        })
        let messages = (0..<40).map { index in
            message(index % 2 == 0 ? .user : .assistant,
                    String(repeating: "x", count: 400) + " turn \(index) payload")
        }
        _ = try await summarizer.summarize(messages: messages, maxCharacters: 1_000)

        // The newest turn survives, the oldest ones do not.
        let recorded = captured.withLock { $0 }
        #expect(recorded.contains("turn 39 payload"))
        #expect(!recorded.contains("turn 0 payload"))
        // The transcript is bounded; the rest of the prompt is the fixed
        // instruction block.
        #expect(recorded.count < 5_000)
    }
}
