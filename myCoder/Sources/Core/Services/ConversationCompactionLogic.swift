import Foundation

/// Conversation compaction: earlier turns are replaced for the MODEL by one
/// factual summary message, while the user keeps the full visible chat.
///
/// The summary is persisted as a real `system` message (DB + feed), so it
/// survives relaunch and re-compaction can merge an older summary instead of
/// rescanning turns that were already dropped.
package enum ConversationCompactionLogic {
    /// Prefix that marks a persisted compaction summary. Kept stable: it is
    /// how `historyForModel` finds the newest cut point after reload.
    package static let summaryMarker = "[Conversation summary]"

    /// A compaction replaces the whole model-bound history with one summary
    /// message appended at the END of the feed. That keeps DB ordering intact
    /// (rows sort by creation time) — a mid-feed insert would reload *after*
    /// the recent turns and drop them from the model history.
    package struct Plan {
        package let toSummarize: [Message]

        package init(toSummarize: [Message]) {
            self.toSummarize = toSummarize
        }
    }

    /// - Input: `message`.
    /// - Output: true, если это system-сообщение с маркером сводки.
    /// - What: проверяет роль и префикс.
    /// - Dependencies: `summaryMarker`.
    package static func isSummary(_ message: Message) -> Bool {
        message.role == .system && message.content.hasPrefix(summaryMarker)
    }

    /// Сводку отдать модели как реплику диалога.
    ///
    /// - Input: сообщение истории.
    /// - Output: сводка — `.user`-сообщение с тем же id и текстом; любое
    ///   другое сообщение без изменений.
    /// - What: C1 (ревью 2026-12-13). Сводка хранится как `.system`, а все
    ///   сборщики истории для модели (`DirectHistorySelectionLogic.priorTurns`,
    ///   `ChatHistoryBuilder.history`, секция «История чата») берут только
    ///   user/assistant. После любого сжатия модель получала заметку
    ///   «Context compacted» и ходы после неё, а саму сводку — никогда.
    /// - Dependencies: `isSummary`.
    package static func dialogueMessage(_ message: Message) -> Message {
        guard isSummary(message) else { return message }
        return Message(id: message.id, role: .user, content: message.content,
                       isFinished: true, timestamp: message.timestamp)
    }

    /// Model-bound history: everything before the newest summary is dropped.
    /// - Input: `messages` — [Message]
    /// - Output: [Message]
    /// - What: Model-bound history: everything before the newest summary is dropped.
    /// - Dependencies: `Message`
    package static func historyForModel(_ messages: [Message]) -> [Message] {
        guard let index = messages.lastIndex(where: isSummary) else { return messages }
        return Array(messages[index...])
    }

    /// Everything the model would otherwise receive — or nil when a summary
    /// would not preserve any actual dialogue.
    /// - Input: `messages` — [Message]
    /// - Output: Plan?
    /// - What: Everything the model would otherwise receive — or nil when a summary would not preserve any actual dialogue.
    /// - Dependencies: `Message`, `Plan`
    package static func plan(messages: [Message]) -> Plan? {
        let history = historyForModel(messages)
        guard history.count >= 2 else { return nil }
        guard history.contains(where: { $0.role == .user || $0.role == .assistant }) else {
            return nil
        }
        return Plan(toSummarize: history)
    }

    /// - Input: `summary`.
    /// - Output: готовое system-сообщение со сводкой.
    /// - What: добавляет маркер и помечает finished.
    /// - Dependencies: `Message`, `summaryMarker`.
    package static func summaryMessage(summary: String) -> Message {
        Message(
            role: .system,
            content: "\(summaryMarker)\n\(summary)",
            isFinished: true
        )
    }

    /// Plain transcript for the summarizer. Keeps the NEWEST lines when the
    /// budget is exceeded (recent context matters more) and says so explicitly
    /// so the model does not assume the omitted part was empty.
    ///
    /// The budget is measured in TOKENS with the same estimator the context
    /// badge uses. The old character budget capped every model at 48k
    /// characters, so a 1M-window model summarized a 425k-token chat from the
    /// newest ~12k tokens and lost the rest (owner report 2026-12-03).
    package struct TranscriptSelection: Equatable {
        package let text: String
        package let includedCount: Int
        package let omittedCount: Int

        package init(text: String, includedCount: Int, omittedCount: Int) {
            self.text = text
            self.includedCount = includedCount
            self.omittedCount = omittedCount
        }
    }

    /// - Input: сообщения и лимит токенов.
    /// - Output: выбранные строки транскрипта и признак усечения.
    /// - What: идёт по сообщениям, считает бюджет и обрезает.
    /// - Dependencies: `TranscriptSelection`, `Message`.
    package static func transcriptSelection(messages: [Message],
                                    maxTokens: Int) -> TranscriptSelection {
        var lines: [String] = []
        for message in messages {
            let role: String
            switch message.role {
            case .user: role = "user"
            case .assistant: role = "assistant"
            case .system: role = "system"
            }
            var body = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty { body = "(empty)" }
            lines.append("\(role): \(body)")
        }

        var selected: [String] = []
        var total = 0
        for line in lines.reversed() {
            let cost = ContextUsageLogic.estimateTokens(line) + 1
            if total + cost > maxTokens, !selected.isEmpty { break }
            selected.append(line)
            total += cost
        }
        selected.reverse()
        let omitted = lines.count - selected.count
        let prefix = omitted > 0 ? "[... \(omitted) earlier messages omitted for length]\n" : ""
        return TranscriptSelection(
            text: prefix + selected.joined(separator: "\n"),
            includedCount: selected.count,
            omittedCount: omitted
        )
    }

    /// Character-budget wrapper for callers/tests that still measure in
    /// characters. Production uses `transcriptSelection(maxTokens:)`.
    /// - Input: `messages` — [Message], `maxCharacters` — Int
    /// - Output: String
    /// - What: Character-budget wrapper for callers/tests that still measure in characters. Production uses `transcriptSelection(maxTokens:)`.
    /// - Dependencies: `Message`, `ContextUsageLogic.estimateTokens`
    package static func transcript(messages: [Message], maxCharacters: Int = 48_000) -> String {
        transcriptSelection(
            messages: messages,
            maxTokens: ContextUsageLogic.estimateTokens(characters: maxCharacters)
        ).text
    }

    /// - Input: сообщения и лимит токенов.
    /// - Output: промпт структурной сводки.
    /// - What: делегирует `HarnessPromptQuality.structuralSummaryPrompt`.
    /// - Dependencies: `HarnessPromptQuality`.
    package static func summaryPrompt(messages: [Message], maxTokens: Int) -> String {
        HarnessPromptQuality.structuralSummaryPrompt(messages: messages, maxTokens: maxTokens)
    }

    /// - Input: сообщения и лимит символов.
    /// - Output: промпт структурной сводки.
    /// - What: переводит символы в токены и делегирует.
    /// - Dependencies: `ContextUsageLogic.estimateTokens`.
    package static func summaryPrompt(messages: [Message], maxCharacters: Int = 48_000) -> String {
        summaryPrompt(
            messages: messages,
            maxTokens: ContextUsageLogic.estimateTokens(characters: maxCharacters)
        )
    }

    /// Smallest transcript worth sending — below this the summary request
    /// cannot carry any real context.
    package static let minimumSummaryTranscriptTokens = 500

    /// Transcript budget when the model window is unknown.
    package static let defaultSummaryTranscriptTokens = 12_000

    /// Upper bound for one summary request. Even a 1M-window model does not
    /// need more than half a million transcript tokens: the summary answer
    /// and the prompt still have to fit, and beyond this the request becomes
    /// slower than the compaction is worth.
    package static let maximumSummaryTranscriptTokens = 500_000

    /// Time budget for one summarization request.
    ///
    /// The transcript is large (tens of thousands of characters), so a finite
    /// chat timeout is not enough — the request was killed before the model
    /// answered (verified live). The compaction is a background action the
    /// user watches and can stop, so it waits for the server too.
    package static let summaryRequestTimeout: TimeInterval = ChatNetworkTimeouts.noTimeout

    /// How many TOKENS of transcript fit into a model window.
    ///
    /// The summary request goes to the model that will continue the chat, so
    /// the transcript must fit into ITS window. Half of the window is reserved
    /// for the transcript; the rest is the prompt, the answer and the
    /// provider's own overhead. The budget scales with the window instead of
    /// being capped at 48k characters — a large model must see the whole chat
    /// it is compacting (owner report 2026-12-03).
    ///
    /// An unknown window (0) keeps the default budget.
    /// - Input: `contextWindowTokens` — Int, `defaultTokens` — Int
    /// - Output: Int
    /// - What: How many TOKENS of transcript fit into a model window.
    /// - Dependencies: нет
    package static func summaryTranscriptTokenBudget(
        contextWindowTokens: Int,
        defaultTokens: Int = defaultSummaryTranscriptTokens
    ) -> Int {
        guard contextWindowTokens > 0 else { return defaultTokens }
        let tokens = contextWindowTokens / 2
        return max(minimumSummaryTranscriptTokens,
                   min(maximumSummaryTranscriptTokens, tokens))
    }

    /// Whether the automatic compaction should run before a send.
    ///
    /// Point context compiles a fresh, task-scoped pack for every turn and
    /// never drags the raw chat transcript along. There is nothing to compact
    /// in that mode — running the summarizer would replace the full visible
    /// history with a lossy summary for no reason (owner report 2026-12-03).
    /// - Input: `isPointContextEnabled` — Bool, `usage` — ContextUsage
    /// - Output: Bool
    /// - What: Whether the automatic compaction should run before a send.
    /// - Dependencies: `ContextUsage`, `ContextUsageLogic.shouldCompact`
    package static func shouldAutoCompact(isPointContextEnabled: Bool,
                                  usage: ContextUsage) -> Bool {
        guard !isPointContextEnabled else { return false }
        return ContextUsageLogic.shouldCompact(usage)
    }
}

