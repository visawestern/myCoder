import Foundation
import MyCoderCore

// MARK: - Error Types

package enum DatabaseError: Error {
    case notInitialized
    case recordNotFound
    case invalidData
    case duplicateEntry
    /// Копия БД перед миграцией не создалась — миграция остановлена, схема
    /// остаётся прежней. `path` — куда планировали скопировать.
    case migrationBackupFailed(path: String, reason: String)
}

// MARK: - Record Types

package struct ProjectRecord {
    package let id: String
    package let name: String
    package let path: String
    package let createdAt: Date
    package let lastOpenedAt: Date
    package let gitRemote: String?
    package let gitBranch: String?
    package let isPinned: Bool
    package let stableId: String?
    package let archivedAt: Date?
    package let defaultProviderID: String?
    package let defaultModelID: String?
    package init(id: String, name: String, path: String, createdAt: Date, lastOpenedAt: Date, gitRemote: String? = nil, gitBranch: String? = nil, isPinned: Bool, stableId: String? = nil, archivedAt: Date? = nil, defaultProviderID: String? = nil, defaultModelID: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.createdAt = createdAt
        self.lastOpenedAt = lastOpenedAt
        self.gitRemote = gitRemote
        self.gitBranch = gitBranch
        self.isPinned = isPinned
        self.stableId = stableId
        self.archivedAt = archivedAt
        self.defaultProviderID = defaultProviderID
        self.defaultModelID = defaultModelID
    }
}

/// One row of the database-backed project registry. `ProjectRegistryStore`
/// maps between this DTO and `ProjectRegistryEntry`; the database layer stays
/// free of UI/registry types.
package struct ProjectRegistryRecord {
    package let id: String
    package let name: String
    package let path: String
    package let lastOpenedAt: Date
    package let archivedAt: Date?
    package let defaultProviderID: String?
    package let defaultModelID: String?
    package init(id: String, name: String, path: String, lastOpenedAt: Date, archivedAt: Date? = nil, defaultProviderID: String? = nil, defaultModelID: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.lastOpenedAt = lastOpenedAt
        self.archivedAt = archivedAt
        self.defaultProviderID = defaultProviderID
        self.defaultModelID = defaultModelID
    }
}

package struct SessionRecord {
    package let id: String
    package let projectId: String
    package let title: String
    package let createdAt: Date
    package let updatedAt: Date
    package let directory: String
    package let branch: String?
    package let agentMode: String
    package let isArchived: Bool
    package let tokensUsed: Int
    package let costUsd: Double
    package let draftText: String?
    package let modelId: String?
    package let providerId: String?
    package var parentSessionId: String? = nil
    package var subagentStatus: String? = nil
    package var contextMode: String? = nil
    package init(id: String, projectId: String, title: String, createdAt: Date, updatedAt: Date, directory: String, branch: String? = nil, agentMode: String, isArchived: Bool, tokensUsed: Int, costUsd: Double, draftText: String? = nil, modelId: String? = nil, providerId: String? = nil, parentSessionId: String? = nil, subagentStatus: String? = nil, contextMode: String? = nil) {
        self.id = id
        self.projectId = projectId
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.directory = directory
        self.branch = branch
        self.agentMode = agentMode
        self.isArchived = isArchived
        self.tokensUsed = tokensUsed
        self.costUsd = costUsd
        self.draftText = draftText
        self.modelId = modelId
        self.providerId = providerId
        self.parentSessionId = parentSessionId
        self.subagentStatus = subagentStatus
        self.contextMode = contextMode
    }
}

package struct MessageRecord: Sendable {
    package let id: String
    package let sessionId: String
    package let role: String
    package let content: String
    package let createdAt: Date
    package let reasoning: String?
    package let isFinished: Bool
    /// Token/cost accounting — carried over when a message is moved from the
    /// global store into a project database.
    package var modelId: String? = nil
    package var providerId: String? = nil
    package var promptTokens: Int? = nil
    package var completionTokens: Int? = nil
    package var costUsd: Double? = nil
    /// JSON payload with the model + send parameters (`MessageSendInfo`).
    package var metadata: String? = nil
    package init(id: String, sessionId: String, role: String, content: String, createdAt: Date, reasoning: String? = nil, isFinished: Bool, modelId: String? = nil, providerId: String? = nil, promptTokens: Int? = nil, completionTokens: Int? = nil, costUsd: Double? = nil, metadata: String? = nil) {
        self.id = id
        self.sessionId = sessionId
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.reasoning = reasoning
        self.isFinished = isFinished
        self.modelId = modelId
        self.providerId = providerId
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.costUsd = costUsd
        self.metadata = metadata
    }
}

package struct MessagePartRecord: Sendable {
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

/// «Lite»-вариант записи части: все колонки, КРОМЕ текста результата
/// тула. Вместо текста — флаг наличия и длина, чтобы история чата
/// грузилась без тяжёлых результатов, а спойлеры подгружали их лениво.
package struct MessagePartRecordLite {
    package let id: String
    package let messageId: String
    package let type: String
    package let content: String?
    package let toolName: String?
    package let toolArgs: String?
    package let toolCallId: String?
    package let sequenceOrder: Int
    /// True, когда в хранилище есть непустой текст результата.
    package let hasToolResult: Bool
    /// Длина хранимого текста результата (символы), 0 — когда результата нет.
    package let toolResultLength: Int
    /// Длина скрытого содержимого части (символы), 0 — когда его нет.
    /// Тяжёлый content при первой загрузке не читается (книга: слоистая
    /// загрузка чата) — по этому числу видно, что часть не пустая.
    package let contentLength: Int
    package init(id: String, messageId: String, type: String, content: String? = nil, toolName: String? = nil, toolArgs: String? = nil, toolCallId: String? = nil, sequenceOrder: Int, hasToolResult: Bool, toolResultLength: Int, contentLength: Int = 0) {
        self.id = id
        self.messageId = messageId
        self.type = type
        self.content = content
        self.toolName = toolName
        self.toolArgs = toolArgs
        self.toolCallId = toolCallId
        self.sequenceOrder = sequenceOrder
        self.hasToolResult = hasToolResult
        self.toolResultLength = toolResultLength
        self.contentLength = contentLength
    }
}
