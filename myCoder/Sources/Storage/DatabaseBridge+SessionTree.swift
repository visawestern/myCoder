import Foundation
import MyCoderCore

/// Session-tree reads: one project read is split into top-level chats and
//  sub-agent children grouped by their parent. Children never become sidebar
/// rows of their own.
extension DatabaseBridge {

    package typealias SessionTreeSnapshot = (roots: [ChatSession], childrenByParentID: [String: [ChatSession]])

    /// - Input: projectId
    /// - Output: roots + children by parent
    /// - What: one project read split into a chat tree
    /// - Dependencies: DatabaseManager.getSessionsByProject, sessionTree
    package func loadSessionTree(projectId: String) -> SessionTreeSnapshot {
        readProjectSessionTree(projectId: projectId) ?? ([], [:])
    }

    /// - Input: project ID or path.
    /// - Output: a full tree or nil if unavailable.
    /// - What: distinguishes an empty tree from a failed read for the startup cache.
    /// - Dependencies: readProjectSessionTreeThrowing, AppLog.
    package func readProjectSessionTree(projectId: String) -> SessionTreeSnapshot? {
        do {
            return try readProjectSessionTreeThrowing(projectId: projectId)
        } catch {
           AppLog.append("❌ Failed to load the session tree from the program database: \(error)")
            return nil
        }
    }

    /// - Input: project ID or path.
    /// - Output: a successful tree (possibly empty); nil only for an empty project path.
    /// - What: reads the project rows once and propagates a row-read error to its caller.
    /// - Dependencies: DatabaseManager.getSessionsByProject, sessionTree.
    package func readProjectSessionTreeThrowing(projectId: String) throws -> SessionTreeSnapshot? {
        let normalizedProjectPath = ChatSession.normalizedPath(projectId)
        guard !normalizedProjectPath.isEmpty else { return nil }
        let records = try db.getSessionsByProject(
            projectId: normalizedProjectPath,
            includeArchived: false
        )
        return sessionTree(from: records)
    }

    /// Same split as `loadSessionTree(projectId:)` for chats without a project.
    /// - Input: none
    /// - Output: roots + children by parent
    /// - What: same split for chats without a project
    /// - Dependencies: DatabaseManager.getAllSessionsAcrossProjects, sessionTree
    package func loadStandaloneSessionTree()
        -> (roots: [ChatSession], childrenByParentID: [String: [ChatSession]]) {
        let records = AppLog.attempt("Load standalone chat tree") {
            try db.getAllSessionsAcrossProjects()
        } ?? []
        let standalone = records.filter {
            $0.projectId == ChatSession.standaloneProjectKey && !$0.isArchived
        }
        return sessionTree(from: standalone)
    }

    /// - Input: session records
    /// - Output: roots + children by parent
    /// - What: partitions records by parentSessionId
    /// - Dependencies: chatSession
    private func sessionTree(from records: [SessionRecord])
        -> (roots: [ChatSession], childrenByParentID: [String: [ChatSession]]) {
        var roots: [ChatSession] = []
        var children: [String: [ChatSession]] = [:]
        for record in records {
            if let parentID = record.parentSessionId, !parentID.isEmpty {
                children[parentID, default: []].append(chatSession(from: record, includeGoal: false))
            } else {
                roots.append(chatSession(from: record, includeGoal: true))
            }
        }
        return (roots, children)
    }

    /// One database row → in-memory chat. `includeGoal` is false for
    /// sub-agent children: their transcript has no goal of its own and a
    /// per-row goal query would be wasted work. Internal (not private):
    /// `DatabaseBridge.swift` maps its own session lists with it.
    /// - Input: record, includeGoal, directoryOverride
    /// - Output: ChatSession
    /// - What: maps one database row
    /// - Dependencies: DatabaseManager.getSessionGoal
    package func chatSession(from record: SessionRecord, includeGoal: Bool,
                     directoryOverride: String? = nil) -> ChatSession {
        ChatSession(
            id: record.id,
            title: record.title,
            createdAt: record.createdAt,
            updatedAt: record.updatedAt,
            directory: directoryOverride ?? record.directory,
            branch: record.branch,
            gitSummary: nil,
            sessionGoal: includeGoal ? goal(of: record.id) : nil,
            modelID: record.modelId,
            providerID: record.providerId,
            parentSessionID: record.parentSessionId,
            subagentStatus: record.subagentStatus, contextModeRaw: record.contextMode
        )
    }

    /// Цель чата из базы; ошибка чтения уходит в лог, а не превращается молча в «нет цели».
    ///
    /// - Input: `sessionID` — номер чата.
    /// - Output: цель или nil (нет цели либо ошибка чтения).
    /// - What: читает цель через `AppLog.attempt`.
    /// - Dependencies: `DatabaseManager.getSessionGoal`, `AppLog.attempt`.
    private func goal(of sessionID: String) -> String? {
        AppLog.attempt("Read goal of chat \(sessionID)") {
            try db.getSessionGoal(sessionId: sessionID)
        } ?? nil
    }
}
