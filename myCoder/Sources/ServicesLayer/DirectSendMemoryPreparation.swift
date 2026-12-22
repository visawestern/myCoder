import Foundation
import MyCoderCore
import MyCoderStorage

/// Reads and mines the memory for a direct turn in its owning window's database.
@MainActor
package enum DirectSendMemoryPreparation {
    package struct Outcome: Sendable {
        package let chunks: [ProjectMemoryChunk]
        package let warning: String?
        package let journalResult: String
        package let journalStatus: ContextAssemblyLogLogic.Status
    }

    /// - Input: captured project/chat and database; a fresh view of the chat's feed.
    /// - Output: chunks, an optional warning and the matching journal result.
    /// - What: loads project memory, then mines the owning chat's saved tail plus unsaved visible rows.
    /// - Dependencies: `WindowChatHistory`, `ProjectMemoryStore`, `ProjectMemoryExtraction`.
    package static func collect(
        projectPath: String,
        sessionID: String?,
        database: DatabaseBridge,
        visibleMessages: () -> [Message]
    ) async -> Outcome {
        let home = database.projectHomeDirectory
        var chunks: [ProjectMemoryChunk]
        do {
            chunks = try await Task.detached(priority: .utility) {
                guard !projectPath.isEmpty else { return [ProjectMemoryChunk]() }
                let manager = try ProjectDatabaseManager.manager(forProjectPath: projectPath, homeDirectory: home)
                return try manager.makeMemoryStore().all()
            }.value
        } catch {
            let reason = L.t(AppLocalizationKey.locMemoryLoadFailed)
            return Outcome(
                chunks: [], warning: reason,
                journalResult: ContextActionText.memoryResult(
                    failed: true, failureReason: reason, chunks: 0, mined: 0),
                journalStatus: .warning)
        }

        var warning: String?
        var minedCount = 0
        if let sessionID {
            // Read the live feed after opening the DB, as before. The persisted
            // tail takes precedence for IDs present in both sources.
            let feed = ProjectMemoryExtraction.sourceMessages(from: visibleMessages())
            let history = WindowChatHistory(database: database)
            do {
                let added = try await Task.detached(priority: .utility) {
                    let tail = ProjectMemoryExtraction.sourceMessages(
                        from: history.tail(sessionID: sessionID, take: 200))
                    let tailIDs = Set(tail.map(\.id))
                    let combined = tail + feed.filter { !tailIDs.contains($0.id) }
                    let manager = try ProjectDatabaseManager.manager(forProjectPath: projectPath, homeDirectory: home)
                    return try manager.makeMemoryStore().mineAndPersist(
                        sourceMessages: combined, projectPath: projectPath)
                }.value
                minedCount = added.count
                chunks.append(contentsOf: added)
            } catch {
                warning = L.t(AppLocalizationKey.locMemoryFailed)
            }
        }

        return Outcome(
            chunks: chunks, warning: warning,
            journalResult: ContextActionText.memoryResult(
                failed: false, failureReason: "", chunks: chunks.count, mined: minedCount),
            journalStatus: .done)
    }
}
