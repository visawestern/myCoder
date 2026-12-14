import Foundation

public enum MessageType: String, CaseIterable, Identifiable {
    case build = "Build"
    case plan = "Plan"
    case compose = "Compose"
    
    public var id: String { rawValue }
    
    public var icon: String {
        switch self {
        case .build: return "hammer.fill"
        case .plan: return "text.book.closed"
        case .compose: return "square.and.pencil"
        }
    }
    
    public init(from agentMode: AgentMode) {
        switch agentMode {
        case .build: self = .build
        case .plan: self = .plan
        case .compose: self = .compose
        }
    }
    
    public var toAgentMode: AgentMode {
        switch self {
        case .build: return .build
        case .plan: return .plan
        case .compose: return .compose
        }
    }
}

public enum MessageRole {
    case user
    case assistant
    case system
}

public enum MessageAction: String {
    case wrote = "Wrote"
    case updated = "Updated"
    case ran = "Ran"
    case searched = "Searched"
    case explored = "Explored"
}

// MARK: - Plus Menu

public enum PlusMenuItem: String, CaseIterable {
    case addAttachment
    case addPhoto
    case insertMention
    case insertCommand
    case insertSession
    
    public var icon: String {
        switch self {
        case .addAttachment: return "paperclip"
        case .addPhoto: return "photo"
        case .insertMention: return "at"
        case .insertCommand: return "slash.forward"
        case .insertSession: return "number"
        }
    }
    
    public var label: String {
        switch self {
        case .addAttachment: return "Add attachment"
        case .addPhoto: return "Add photo"
        case .insertMention: return "Insert @ mention"
        case .insertCommand: return "Insert / command"
        case .insertSession: return "Insert # session"
        }
    }
    
    public var prefix: String? {
        switch self {
        case .insertMention: return "@"
        case .insertCommand: return "/"
        case .insertSession: return "#"
        case .addAttachment, .addPhoto: return nil
        }
    }
}

/// One tool call waiting for the user's verdict. Unlike the legacy single
/// web-agent approval fields on `Message`, this list keeps every call in a
/// multi-call response visible and independently resolvable. `callID` links
/// the card to the exact tool-call part so the card can be rendered directly
/// after that call in the chat.
public struct PendingToolApproval: Identifiable, Equatable {
    public let id: String
    public let callID: String
    public let tool: String
    public let message: String
    public let createdAt: Date
    /// Folder outside the project the user granted access to. Set when the
    /// approval is an out-of-project access request instead of a plain
    /// tool-approval prompt.
    public let accessGrant: String?
    /// True when the call is a destructive shell command (`rm -rf`,
    /// `rsync --delete`, `migrate --force`, `DROP TABLE`, …). The inline card
    /// turns RED even at Full access.
    public let isDestructive: Bool

    public init(
        id: String = UUID().uuidString,
        callID: String,
        tool: String,
        message: String,
        createdAt: Date = Date(),
        accessGrant: String? = nil,
        isDestructive: Bool = false
    ) {
        self.id = id
        self.callID = callID
        self.tool = tool
        self.message = message
        self.createdAt = createdAt
        self.accessGrant = accessGrant
        self.isDestructive = isDestructive
    }
}

public struct Message: Identifiable {
    public let id: String
    public var serverID: String?  // Server-assigned ID for DB reconciliation
    public let role: MessageRole
    public var content: String
    public let timestamp: Date
    public var agentName: String?
    public var toolCalls: [ToolCall]?
    public var isStreaming: Bool
    public var action: MessageAction?
    public var files: [FileInfo]?
    public var command: String?
    public var tokensAdded: Int?
    public var tokensRemoved: Int?
    public var parts: [MessagePartContent]
    public var reasoning: String
    /// Reasoning blocks in arrival order — every agent-loop iteration that
    /// produced thinking gets its own entry, so the chat renders one spoiler
    /// per block instead of one merged blob, and nothing is dropped.
    public var reasoningSegments: [String]
    public var isFinished: Bool
    public var reasoningStartedAt: Date?
    public var reasoningEndedAt: Date?
    public var attachedImages: [ClipboardImage]?
    public var usage: UsageCapture?
    /// Метаданные результатов тулов при lite-загрузке истории: callID →
    /// факт наличия и длина результата в хранилище. Тексты самих
    /// результатов не грузятся, пока спойлер не открыт.
    public var toolResultMeta: [String: ToolResultMeta]
    // Pending tool-approval card (web agent): the driver is blocked waiting
    // for the user to Allow/Deny this request.
    public var pendingApprovalID: String?
    public var pendingApprovalTool: String?
    public var pendingApprovalMessage: String?
    /// True when the pending web-driver approval is a destructive command;
    /// the inline card turns RED even at Full access.
    public var pendingApprovalIsDestructive: Bool
    /// Queued inline approvals for direct local-model tool loops. Multiple
    /// calls can wait at once, across multiple chats.
    public var pendingApprovals: [PendingToolApproval]
    /// Model + send parameters used for this message (persisted; shown in the
    /// message footer — user directive 2026-10-29).
    public var sendInfo: MessageSendInfo?
    /// Raw server responses (SSE payloads / JSON bodies) for this turn, in
    /// arrival order. Debug aid behind the "Сырой ответ" button; never shown
    /// unless the user opens it.
    public var rawResponses: [String]?
    /// Human-readable outcome of the context compilation for this message:
    /// a short description of what was collected, or an honest reason when
    /// nothing was (first turn, project-less chat, no evidence, error). The
    /// "Контекст" button always opens with this.
    public var contextSummary: String?

