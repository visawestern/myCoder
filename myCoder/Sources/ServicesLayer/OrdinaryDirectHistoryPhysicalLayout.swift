import Foundation
import MyCoderCore

/// Keeps the owner-validated initial chronology distinct from the mutable
/// engine conversation. A later iteration may only append current-turn
/// messages; it may not shorten, reorder or substitute the retained prefix.
package struct OrdinaryDirectHistoryPhysicalLayout: Sendable {
    private let projection: OrdinaryWireHistory.ProjectedHistory

    package init(projection: OrdinaryWireHistory.ProjectedHistory) {
        self.projection = projection
    }

    /// - Input: the actual next physical request's logical messages.
    /// - Output: exact range layout, or nil if the retained prefix changed.
    /// - What: validates the complete source through the same native encoder,
    ///   including attachments, raw tool IDs/args/results and exact Unicode;
    ///   synthesized DirectChatMessage equality intentionally ignores those.
    /// - Dependencies: DirectChatClient.requestBody canonical messages encoding.
    package func layout(for messages: [DirectChatMessage]) -> OrdinaryEstimatedCompactionFallback.Layout? {
        let initial = projection.entries.map(\.message)
        guard !initial.isEmpty, messages.count >= initial.count,
              projection.priorGroups.allSatisfy({ $0.messageCount > 0 }),
              let expected = canonicalMessages(initial),
              let actual = canonicalMessages(Array(messages.prefix(initial.count))),
              actual == expected else { return nil }
        // Includes the original current user and all appended current-turn
        // calls, results, partial model rounds and host feedback.
        let trailing = messages.count - initial.count + 1
        return .init(leadingMessageCount: projection.leadingMessageCount,
                     priorGroups: projection.priorGroups, trailingMessageCount: trailing)
    }

    /// - Input: Logical provider message array.
    /// - Output: Exact encoded message bytes, nil on encoding error.
    /// - What: Compare canonical wire bytes instead of presentation equality.
    /// - Dependencies: DirectChatClient.requestBody.
    private func canonicalMessages(_ messages: [DirectChatMessage]) -> Data? {
        let body = DirectChatClient.requestBody(model: "", messages: messages)
        guard let values = body["messages"] else { return nil }
        return try? values.encoded() // best-effort: failure denies layout admission, never guesses a prefix.
    }
}
