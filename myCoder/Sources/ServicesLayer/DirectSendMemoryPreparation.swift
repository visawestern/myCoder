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
        excludingUserID: String? = nil,
        generation: DatabaseStartupReadReceipt? = nil,
        preparedStorage: OrdinaryStoredHistoryScope? = nil,
        visibleMessages: () -> [Message]
    ) async -> Outcome {
        let home = database.projectHomeDirectory
        var chunks: [ProjectMemoryChunk] = []
        do {
            try await Task.detached(priority: .utility) {
                guard !projectPath.isEmpty, let sessionID,
                      database.sessionDirectory(forSessionID: sessionID)?.utf8.elementsEqual(projectPath.utf8) == true
                else { throw DatabaseError.invalidData }
                if let preparedStorage {
                    guard preparedStorage.owner.sessionID.utf8.elementsEqual(sessionID.utf8),
                          preparedStorage.owner.storedDirectory.utf8.elementsEqual(projectPath.utf8)
                    else { throw DatabaseError.invalidData }
                    try database.db.requirePreparedDirectProjectMemory(preparedStorage)
                } else {
                    // Isolated legacy/manual previews may have a separate store.
                    // Saved outgoing project turns always carry the admitted scope.
                    _ = try ProjectDatabaseManager.manager(forProjectPath: projectPath, homeDirectory: home)
                }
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
                let result = try await Task.detached(priority: .utility) {
                    let allowed: Set<Data>?
                    if let generation {
                        guard let excludingUserID, let scope = PassiveRecordedFileJournalScope(sessionID: sessionID,
                            projectRoot: projectPath, workspaceRoot: projectPath),
                            let ids = try database.db.earlierPointMemoryIDs(scope: scope, generation: generation,
                                userID: excludingUserID) else { throw DatabaseError.invalidData }
                        allowed = ids
                    } else {
                        allowed = nil
                    }
                    let tail = ProjectMemoryExtraction.sourceMessages(
                        from: history.tail(sessionID: sessionID, take: 200))
                    let tailIDs = Set(tail.map { Data($0.id.utf8) })
                    let combined = tail + feed.filter { !tailIDs.contains(Data($0.id.utf8)) }
                    let sources = combined.filter { row in
                        excludingUserID?.utf8.elementsEqual(row.id.utf8) != true
                            && (allowed?.contains(Data(row.id.utf8)) ?? true)
                    }
                    if let generation, generation != database.db.startupReadReceipt { throw DatabaseError.invalidData }
                    if let preparedStorage {
                        return try database.db.collectPreparedDirectProjectMemory(sources, scope: preparedStorage)
                    }
                    let manager = try ProjectDatabaseManager.manager(forProjectPath: projectPath, homeDirectory: home)
                    return try manager.makeMemoryStore().collectChatMemory(sources, project: projectPath, session: sessionID)
                }.value
                chunks = result.0
                minedCount = result.1
            } catch {
                warning = L.t(AppLocalizationKey.locMemoryFailed)
            }
        }

        return Outcome(
            chunks: chunks, warning: warning,
            journalResult: ContextActionText.memoryResult(
                failed: warning != nil, failureReason: warning ?? "", chunks: chunks.count, mined: minedCount),
            journalStatus: warning == nil ? .done : .warning)
    }
}