    /// Сколько вызовов инструментов содержит это сообщение. Нужен, чтобы
    /// понимать, что один ответ модели запросил несколько вызовов: они
    /// исполняются последовательно и отправляются назад ОДНИМ блоком
    /// результатов, а не по одному запросу на вызов.
    public var toolCallCount: Int {
        parts.reduce(0) { count, part in
            if case .toolCall = part { return count + 1 }
            return count
        }
    }

    /// Elapsed reasoning time. While reasoning is in progress (no end
    /// timestamp yet) this measures from start to now so a live UI can show
    /// a running count; once `reasoningEndedAt` is set the value freezes at
    /// the final duration instead of growing indefinitely.
    public var reasoningDuration: TimeInterval? {
        guard let startedAt = reasoningStartedAt else { return nil }
        let end = reasoningEndedAt ?? Date()
        return end.timeIntervalSince(startedAt)
    }

    public init(id: String = UUID().uuidString, serverID: String? = nil, role: MessageRole, content: String, agentName: String? = nil, toolCalls: [ToolCall]? = nil, isStreaming: Bool = false, action: MessageAction? = nil, files: [FileInfo]? = nil, command: String? = nil, tokensAdded: Int? = nil, tokensRemoved: Int? = nil, parts: [MessagePartContent] = [], reasoning: String = "", reasoningSegments: [String] = [], isFinished: Bool = false, reasoningStartedAt: Date? = nil, reasoningEndedAt: Date? = nil, attachedImages: [ClipboardImage]? = nil, usage: UsageCapture? = nil, pendingApprovalID: String? = nil, pendingApprovalTool: String? = nil, pendingApprovalMessage: String? = nil, pendingApprovalIsDestructive: Bool = false, pendingApprovals: [PendingToolApproval] = [], sendInfo: MessageSendInfo? = nil, rawResponses: [String]? = nil, contextSummary: String? = nil, toolResultMeta: [String: ToolResultMeta] = [:], timestamp: Date = Date()) {
        self.id = id
        self.serverID = serverID
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.agentName = agentName
        self.toolCalls = toolCalls
        self.isStreaming = isStreaming
        self.action = action
        self.files = files
        self.command = command
        self.tokensAdded = tokensAdded
        self.tokensRemoved = tokensRemoved
        self.parts = parts
        self.reasoning = reasoning
        self.reasoningSegments = reasoningSegments
        self.isFinished = isFinished
        self.reasoningStartedAt = reasoningStartedAt
        self.reasoningEndedAt = reasoningEndedAt
        self.attachedImages = attachedImages
        self.usage = usage
        self.pendingApprovalID = pendingApprovalID
        self.pendingApprovalTool = pendingApprovalTool
        self.pendingApprovalMessage = pendingApprovalMessage
        self.pendingApprovalIsDestructive = pendingApprovalIsDestructive
        self.pendingApprovals = pendingApprovals
        self.sendInfo = sendInfo
        self.rawResponses = rawResponses
        self.contextSummary = contextSummary
        self.toolResultMeta = toolResultMeta
    }
}

/// Metadata persisted with an assistant/user message so the chat can show the
/// Telegram-style sender line: send time + provider/model chips + the exact
/// call parameters (user directive 2026-10-29, §15.5). Stored as JSON in the
/// message `metadata` column.
public struct MessageSendInfo: Codable, Equatable, Hashable {
    public var modelID: String?
    public var providerID: String?
    public var temperature: Double?
    public var topP: Double?
    public var maxTokens: Int?
    public var systemPrompt: String?
    public var variant: String?
    /// Tool names that were available/used for this send.
    public var tools: [String]
    public var sentAt: Date

