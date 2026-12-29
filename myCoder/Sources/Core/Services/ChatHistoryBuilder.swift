import Foundation

/// Builds conversation history for stateless HTTP chat providers so local /
/// custom / web models actually see prior turns (audit P1/P2/P3). Pure and
/// testable — the view adapts its `Message` list into simple role/content
/// tuples and passes them here.
package enum ChatHistoryBuilder {
    package struct Turn: Equatable, Sendable {
        /// Host provenance for the explicitly bounded nonordinary handoff.
        /// Marked material cannot enter a raw historical conversation.
        package enum Evidence: Equatable, Sendable {
            case dialogue
            case interruptedProjectRequest
            case interruptedProjectDraft
        }

        package let evidence: Evidence
        package let role: String       // "user" | "assistant" | "system"
        package let content: String
        package let isFinished: Bool

        package init(role: String, content: String, isFinished: Bool, evidence: Evidence = .dialogue) {
            self.evidence = evidence
            self.role = role
            self.content = content
            self.isFinished = isFinished
        }
    }

    /// Convert prior turns into DirectChatMessages, keeping only finished,
    /// non-empty user/assistant turns, dropping the trailing in-flight
    /// assistant placeholder, and capping to the last `maxTurns` messages.
    /// - Input: `turns` — [Turn], `maxTurns` — Int
    /// - Output: [DirectChatMessage]
    /// - What: Convert prior turns into DirectChatMessages, keeping only finished, non-empty user/assistant turns, dropping the trailing in-flight assistant placeholder, and capping to the last `maxTurns` messages.
    /// - Dependencies: `Turn`, `DirectChatMessage`, `TurnNoticeBuilder.isLegacyNotice`, `ConversationCompactionLogic.summaryMarker`
    package static func history(from turns: [Turn], maxTurns: Int = 20) -> [DirectChatMessage] {
        let cleaned = turns.compactMap { turn -> DirectChatMessage? in
            guard turn.evidence == .dialogue, turn.role == "user" || turn.role == "assistant" else { return nil }
            // Legacy warning notices were saved as assistant messages; they
            // are UI status, not dialogue, and must not consume the turn cap.
            guard !TurnNoticeBuilder.isLegacyNotice(role: turn.role, content: turn.content) else { return nil }
            let text = turn.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }        // skip empty streaming placeholders
            guard turn.isFinished || turn.role == "user" else { return nil }
            return DirectChatMessage(role: turn.role, content: turn.content)
        }
        // Keep the most recent maxTurns. C1: a compaction summary at the head
        // is the only copy of everything before it, so it survives the cap.
        guard cleaned.count > maxTurns else { return cleaned }
        if maxTurns > 1, let head = cleaned.first,
           head.content.hasPrefix(ConversationCompactionLogic.summaryMarker) {
            return [head] + cleaned.suffix(maxTurns - 1)
        }
        return Array(cleaned.suffix(maxTurns))
    }

    /// The full message list for a new user message: system + history + the new
    /// user text. `priorTurns` should NOT include the new user message or the
    /// empty assistant placeholder.
    /// E01: `parts` carries OpenAI-style multimodal parts (image_url…) so the
    /// direct OpenAI-compatible path receives attachments, not just text.
    /// - Input: `systemPrompt` — String?, `priorTurns` — [Turn], `userText` — String, `parts` — [MessageContentPart]?, `maxTurns` — Int
    /// - Output: [DirectChatMessage]
    /// - What: The full message list for a new user message: system + history + the new user text. `priorTurns` should NOT include the new user message or the empty assistant placeholder. E01: `parts` carries OpenAI-style multimodal parts (image_url…) so the direct OpenAI-compatible path receives attachments, not just text.
    /// - Dependencies: `Turn`, `DirectChatMessage`
    package static func messages(systemPrompt: String?,
                        priorTurns: [Turn],
                        userText: String,
                        parts: [MessageContentPart]? = nil,
                        maxTurns: Int = 20) -> [DirectChatMessage] {
        var msgs: [DirectChatMessage] = []
        if let sys = systemPrompt, !sys.isEmpty {
            msgs.append(DirectChatMessage(role: "system", content: sys))
        }
        msgs.append(contentsOf: history(from: priorTurns, maxTurns: maxTurns))
        msgs.append(DirectChatMessage(role: "user", content: userText, parts: parts))
        return msgs
    }

    /// Harness-tax C1: outgoing initial-context size in UTF-8 bytes
    /// (system + history + new user text). Text only, mirrors `messages`
    /// minus multimodal parts.
    /// - Input: `systemPrompt` — String?, `priorTurns` — [Turn], `userText` — String
    /// - Output: Int
    /// - What: Harness-tax C1: outgoing initial-context size in UTF-8 bytes (system + history + new user text). Text only, mirrors `messages` minus multimodal parts.
    /// - Dependencies: `Turn`
    package static func contextBytes(systemPrompt: String?,
                             priorTurns: [Turn],
                             userText: String) -> Int {
        var total = 0
        if let sys = systemPrompt, !sys.isEmpty {
            total += sys.utf8.count
        }
        total += history(from: priorTurns).reduce(0) { $0 + $1.content.utf8.count }
        total += userText.utf8.count
        return total
    }
}