package enum ConversationSummarizerError: LocalizedError, Equatable {
    case nothingToCompact
    case emptySummary

    package var errorDescription: String? {
        switch self {
        case .nothingToCompact:
            return "The conversation is still short — nothing to compact yet."
        case .emptySummary:
            return "The model returned an empty summary; the context was left unchanged."
        }
    }
}

/// Result of one compaction attempt.
///
/// The outcome is a value, not a chat message: the panel turns it into the
/// visible notice, and the model-switch flow decides from it whether the
/// history was touched. `.cancelled` means the history is EXACTLY as it was —
/// a stopped compaction never appends anything.
package enum ConversationCompactionOutcome: Equatable {
    /// The summary (and the human-readable note) were appended to the feed.
    case compacted(summaryMessageID: String, noticeMessageID: String, beforeTokens: Int, afterTokens: Int)
    /// The user stopped the compaction; nothing was appended.
    case cancelled
    /// The summarizer failed; nothing was appended.
    case failed(String)
    /// This provider keeps the history on the server, so a local summary
    /// would not shrink it.
    case unsupported(String)
    /// There was nothing worth compacting.
    case nothingToCompact
}

/// Runs one summarization turn through an injected transport. Keeping the
/// transport a closure makes the service testable without network access and
/// lets the UI supply the route-specific client (direct OpenAI-compatible,
/// OpenCode serve).
package struct ConversationSummarizer {
    package typealias Transport = (String) async throws -> String

    package let transport: Transport

    package init(transport: @escaping Transport) {
        self.transport = transport
    }

    /// Summarize the conversation.
    ///
    /// `maxTokens` bounds the transcript that goes into the request: the
    /// caller knows the window of the model that will continue the chat, and
    /// a transcript that does not fit that window would be rejected.
    /// - Input: `messages` — [Message], `maxTokens` — Int
    /// - Output: String
    /// - What: Summarize the conversation.
    /// - Dependencies: `Message`, `ConversationCompactionLogic.plan`, `ConversationSummarizerError.nothingToCompact`, `ConversationCompactionLogic.summaryPrompt`, `ConversationSummarizerError.emptySummary`
    package func summarize(messages: [Message], maxTokens: Int) async throws -> String {
        // A compaction the user stopped must never produce a summary: the
        // history has to stay exactly as it was.
        try Task.checkCancellation()
        guard let plan = ConversationCompactionLogic.plan(messages: messages) else {
            throw ConversationSummarizerError.nothingToCompact
        }
        let prompt = ConversationCompactionLogic.summaryPrompt(
            messages: plan.toSummarize,
            maxTokens: maxTokens
        )
        let raw: String
        do {
            raw = try await transport(prompt)
        } catch {
            // A cancelled request fails with a transport error (the socket was
            // closed). The user stopped it on purpose — report the stop, not
            // the network noise.
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ConversationSummarizerError.emptySummary }
        return trimmed
    }

    /// Character-budget wrapper kept for existing callers/tests.
    /// - Input: `messages` — [Message], `maxCharacters` — Int
    /// - Output: String
    /// - What: Character-budget wrapper kept for existing callers/tests.
    /// - Dependencies: `Message`, `ContextUsageLogic.estimateTokens`
    package func summarize(messages: [Message], maxCharacters: Int = 48_000) async throws -> String {
        try await summarize(
            messages: messages,
            maxTokens: ContextUsageLogic.estimateTokens(characters: maxCharacters)
        )
    }
}