    public init(
        modelID: String? = nil,
        providerID: String? = nil,
        temperature: Double? = nil,
        topP: Double? = nil,
        maxTokens: Int? = nil,
        systemPrompt: String? = nil,
        variant: String? = nil,
        tools: [String] = [],
        sentAt: Date = Date()
    ) {
        self.modelID = modelID
        self.providerID = providerID
        self.temperature = temperature
        self.topP = topP
        self.maxTokens = maxTokens
        self.systemPrompt = systemPrompt
        self.variant = variant
        self.tools = tools
        self.sentAt = sentAt
    }

    public init(parameters: ModelCallParameters, modelID: String?, providerID: String?, variant: String? = nil, tools: [String] = [], sentAt: Date = Date()) {
        self.init(
            modelID: modelID,
            providerID: providerID,
            temperature: parameters.temperature,
            topP: parameters.topP,
            maxTokens: parameters.maxTokens,
            systemPrompt: parameters.systemPrompt,
            variant: variant,
            tools: tools,
            sentAt: sentAt
        )
    }
}

public enum MessagePartContent: Identifiable {
    case text(String)
    case reasoning(String)
    case toolCall(name: String, args: String, result: String?, callID: String?)
    case stepStart
    case stepFinish
    case image(base64: String, mimeType: String)
    /// Route metadata chips (provider/local chat/remote chat/model/effort)
    /// shown in the message header — NOT part of the answer text
    /// (user directive 2026-09-08: the footer must not pollute the answer).
    case routeInfo(chips: [String])
    /// Служебная заметка оркестратора внутри сообщения ассистента (например,
    /// «оркестратор ответил на вопрос модели») — рендерится на своём месте
    /// в потоке частей, а не отдельным сообщением в конце ленты.
    case orchestratorNote(String)
    /// The full point context that was compiled locally and sent with this
    /// message (user directive D2: the button shows it in full, no summary).
    case compiledContext(String)

    public var id: String {
        switch self {
        case .text(let t): return "text-\(t.hashValue)"
        case .reasoning(let r): return "reasoning-\(r.hashValue)"
        case .toolCall(let n, let a, _, let callID):
            if let callID, !callID.isEmpty { return "tool-\(callID)" }
            return "tool-\(n)-\(a.hashValue)"
        case .stepStart: return "step-start"
        case .stepFinish: return "step-finish"
        case .image(let b64, _): return "image-\(b64.hashValue)"
        case .routeInfo(let chips): return "route-\(chips.joined(separator: "|").hashValue)"
        case .orchestratorNote(let text): return "orchestrator-note-\(text.hashValue)"
        case .compiledContext(let text):
            // The compiled context is a 1+ MB payload shown only behind the
            // «Контекст» button — it never affects row layout. Hashing the
            // whole body here made every row-equality check scan megabytes
            // (live freeze 2026-12-07). Fingerprint = size + head/tail:
            // same-length replacements are noticed, cost stays O(256).
            return "compiled-context-\(text.count)-\(text.prefix(128))-\(text.suffix(128))"
        }
    }
}

public struct FileInfo: Identifiable {
    public let id = UUID()
    public let name: String
    public let type: FileType
    public var path: String?

    public init(name: String, type: FileType, path: String? = nil) {
        self.name = name
        self.type = type
        self.path = path
    }
}

public enum FileType: String {
    case html = "HTML"
    case css = "CSS"
    case javascript = "JS"
    case typescript = "TS"
    case python = "PY"
    case swift = "SWIFT"
    case dart = "DART"
    case json = "JSON"
    case yaml = "YAML"
    case markdown = "MD"
    case unknown = "FILE"
    
    public static func from(ext: String) -> FileType {
        switch ext.lowercased() {
        case "swift": return .swift
        case "py", "python": return .python
        case "js", "javascript": return .javascript
        case "ts", "typescript": return .typescript
        case "css": return .css
        case "html", "htm": return .html
        case "dart": return .dart
        case "json": return .json
        case "yaml", "yml": return .yaml
        case "md", "markdown": return .markdown
        default: return .unknown
        }
    }
    
    public var color: String {
        switch self {
        case .html: return "FF6B6B"
        case .css: return "4ECDC4"
        case .javascript: return "FFD93D"
        case .typescript: return "3178C6"
        case .python: return "3776AB"
        case .swift: return "F05138"
        case .dart: return "0175C2"
        case .json: return "999999"
        case .yaml: return "CB171E"
        case .markdown: return "FFFFFF"
        case .unknown: return "999999"
        }
    }
}

public struct ToolCall: Identifiable {
    public let id = UUID()
    public let name: String
    public let arguments: String
    public var result: String?

    public init(name: String, arguments: String, result: String? = nil) {
        self.name = name
        self.arguments = arguments
        self.result = result
    }
}
