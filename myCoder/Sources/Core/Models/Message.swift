import Foundation

package enum MessageType: String, CaseIterable, Identifiable {
    case build = "Build"
    case plan = "Plan"
    case compose = "Compose"
    
    package var id: String { rawValue }
    
    package var icon: String {
        switch self {
        case .build: return "hammer.fill"
        case .plan: return "text.book.closed"
        case .compose: return "square.and.pencil"
        }
    }
    
    package init(from agentMode: AgentMode) {
        switch agentMode {
        case .build: self = .build
        case .plan: self = .plan
        case .compose: self = .compose
        }
    }
    
    package var toAgentMode: AgentMode {
        switch self {
        case .build: return .build
        case .plan: return .plan
        case .compose: return .compose
        }
    }
}

package enum MessageRole: Sendable {
    case user
    case assistant
    case system
}

package enum MessageAction: String, Sendable {
    case wrote = "Wrote"
    case updated = "Updated"
    case ran = "Ran"
    case searched = "Searched"
    case explored = "Explored"
}

// MARK: - Plus Menu

package enum PlusMenuItem: String, CaseIterable {
    case addAttachment
    case addPhoto
    case insertMention
    case insertCommand
    case insertSession
    
    package var icon: String {
        switch self {
        case .addAttachment: return "paperclip"
        case .addPhoto: return "photo"
        case .insertMention: return "at"
        case .insertCommand: return "slash.forward"
        case .insertSession: return "number"
        }
    }
    
    package var label: String {
        switch self {
        case .addAttachment: return "Add attachment"
        case .addPhoto: return "Add photo"
        case .insertMention: return "Insert @ mention"
        case .insertCommand: return "Insert / command"
        case .insertSession: return "Insert # session"
        }
    }
    
    package var prefix: String? {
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
package struct PendingToolApproval: Identifiable, Equatable, Sendable {
    package let id: String
    package let callID: String
    package let tool: String
    package let message: String
    package let createdAt: Date
    /// Folder outside the project the user granted access to. Set when the
    /// approval is an out-of-project access request instead of a plain
    /// tool-approval prompt.
    package let accessGrant: String?
    /// True when the call is a destructive shell command (`rm -rf`,
    /// `rsync --delete`, `migrate --force`, `DROP TABLE`, …). The inline card
    /// turns RED even at Full access.
    package let isDestructive: Bool
    /// True when only the user may answer: the turn already read an external
    /// source (book item 8.2), so the orchestrator never auto-approves it.
    package let requiresUserVerdict: Bool

    package init(
        id: String = UUID().uuidString,
        callID: String,
        tool: String,
        message: String,
        createdAt: Date = Date(),
        accessGrant: String? = nil,
        isDestructive: Bool = false,
        requiresUserVerdict: Bool = false
    ) {
        self.id = id
        self.callID = callID
        self.tool = tool
        self.message = message
        self.createdAt = createdAt
        self.accessGrant = accessGrant
        self.isDestructive = isDestructive
        self.requiresUserVerdict = requiresUserVerdict
    }
}

package struct Message: Identifiable, Sendable {
    package let id: String
    package var serverID: String?  // Server-assigned ID for DB reconciliation
    package let role: MessageRole
    package var content: String {
        // Any replacement, even byte-identical provider prose from the tool loop, ends this status.
        didSet {
            isServeThinkingPlaceholder = false
            directWaitingProviderText = nil
        }
    }
    package let timestamp: Date
    package var agentName: String?
    package var toolCalls: [ToolCall]?
    package private(set) var isStreaming: Bool
    /// In-memory provenance of the app-written Serve status, not provider text or storage metadata.
    package private(set) var isServeThinkingPlaceholder = false
    /// Exact provider text received through the direct engine, not a guessed status.
    /// It is meaningful only while it byte-matches this row's body.
    package private(set) var directWaitingProviderText: String?
    /// Временный предпросмотр не входит в историю, экспорт или контекст модели.
    package var toolProgress = StreamingToolProgress()
    package var action: MessageAction?
    package var files: [FileInfo]?
    package var command: String?
    package var tokensAdded: Int?
    package var tokensRemoved: Int?
    package var parts: [MessagePartContent]
    /// Ordered storage row IDs captured by the lite history reader. Never persisted or exported.
    package var litePartRecordIDs: [String]? = nil
    /// Identity of a materialized lite tool-result snapshot, not stored or exported.
    package var liteToolResultSnapshotID: UUID? = nil
    package var reasoning: String
    /// Reasoning blocks in arrival order — every agent-loop iteration that
    /// produced thinking gets its own entry, so the chat renders one spoiler
    /// per block instead of one merged blob, and nothing is dropped.
    package var reasoningSegments: [String]
    package var isFinished: Bool
    /// A stopped turn may retain text without having completed.
    package private(set) var wasInterrupted: Bool
    package var reasoningStartedAt: Date?
    package var reasoningEndedAt: Date?
    package var attachedImages: [ClipboardImage]?
    package var usage: UsageCapture?
    /// Метаданные результатов тулов при lite-загрузке истории: callID →
    /// факт наличия и длина результата в хранилище. Тексты самих
    /// результатов не грузятся, пока спойлер не открыт.
    package var toolResultMeta: [String: ToolResultMeta]
    // Pending tool-approval card (web agent): the driver is blocked waiting
    // for the user to Allow/Deny this request.
    package var pendingApprovalID: String?
    package var pendingApprovalTool: String?
    package var pendingApprovalMessage: String?
    /// True when the pending web-driver approval is a destructive command;
    /// the inline card turns RED even at Full access.
    package var pendingApprovalIsDestructive: Bool
    /// Queued inline approvals for direct local-model tool loops. Multiple
    /// calls can wait at once, across multiple chats.
    package var pendingApprovals: [PendingToolApproval]
    /// Model + send parameters used for this message (persisted; shown in the
    /// message footer — user directive 2026-10-29).
    package var sendInfo: MessageSendInfo?
    /// Observed local preparations, never a physical provider attempt.
    package var recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts?
    /// Raw server responses (SSE payloads / JSON bodies) for this turn, in
    /// arrival order. Debug aid behind the "Сырой ответ" button; never shown
    /// unless the user opens it.
    package var rawResponses: [String]?
    /// Human-readable outcome of the context compilation for this message:
    /// a short description of what was collected, or an honest reason when
    /// nothing was (first turn, project-less chat, no evidence, error). The
    /// "Контекст" button always opens with this.
    package var contextSummary: String?

    /// Сколько вызовов инструментов содержит это сообщение. Нужен, чтобы
    /// понимать, что один ответ модели запросил несколько вызовов: они
    /// исполняются последовательно и отправляются назад ОДНИМ блоком
    /// результатов, а не по одному запросу на вызов.
    package var toolCallCount: Int {
        parts.reduce(0) { count, part in
            if case .toolCall = part { return count + 1 }
            return count
        }
    }

    /// Elapsed reasoning time. While reasoning is in progress (no end
    /// timestamp yet) this measures from start to now so a live UI can show
    /// a running count; once `reasoningEndedAt` is set the value freezes at
    /// the final duration instead of growing indefinitely.
    package var reasoningDuration: TimeInterval? {
        guard let startedAt = reasoningStartedAt else { return nil }
        let end = reasoningEndedAt ?? Date()
        return end.timeIntervalSince(startedAt)
    }

    /// - Input: app-written waiting text; not a result received from Serve.
    /// - Output: none.
    /// - What: installs the only marked status; the next content write always invalidates it.
    /// - Dependencies: `content`, `isServeThinkingPlaceholder`.
    package mutating func setServeThinkingPlaceholder(_ text: String) {
        content = text
        isServeThinkingPlaceholder = true
    }

    /// - Input: actual direct provider text and the attempt's exact host waiting body.
    /// - Output: text and, only for a genuine exact lookalike, its provenance.
    /// - What: a later content assignment/retry invalidates the witness automatically.
    /// - Dependencies: the owner-scoped direct engine reducer.
    package mutating func setDirectEngineText(_ text: String, matchingWaitingBody: String?) {
        content = text
        if role == .assistant, let waiting = matchingWaitingBody,
           Self.isDirectWaitingProviderText(text, body: waiting) {
            directWaitingProviderText = text
        }
    }

    /// - Input: literal candidate and expected body, not a pattern-inferred authority.
    /// - Output: byte-for-byte one-line waiting-body match.
    /// - What: syntax alone is insufficient; the caller must own the provider receipt.
    /// - Dependencies: direct waiting status format.
    private static func isDirectWaitingProviderText(_ text: String, body: String) -> Bool {
        text.utf8.elementsEqual(body.utf8) && !text.contains(where: \.isNewline)
            && text.hasPrefix("Waiting for ") && text.hasSuffix(" to respond…")
    }

    /// - Input: новое значение флага стрима.
    /// - Output: нет.
    /// - What: единственная точка записи `isStreaming` у сообщения (книга, п. 4.3).
    /// - Dependencies: нет.
    package mutating func setStreaming(_ value: Bool) {
        isStreaming = value
        if !value, !toolProgress.cards.isEmpty {
            toolProgress = StreamingToolProgress(displaying: toolProgress.cards.filter(\.truncatedByLimit))
        }
    }

    /// - Input: no parameters; the receiver is the assistant message being stopped.
    /// - Output: a terminal message carrying the interruption marker.
    /// - What: distinguish a stopped turn from success without retaining a live preview.
    /// - Dependencies: `setStreaming`.
    package mutating func finishInterrupted() {
        isFinished = true
        wasInterrupted = true
        setStreaming(false)
    }

    /// - Input: whether the new attempt has an active streaming presentation.
    /// - Output: a reused assistant row owned by a fresh attempt.
    /// - What: a cancelled turn's durable interruption marker and attempt-owned
    ///   compiled context/route cannot carry into a new provider attempt.
    /// - Dependencies: setStreaming, MessagePartContent.
    package mutating func beginRetry(isStreaming: Bool) {
        content = ""
        isFinished = false
        wasInterrupted = false
        // Ordinary typed retry must archive the previous presentation before
        // beginning the reused row. Generic retry cannot claim old receipts.
        parts.removeAll { part in
            switch part {
            case .compiledContext, .routeInfo:
                return true
            default:
                return false
            }
        }
        setStreaming(isStreaming)
    }

    package init(id: String = UUID().uuidString, serverID: String? = nil, role: MessageRole, content: String, agentName: String? = nil, toolCalls: [ToolCall]? = nil, isStreaming: Bool = false, action: MessageAction? = nil, files: [FileInfo]? = nil, command: String? = nil, tokensAdded: Int? = nil, tokensRemoved: Int? = nil, parts: [MessagePartContent] = [], reasoning: String = "", reasoningSegments: [String] = [], isFinished: Bool = false, wasInterrupted: Bool = false, reasoningStartedAt: Date? = nil, reasoningEndedAt: Date? = nil, attachedImages: [ClipboardImage]? = nil, usage: UsageCapture? = nil, pendingApprovalID: String? = nil, pendingApprovalTool: String? = nil, pendingApprovalMessage: String? = nil, pendingApprovalIsDestructive: Bool = false, pendingApprovals: [PendingToolApproval] = [], sendInfo: MessageSendInfo? = nil, recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts? = nil, rawResponses: [String]? = nil, contextSummary: String? = nil, toolResultMeta: [String: ToolResultMeta] = [:], timestamp: Date = Date(), directWaitingProviderText: String? = nil) {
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
        self.wasInterrupted = wasInterrupted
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
        self.recordedLocalPreparationAttempts = recordedLocalPreparationAttempts
        self.rawResponses = rawResponses
        self.contextSummary = contextSummary
        self.toolResultMeta = toolResultMeta
        if role == .assistant, wasInterrupted, isFinished, !isStreaming,
           let directWaitingProviderText, Self.isDirectWaitingProviderText(directWaitingProviderText, body: content) {
            self.directWaitingProviderText = directWaitingProviderText
        }
    }
}

/// Итог сборки точечного контекста для одного хода: что было запрошено,
/// как обработано и что вернулось на каждой стадии. Хранится в сообщении
/// частью `.contextAssembly` и показывается в чате под спойлером; Core не
/// зависит от `ContextAssemblyLogLogic` из ServicesLayer.
package struct ContextAssemblyReport: Equatable, Codable, Sendable {
    package enum Status: String, Codable, Equatable, Sendable {
        case running
        case done
        case warning
        case failed
        case skipped
    }

    package struct Entry: Identifiable, Equatable, Codable, Sendable {
        package let id: String
        package let key: String
        package let title: String
        package let request: String
        package let processing: String
        package let result: String
        package let status: Status
        package let durationMilliseconds: Int?

        package init(
            id: String = UUID().uuidString,
            key: String,
            title: String,
            request: String,
            processing: String,
            result: String,
            status: Status,
            durationMilliseconds: Int?
        ) {
            self.id = id
            self.key = key
            self.title = title
            self.request = request
            self.processing = processing
            self.result = result
            self.status = status
            self.durationMilliseconds = durationMilliseconds
        }
    }

    package var entries: [Entry]
    package var summary: String
    package var durationMilliseconds: Int?

    package init(entries: [Entry], summary: String, durationMilliseconds: Int? = nil) {
        self.entries = entries
        self.summary = summary
        self.durationMilliseconds = durationMilliseconds
    }

    package var hasEntries: Bool { !entries.isEmpty }
    package var hasProblems: Bool {
        entries.contains { $0.status == .warning || $0.status == .failed }
    }

    /// Стабильный идентификатор части для SwiftUI/кэша строки: меняется при
    /// любом изменении состава, статусов или результатов записей.
    package var id: String {
        let parts = entries.map { entry in
            "\(entry.id):\(entry.status.rawValue):\(entry.durationMilliseconds ?? -1):\(entry.result.count)"
        }.joined(separator: "|")
        return "context-assembly-\(entries.count)-\(summary.hashValue)-\(parts.hashValue)"
    }
}

package enum MessagePartContent: Identifiable, Sendable {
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
    /// Этапы сборки точечного контекста этого хода — показываются в чате
    /// под спойлером (та же логика, что у tool-call спойлеров).
    case contextAssembly(ContextAssemblyReport)

    package var id: String {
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
        case .contextAssembly(let report):
            return report.id
        }
    }
}

package struct FileInfo: Identifiable, Sendable {
    package let id = UUID()
    package let name: String
    package let type: FileType
    package var path: String?

    package init(name: String, type: FileType, path: String? = nil) {
        self.name = name
        self.type = type
        self.path = path
    }
}

package enum FileType: String, Sendable {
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
    
    /// - Input: `ext` — расширение файла.
    /// - Output: тип файла для известного расширения.
    /// - What: сопоставляет расширение без учёта регистра с `FileType`.
    /// - Dependencies: `FileType`.
    package static func from(ext: String) -> FileType {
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
    
    package var color: String {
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

package struct ToolCall: Identifiable, Sendable {
    package let id = UUID()
    package let name: String
    package let arguments: String
    package var result: String?

    package init(name: String, arguments: String, result: String? = nil) {
        self.name = name
        self.arguments = arguments
        self.result = result
    }
}
