import Foundation
import MyCoderCore

/// Shared post-admission execution for the visible summary and compaction actions.
/// A caller supplies the already selected transport, budget, and exact owner
/// check. No model, account, tool, route configuration, or storage is resolved here.
package enum ConversationCommandExecution {
    package enum SummaryOutcome: Equatable {
        case summarized
        case emptyHistory
        case cancelled
        case failed(String)
    }

    /// - Input: the already resolved route and routing mode.
    /// - Output: whether local history is owned by the caller's existing route.
    /// - What: preserve the existing direct/per-role compaction admission.
    /// - Dependencies: SendRoute.
    package static func supportsLocalHistory(route: SendRoute, perRole: Bool) -> Bool {
        if perRole { return true }
        if case .openAICompatible = route { return true }
        return false
    }

    /// - Input: captured history, budget, transport, owner check and existing append.
    /// - Output: plain-summary outcome; never a compaction marker.
    /// - What: require the owner before and after transport; append only on success.
    /// - Dependencies: ConversationCompactionLogic, ConversationSummarizer, SecretRedactor.
    @MainActor
    package static func summarize(history: [Message], maxTokens: Int,
                                  transport: ConversationSummarizer.Transport,
                                  ownerIsCurrent: @MainActor () -> Bool,
                                  append: @MainActor (Message) -> Void) async -> SummaryOutcome {
        guard !history.isEmpty else { return .emptyHistory }
        guard !Task.isCancelled, ownerIsCurrent() else { return .cancelled }
        let prompt = ConversationCompactionLogic.summaryPrompt(messages: history, maxTokens: maxTokens)
        do {
            let text = try await transport(prompt).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !Task.isCancelled, ownerIsCurrent() else { return .cancelled }
            guard !text.isEmpty else { throw ConversationSummarizerError.emptySummary }
            append(Message(role: .assistant, content: text, isFinished: true))
            return .summarized
        } catch {
            guard !Task.isCancelled, ownerIsCurrent() else { return .cancelled }
            return .failed(SecretRedactor.redact(error.localizedDescription))
        }
    }

    /// - Input: captured model history, reason, budget, chosen transport and current owner.
    /// - Output: compaction outcome and exact IDs of its two existing appended messages.
    /// - What: stage the original summary and note before the final owner/cancellation gate.
    /// - Dependencies: ContextBudgetLogic, ConversationSummarizer, ConversationCompactionLogic.
    @MainActor
    package static func compact(history: [Message], reason: String, maxTokens: Int,
                                transport: @escaping ConversationSummarizer.Transport,
                                ownerIsCurrent: @MainActor () -> Bool,
                                append: @MainActor (Message) -> Void) async -> ConversationCompactionOutcome {
        guard !Task.isCancelled, ownerIsCurrent() else { return .cancelled }
        guard ConversationCompactionLogic.plan(messages: history) != nil else { return .nothingToCompact }
        let beforeTokens = ContextBudgetLogic.usedTokens(messages: history)
        let summarizer = ConversationSummarizer(transport: transport)
        do {
            let selection = ConversationCompactionLogic.transcriptSelection(messages: history, maxTokens: maxTokens)
            let summary = try await summarizer.summarize(messages: history, maxTokens: maxTokens)
            try Task.checkCancellation()
            let summaryMessage = ConversationCompactionLogic.summaryMessage(summary: summary)
            let afterTokens = ContextUsageLogic.estimateTokens(summary)
            let coverage = selection.omittedCount == 0
                ? "\(selection.includedCount) messages summarized"
                : "\(selection.includedCount) of \(history.count) messages summarized "
                    + "(\(selection.omittedCount) older messages were outside the summarizer budget)"
            let note = Message(
                role: .assistant,
                content: "Context compacted (\(reason)): \(coverage), ~\(ContextUsageLogic.formatTokens(beforeTokens)) → ~\(ContextUsageLogic.formatTokens(afterTokens)) tokens. The full chat stays visible; the model now continues from the summary.",
                isFinished: true
            )
            // Keep the existing two synchronous writes under the same final
            // owner receipt. No result may be published after an awaited stale turn.
            guard !Task.isCancelled, ownerIsCurrent() else { return .cancelled }
            append(summaryMessage)
            append(note)
            return .compacted(summaryMessageID: summaryMessage.id, noticeMessageID: note.id,
                              beforeTokens: beforeTokens, afterTokens: afterTokens)
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard !Task.isCancelled, ownerIsCurrent() else { return .cancelled }
            return .failed(error.localizedDescription)
        }
    }
}
