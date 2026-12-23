import Foundation

/// Counts only committed scope results. One failed scope does not roll back
/// previous successful scopes, even when both use the same SQLite file.
package struct BulkChatDeletionSummary: Equatable, Sendable {
    package private(set) var committedChats = 0
    package private(set) var failedScopes = 0

    package init() {}

    /// - Input: one global or project-scope transactional delete.
    /// - Output: none; updates the user-visible outcome.
    /// - What: adds its committed count or records a failure, never both.
    /// - Dependencies: the scope operation's commit-or-throw contract.
    package mutating func attempt(_ operation: () throws -> Int) {
        do {
            committedChats += try operation()
        } catch {
            failedScopes += 1
        }
    }

    /// - Input: the storage settings' selected language.
    /// - Output: committed count and, on failure, the number of unaffected failed sections.
    /// - What: distinguishes zero matching chats, a partial result and a complete failure.
    /// - Dependencies: AppLocalization.
    package func statusText(language: AppLanguage) -> String {
        let count = AppLocalization.string(.locStorageBulkDeletedChats, language: language)
            .replacingOccurrences(of: "{0}", with: String(committedChats))
        guard failedScopes > 0 else { return count }
        let failed = AppLocalization.string(.locStorageBulkDeleteFailedScopes, language: language)
            .replacingOccurrences(of: "{0}", with: String(failedScopes))
        return count + "\n" + failed
    }
}
