import Foundation
import MyCoderCore

/// Errors raised while opening or operating on a per-project database.
package enum ProjectDatabaseError: Error, LocalizedError, Equatable {
    case invalidProjectPath
    case projectDirectoryNotFound(String)
    case notInitialized

    package var errorDescription: String? {
        switch self {
        case .invalidProjectPath:
            return "Project path must be an absolute path"
        case .projectDirectoryNotFound(let path):
            return "Project directory does not exist on disk: \(path)"
        case .notInitialized:
            return "Project database connection is not initialized"
        }
    }
}

/// A record describing a single chat session stored inside a per-project database.
package struct ProjectSessionRecord {
    package let id: String
    package let title: String
    package let createdAt: Date
    package let updatedAt: Date
    package let directory: String
    package let branch: String?
    package let agentMode: String
    package let isArchived: Bool
    package let tokensUsed: Int
    package let costUsd: Double
    package let sessionGoal: String?
    package let modelId: String?
    package let providerId: String?
    package var parentSessionId: String? = nil
    package var subagentStatus: String? = nil

    package init(id: String, title: String, createdAt: Date, updatedAt: Date, directory: String, branch: String? = nil, agentMode: String, isArchived: Bool, tokensUsed: Int, costUsd: Double, sessionGoal: String? = nil, modelId: String? = nil, providerId: String? = nil, parentSessionId: String? = nil, subagentStatus: String? = nil) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.directory = directory
        self.branch = branch
        self.agentMode = agentMode
        self.isArchived = isArchived
        self.tokensUsed = tokensUsed
        self.costUsd = costUsd
        self.sessionGoal = sessionGoal
        self.modelId = modelId
        self.providerId = providerId
        self.parentSessionId = parentSessionId
        self.subagentStatus = subagentStatus
    }
}

/// A record describing a single message stored inside a per-project database.
package struct ProjectMessageRecord {
    package let id: String
    package let sessionId: String
    package let role: String
    package let content: String
    package let createdAt: Date
    package let reasoning: String?
    package let isFinished: Bool

    package init(id: String, sessionId: String, role: String, content: String, createdAt: Date, reasoning: String? = nil, isFinished: Bool) {
        self.id = id
        self.sessionId = sessionId
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.reasoning = reasoning
        self.isFinished = isFinished
    }
}

/// A record describing one rendered part of a message (text, reasoning, tool call, image, ...).
package struct ProjectMessagePartRecord {
    package let id: String
    package let messageId: String
    package let type: String
    package let content: String?
    package let toolName: String?
    package let toolArgs: String?
    package let toolResult: String?
    package let toolCallId: String?
    package let sequenceOrder: Int

    package init(id: String, messageId: String, type: String, content: String? = nil, toolName: String? = nil, toolArgs: String? = nil, toolResult: String? = nil, toolCallId: String? = nil, sequenceOrder: Int) {
        self.id = id
        self.messageId = messageId
        self.type = type
        self.content = content
        self.toolName = toolName
        self.toolArgs = toolArgs
        self.toolResult = toolResult
        self.toolCallId = toolCallId
        self.sequenceOrder = sequenceOrder
    }
}

/// A record describing a non-chat operation performed against the project
/// (file edits, executed commands, applied tool calls, ...), distinct from
/// ordinary chat messages so the full "request history" can be reconstructed.
package struct ProjectRequestHistoryRecord {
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

/// A single point-in-time undo entry: one file-affecting operation that can
/// be individually rolled back, independent of the other entries around it.
package struct ProjectUndoEntryRecord {
    package let id: String
    package let sessionId: String
    package let actionType: String
    package let targetPath: String?
    package let snapshotId: String?
    package let createdAt: Date
    package let canUndo: Bool
    /// Номер сообщения модели, во время которого сделана правка. nil — запись
    /// создана старой версией или вне хода модели.
    package let messageId: String?

    package init(id: String, sessionId: String, actionType: String, targetPath: String? = nil,
         snapshotId: String?, createdAt: Date, canUndo: Bool, messageId: String? = nil) {
        self.id = id
        self.sessionId = sessionId
        self.actionType = actionType
        self.targetPath = targetPath
        self.snapshotId = snapshotId
        self.createdAt = createdAt
        self.canUndo = canUndo
        self.messageId = messageId
    }
}
