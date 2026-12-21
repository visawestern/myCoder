import Foundation
import MyCoderCore

/// Exports and re-imports the full dialog + request history of a single
/// project's `ProjectDatabaseManager` as a self-contained JSON bundle, for
/// manual backup/sharing or restoring a project's history on another
/// machine after a fresh install.
package enum ProjectHistoryExporter {

    package struct ExportedPart: Codable, Equatable {
        package let id: String
        package let type: String
        package let content: String?
        package let toolName: String?
        package let toolArgs: String?
        package let toolResult: String?
        package let toolCallId: String?
        package let sequenceOrder: Int

        package init(id: String, type: String, content: String? = nil, toolName: String? = nil, toolArgs: String? = nil, toolResult: String? = nil, toolCallId: String? = nil, sequenceOrder: Int) {
            self.id = id
            self.type = type
            self.content = content
            self.toolName = toolName
            self.toolArgs = toolArgs
            self.toolResult = toolResult
            self.toolCallId = toolCallId
            self.sequenceOrder = sequenceOrder
        }
    }

    package struct ExportedMessage: Codable, Equatable {
        package let id: String
        package let role: String
        package let content: String
        package let createdAt: Date
        package let reasoning: String?
        package let isFinished: Bool
        package let parts: [ExportedPart]

        package init(id: String, role: String, content: String, createdAt: Date, reasoning: String? = nil, isFinished: Bool, parts: [ExportedPart]) {
            self.id = id
            self.role = role
            self.content = content
            self.createdAt = createdAt
            self.reasoning = reasoning
            self.isFinished = isFinished
            self.parts = parts
        }
    }

    package struct ExportedSession: Codable, Equatable {
        package let id: String
        package let title: String
        package let createdAt: Date
        package let updatedAt: Date
        package let directory: String
        package let branch: String?
        package let agentMode: String
        package let isArchived: Bool
        package let messages: [ExportedMessage]

        package init(id: String, title: String, createdAt: Date, updatedAt: Date, directory: String, branch: String? = nil, agentMode: String, isArchived: Bool, messages: [ExportedMessage]) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.directory = directory
            self.branch = branch
            self.agentMode = agentMode
            self.isArchived = isArchived
            self.messages = messages
        }
    }

    package struct ExportedRequestHistoryEntry: Codable, Equatable {
        package let id: String
        package let sessionId: String?
        package let type: String
        package let payload: String
        package let createdAt: Date

        package init(id: String, sessionId: String? = nil, type: String, payload: String, createdAt: Date) {
            self.id = id
            self.sessionId = sessionId
            self.type = type
            self.payload = payload
            self.createdAt = createdAt
        }
    }

    package struct ExportBundle: Codable, Equatable {
        package let schemaVersion: Int
        package let exportedAt: Date
        package let projectPath: String
        package let stableProjectId: String
        package let sessions: [ExportedSession]
        package let requestHistory: [ExportedRequestHistoryEntry]

        package init(schemaVersion: Int, exportedAt: Date, projectPath: String, stableProjectId: String, sessions: [ExportedSession], requestHistory: [ExportedRequestHistoryEntry]) {
            self.schemaVersion = schemaVersion
            self.exportedAt = exportedAt
            self.projectPath = projectPath
            self.stableProjectId = stableProjectId
            self.sessions = sessions
            self.requestHistory = requestHistory
        }
    }

    package enum ExportError: Error, LocalizedError {
        case unsupportedSchemaVersion(Int)

        package var errorDescription: String? {
            switch self {
            case .unsupportedSchemaVersion(let version):
                return "Cannot import export bundle with unsupported schema version \(version)"
            }
        }
    }

    private static let currentSchemaVersion = 1

    /// - Input: `db`; `now` — дата экспорта.
    /// - Output: JSON-данные истории.
    /// - What: обходит сессии, сообщения и части и кодирует их в архив.
    /// - Dependencies: `ProjectDatabaseManager`, `JSONEncoder`, `ExportedSession`.
    package static func export(from db: ProjectDatabaseManager, now: Date = Date()) throws -> Data {
        let sessions = try db.getAllSessions()
        var exportedSessions: [ExportedSession] = []

        for session in sessions {
            let messages = try db.getMessages(sessionId: session.id)
            var exportedMessages: [ExportedMessage] = []
            for message in messages {
                let parts = try db.getMessageParts(messageId: message.id)
                let exportedParts = parts.map { part in
                    ExportedPart(
                        id: part.id,
                        type: part.type,
                        content: part.content,
                        toolName: part.toolName,
                        toolArgs: part.toolArgs,
                        toolResult: part.toolResult,
                        toolCallId: part.toolCallId,
                        sequenceOrder: part.sequenceOrder
                    )
                }
                exportedMessages.append(ExportedMessage(
                    id: message.id,
                    role: message.role,
                    content: message.content,
                    createdAt: message.createdAt,
                    reasoning: message.reasoning,
                    isFinished: message.isFinished,
                    parts: exportedParts
                ))
            }
            exportedSessions.append(ExportedSession(
                id: session.id,
                title: session.title,
                createdAt: session.createdAt,
                updatedAt: session.updatedAt,
                directory: session.directory,
                branch: session.branch,
                agentMode: session.agentMode,
                isArchived: session.isArchived,
                messages: exportedMessages
            ))
        }

        let requestHistory = try db.getRequestHistory(limit: nil)
        let exportedRequestHistory = requestHistory.map {
            ExportedRequestHistoryEntry(id: $0.id, sessionId: $0.sessionId, type: $0.type, payload: $0.payload, createdAt: $0.createdAt)
        }

        let bundle = ExportBundle(
            schemaVersion: currentSchemaVersion,
            exportedAt: now,
            projectPath: db.projectPath,
            stableProjectId: try db.stableProjectId(),
            sessions: exportedSessions,
            requestHistory: exportedRequestHistory
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bundle)
    }

    package struct ImportSummary: Equatable {
        package var importedSessions: Int = 0
        package var importedMessages: Int = 0
        package var importedRequestHistoryEntries: Int = 0

        package init(importedSessions: Int = 0, importedMessages: Int = 0, importedRequestHistoryEntries: Int = 0) {
            self.importedSessions = importedSessions
            self.importedMessages = importedMessages
            self.importedRequestHistoryEntries = importedRequestHistoryEntries
        }
    }

    /// Restores an export bundle into `db`. Upserts by id, so importing the
    /// same bundle twice (or importing into a database that already has some
    /// overlapping sessions) never creates duplicates.
    @discardableResult
    /// - Input: `data` — Data, `db` — ProjectDatabaseManager
    /// - Output: ImportSummary
    /// - What: Restores an export bundle into `db`. Upserts by id, so importing the same bundle twice (or importing into a database that already has some overlapping sessions) never creates duplicates.
    /// - Dependencies: `ProjectDatabaseManager`, `ImportSummary`, `JSONDecoder`, `ExportBundle.self`, `ExportError.unsupportedSchemaVersion`
    package static func importBundle(_ data: Data, into db: ProjectDatabaseManager) throws -> ImportSummary {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(ExportBundle.self, from: data)

        guard bundle.schemaVersion == currentSchemaVersion else {
            throw ExportError.unsupportedSchemaVersion(bundle.schemaVersion)
        }

        var summary = ImportSummary()
        try db.db.transaction {
            summary = try restore(bundle, into: db)
        }
        return summary
    }

    /// - Input: version-checked bundle and the destination project's transaction.
    /// - Output: restore counts, returned to the caller only after commit.
    /// - What: imports compatible legacy and scoped parts without transferring owners.
    /// - Dependencies: ProjectDatabaseManager, importedPartID.
    private static func restore(_ bundle: ExportBundle, into db: ProjectDatabaseManager) throws -> ImportSummary {
        var summary = ImportSummary()
        for session in bundle.sessions {
            try db.insertSession(
                id: session.id,
                title: session.title,
                directory: session.directory,
                branch: session.branch,
                agentMode: session.agentMode
            )
            if session.isArchived {
                try db.archiveSession(id: session.id)
            }
            summary.importedSessions += 1

            for message in session.messages {
                try db.insertMessage(
                    id: message.id,
                    sessionId: session.id,
                    role: message.role,
                    content: message.content,
                    reasoning: message.reasoning,
                    isFinished: message.isFinished
                )
                summary.importedMessages += 1

                for part in message.parts {
                    try db.insertMessagePart(
                        id: try db.importedPartID(part, messageID: message.id),
                        messageId: message.id,
                        type: part.type,
                        content: part.content,
                        toolName: part.toolName,
                        toolArgs: part.toolArgs,
                        toolResult: part.toolResult,
                        toolCallId: part.toolCallId,
                        sequenceOrder: part.sequenceOrder
                    )
                }
            }
        }

        for entry in bundle.requestHistory {
            try db.recordRequestHistory(sessionId: entry.sessionId, type: entry.type, payload: entry.payload)
            summary.importedRequestHistoryEntries += 1
        }

        return summary
    }
}
