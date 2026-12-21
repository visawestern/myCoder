import Foundation

import MyCoderCore
import MyCoderStorage
/// Posted by the top bar when the user picks one of the eight copy/save
/// variants. Only `ChatExportScope` should create or accept the request.
extension Notification.Name {
    package static let exportChat = Notification.Name("MiMoExportChat")
}

/// The eight chat copy/export variants offered by the top-bar menu.
/// Copy variants 1–4, save variants 5–8 (the user's approved list).
package enum ChatExportVariant: String, CaseIterable, Identifiable {
    case copyPlain
    case copyCalls
    case copyResults
    case copyFullJSON
    case saveText
    case saveMarkdown
    case saveJSON
    case saveHTML

    package var id: String { rawValue }

    /// True when the variant writes to the pasteboard instead of a file.
    package var isCopy: Bool {
        switch self {
        case .copyPlain, .copyCalls, .copyResults, .copyFullJSON: return true
        case .saveText, .saveMarkdown, .saveJSON, .saveHTML: return false
        }
    }

    /// File extension for save variants; nil for copy variants.
    package var fileExtension: String? {
        switch self {
        case .copyPlain, .copyCalls, .copyResults, .copyFullJSON: return nil
        case .saveText: return "txt"
        case .saveMarkdown: return "md"
        case .saveJSON: return "json"
        case .saveHTML: return "html"
        }
    }

    /// Menu label. Uses the runtime localizer so the Russian UI is complete.
    package var menuTitle: String {
        switch self {
        case .copyPlain: return L.t("Copy — text, no tool results")
        case .copyCalls: return L.t("Copy — text with tool calls, no results")
        case .copyResults: return L.t("Copy — text with tool results")
        case .copyFullJSON: return L.t("Copy — full JSON")
        case .saveText: return L.t("Save — text with results (.txt)")
        case .saveMarkdown: return L.t("Save — Markdown with results (.md)")
        case .saveJSON: return L.t("Save — JSON with results (.json)")
        case .saveHTML: return L.t("Save — HTML book with results (.html)")
        }
    }
}

/// Pure builders for every chat export variant.
///
/// `entries(from:)` normalizes messages through the same display pipeline the
/// chat uses, so hidden route chips and execution markers never leak into an
/// export. Everything below is deterministic and testable without a UI.
package enum ChatExportLogic {

    package struct ToolActivity: Equatable {
        package let name: String
        package let arguments: String
        package let result: String?
        /// `running` — вызов идущего хода ещё без результата, `interrupted` —
        /// ход закончился, а результата нет; nil — обычный вызов (книга, п. 7.5).
        package let state: String?

        package init(name: String, arguments: String, result: String? = nil, state: String? = nil) {
            self.name = name
            self.arguments = arguments
            self.result = result
            self.state = state
        }
    }

    package struct MessageExport: Equatable {
        package let role: String
        package let text: String
        package let tools: [ToolActivity]
        /// Ход ещё генерируется (книга, п. 7.5): в JSON — `state: streaming`.
        package let isStreaming: Bool
        /// Недописанный ```tool блок идущего хода, вынесенный из `text`.
        package let partialToolCall: String?
        /// Status-only JSON marker. Native tool previews are never exported.
        package let hasIncompleteNativeToolCall: Bool
        package let isInterrupted: Bool

        package init(role: String, text: String, tools: [ToolActivity],
                     isStreaming: Bool = false, partialToolCall: String? = nil,
                     hasIncompleteNativeToolCall: Bool = false, isInterrupted: Bool = false) {
            self.role = role
            self.text = text
            self.tools = tools
            self.isStreaming = isStreaming
            self.partialToolCall = partialToolCall
            self.hasIncompleteNativeToolCall = hasIncompleteNativeToolCall
            self.isInterrupted = isInterrupted
        }

        package var state: String {
            if isStreaming { return ChatExportStreamingLogic.streamingState }
            return isInterrupted ? ChatExportStreamingLogic.interruptedState : ChatExportStreamingLogic.finishedState
        }
    }

    /// - Input: raw messages.
    /// - Output: display messages with text + tool calls, empty entries dropped.
    /// - What: a turn still being generated keeps its unfinished ```tool block
    ///   out of the text (`partialToolCall`, book 7.5).
    /// - Dependencies: entries(from:redactToolField:), RawDiagnosticRedaction.
    package static func entries(from messages: [Message]) -> [MessageExport] {
        entries(from: messages, redactToolField: RawDiagnosticRedaction.redact)
    }

    /// - Input: messages, a JSON-only progress flag and a redactor for typed tool fields.
    /// - Output: the existing display entries with redacted tool fields.
    /// - What: covers escaped tool values in every rich format; only JSON includes hidden progress status.
    /// - Dependencies: MessageDisplayLogic, MessageContentSanitizerLogic, ChatExportStreamingLogic.
    private static func entries(from messages: [Message], includeProgressStatus: Bool = false,
                                redactToolField: (String) -> String) -> [MessageExport] {
        // Display normalization can fold away rows with no visible text.
        // JSON keeps progress from the original snapshot, without its hidden payload.
        let progress: [String: MessageExport] = includeProgressStatus
            ? Dictionary(messages.compactMap { message in
                jsonProgressEntry(message).map { (message.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            : [:]
        let visibleEntries = MessageDisplayLogic.messagesForDisplay(messages).compactMap {
            message -> (String, MessageExport)? in
            let snapshotStatus = progress[message.id]
            let split = ChatExportStreamingLogic.split(message)
            var textChunks: [String] = []
            var tools: [ToolActivity] = []
            for part in MessageDisplayLogic.chatDisplayParts(split.parts) {
                switch part {
                case .text(let value):
                    if let sanitized = MessageContentSanitizerLogic.sanitizedTextPart(value),
                       !sanitized.isEmpty {
                        textChunks.append(sanitized)
                    }
                case .toolCall(let name, let args, let result, _):
                    tools.append(ToolActivity(name: SecretRedactor.redact(name),
                                              arguments: redactToolField(args),
                                              result: result.map(redactToolField),
                                              state: ChatExportStreamingLogic.callState(of: part, in: message)))
                default:
                    break
                }
            }
            var text = textChunks.joined(separator: "\n\n")
            if text.isEmpty,
               let sanitized = MessageContentSanitizerLogic.sanitizedTextPart(split.content) {
                text = sanitized
            }
            guard !text.isEmpty || !tools.isEmpty || split.partialToolCall != nil else { return nil }
            let role: String
            switch message.role {
            case .user: role = "User"
            case .assistant: role = "Assistant"
            case .system: role = "System"
            }
            let state = snapshotStatus?.state ?? ChatExportStreamingLogic.state(of: message)
            let entry = MessageExport(role: role, text: SecretRedactor.redact(text), tools: tools,
                                      isStreaming: state == ChatExportStreamingLogic.streamingState,
                                      partialToolCall: split.partialToolCall.map { SecretRedactor.redact($0) },
                                      hasIncompleteNativeToolCall: snapshotStatus?.hasIncompleteNativeToolCall ?? false,
                                      isInterrupted: state == ChatExportStreamingLogic.interruptedState)
            return (message.id, entry)
        }
        guard !progress.isEmpty else { return visibleEntries.map { $0.1 } }
        // Where an otherwise hidden row is needed for its state, keep its original position.
        var orderedEntries = progress
        for (id, entry) in visibleEntries { orderedEntries[id] = entry }
        return messages.compactMap { orderedEntries.removeValue(forKey: $0.id) }
    }

    /// - Input: a row in the original export snapshot.
    /// - Output: an empty JSON entry carrying only live or stopped progress, or nil.
    /// - What: the absence of visible content does not make an assistant turn finished.
    /// - Dependencies: ChatExportStreamingLogic, Message.
    private static func jsonProgressEntry(_ message: Message) -> MessageExport? {
        guard message.role == .assistant else { return nil }
        let isStreaming = ChatExportStreamingLogic.isInProgress(message)
        guard isStreaming || message.wasInterrupted else { return nil }
        return MessageExport(role: "Assistant", text: "", tools: [], isStreaming: isStreaming,
                             hasIncompleteNativeToolCall: ChatExportStreamingLogic.hasIncompleteNativeToolCall(message),
                             isInterrupted: message.wasInterrupted)
    }

    /// - Input: `messages`.
    /// - Output: true, если есть хотя бы одна запись.
    /// - What: проверяет непустой список entries.
    /// - Dependencies: `entries(from:)`.
    package static func hasContent(_ messages: [Message]) -> Bool {
        !entries(from: messages).isEmpty
    }

    /// Plain text. Variant 1 keeps the historical transcript byte-for-byte;
    /// richer variants add tool calls and optionally their results.
    /// - Input: `messages` — [Message], `includeCalls` — Bool, `includeResults` — Bool
    /// - Output: String
    /// - What: Plain text. Variant 1 keeps the historical transcript byte-for-byte; richer variants add tool calls and optionally their results.
    /// - Dependencies: `Message`, `ChatCopyLogic.transcript`, `Tool`
    package static func plainText(messages: [Message],
                          includeCalls: Bool,
                          includeResults: Bool) -> String {
        guard includeCalls else { return SecretRedactor.redact(ChatCopyLogic.transcript(from: messages)) }
        return entries(from: messages).compactMap { entry -> String? in
            var blocks: [String] = []
            if !entry.text.isEmpty {
                blocks.append("\(entry.role):\n\(entry.text)")
            }
            for tool in entry.tools {
                var block = "Tool call: \(tool.name)\nArguments: \(tool.arguments)"
                if let state = tool.state { block += "\nStatus: \(state)" }
                if includeResults, let result = tool.result, !result.isEmpty {
                    block += "\nResult:\n\(result)"
                }
                blocks.append(block)
            }
            return blocks.isEmpty ? nil : blocks.joined(separator: "\n\n")
        }
        .joined(separator: "\n\n---\n\n")
    }

    /// Markdown with roles, tool calls and results.
    /// - Input: `messages` — [Message], `title` — String, `exportedAt` — Date
    /// - Output: String
    /// - What: Markdown with roles, tool calls and results.
    /// - Dependencies: `Message`, `Tool`
    package static func markdown(messages: [Message], title: String,
                         exportedAt: Date = Date()) -> String {
        var lines = ["# \(SecretRedactor.redact(title))", ""]
        lines.append("_Exported from myCoder on \(iso(exportedAt))_")
        lines.append("")
        for entry in entries(from: messages) {
            lines.append("## \(entry.role)")
            if !entry.text.isEmpty {
                lines.append("")
                lines.append(entry.text)
            }
            for tool in entry.tools {
                lines.append("")
                lines.append("### Tool call: \(tool.name)")
                lines.append("```json")
                lines.append(tool.arguments)
                lines.append("```")
                if let state = tool.state {
                    lines.append("")
                    lines.append("_Status: \(state)_")
                }
                if let result = tool.result, !result.isEmpty {
                    lines.append("")
                    lines.append("**Result**")
                    lines.append("```")
                    lines.append(result)
                    lines.append("```")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// JSON export. `full` keeps every message field and part (including
    /// reasoning and image bytes); otherwise a compact role/text/tool document
    /// with results is produced.
    /// - Input: `messages` — [Message], `title` — String, `exportedAt` — Date, `full` — Bool
    /// - Output: String
    /// - What: JSON export. `full` keeps every message field and part (including reasoning and image bytes); otherwise a compact role/text/tool document with results is produced.
    /// - Dependencies: `Message`, `ChatExportStreamingLogic.streamingState`, `ChatExportStreamingLogic.finishedState`, `JSONSerialization`, `WritingOptions`, `JSONSerialization.data`
    package static func json(messages: [Message], title: String,
                     exportedAt: Date = Date(), full: Bool) -> String {
        let root: [String: Any]
        if full {
            root = [
                "title": title,
                "exportedAt": iso(exportedAt),
                "messages": messages.map(fullMessage)
            ]
        } else {
            let jsonEntries = entries(from: messages, includeProgressStatus: true,
                                      redactToolField: RawDiagnosticRedaction.redact)
            root = [
                "title": title,
                "exportedAt": iso(exportedAt),
                "messages": jsonEntries.map { entry -> [String: Any] in
                    var dict: [String: Any] = [
                        "role": entry.role,
                        "text": entry.text,
                        "state": entry.state
                    ]
                    if let partial = entry.partialToolCall { dict["partialToolCall"] = partial }
                    if entry.hasIncompleteNativeToolCall { dict["hasIncompleteNativeToolCall"] = true }
                    if !entry.tools.isEmpty {
                        dict["toolCalls"] = entry.tools.map { tool -> [String: Any] in
                            var call: [String: Any] = [
                                "name": tool.name,
                                "arguments": tool.arguments
                            ]
                            if let result = tool.result {
                                call["result"] = result
                            }
                            if let state = tool.state { call["state"] = state }
                            return call
                        }
                    }
                    return dict
                }
            ]
        }
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]
        guard let data = try? JSONSerialization.data(withJSONObject: sanitizedJSON(root), options: options) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// - Input: дерево значений экспорта до сериализации.
    /// - Output: дерево того же формата с очищенными строками.
    /// - What: скрывает ключи до экранирования. Имена полей фиксированы схемой.
    /// - Dependencies: SecretRedactor.
    private static func sanitizedJSON(_ value: Any) -> Any {
        if let string = value as? String { return SecretRedactor.redact(string) }
        if let array = value as? [Any] { return array.map(sanitizedJSON) }
        if let object = value as? [String: Any] { return object.mapValues(sanitizedJSON) }
        return value
    }

    /// Safe default file name for a save variant.
    /// Input: chat title + variant. Output: a name without path separators,
    /// with the variant's extension. Dependencies: none.
    /// - Input: `title` — String, `variant` — ChatExportVariant
    /// - Output: String
    /// - What: Safe default file name for a save variant. with the variant's extension. Dependencies: none.
    /// - Dependencies: `ChatExportVariant`, `CharacterSet`
    package static func fileName(title: String, variant: ChatExportVariant) -> String {
        let extensionName = variant.fileExtension ?? "txt"
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = SecretRedactor.redact(title)
            .components(separatedBy: forbidden)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = cleaned
            .split(separator: " ")
            .joined(separator: " ")
        let base = collapsed.isEmpty ? "chat" : String(collapsed.prefix(80))
        return "\(base).\(extensionName)"
    }

    /// The content for a variant, or nil when the chat has nothing to export.
    /// HTML is delegated to `ChatHTMLBook`.
    ///
    /// - Input: вариант экспорта, сообщения, заголовок и время.
    /// - Output: готовый текст или nil, если экспортировать нечего.
    /// - What: выбирает формат; секреты в ключах/выводе инструментов маскируются
    ///   (`SecretRedactor`) перед отдачей пользователю.
    /// - Dependencies: `plainText`, `json`, `markdown`, `ChatHTMLBook`,
    ///   `SecretRedactor`.
    package static func content(for variant: ChatExportVariant, messages: [Message],
                        title: String, exportedAt: Date = Date()) -> String? {
        let jsonVariant = variant == .copyFullJSON || variant == .saveJSON
        guard (jsonVariant && messages.contains { jsonProgressEntry($0) != nil })
                || hasContent(messages) else { return nil }
        let text: String
        switch variant {
        case .copyPlain, .saveText:
            text = plainText(messages: messages, includeCalls: false, includeResults: false)
        case .copyCalls:
            text = plainText(messages: messages, includeCalls: true, includeResults: false)
        case .copyResults:
            text = plainText(messages: messages, includeCalls: true, includeResults: true)
        case .copyFullJSON:
            text = json(messages: messages, title: title, exportedAt: exportedAt, full: true)
        case .saveMarkdown:
            text = markdown(messages: messages, title: title, exportedAt: exportedAt)
        case .saveJSON:
            text = json(messages: messages, title: title, exportedAt: exportedAt, full: false)
        case .saveHTML:
            text = ChatHTMLBook.render(messages: messages, title: SecretRedactor.redact(title), exportedAt: exportedAt)
        }
        return text
    }

    // MARK: - Full JSON

    /// - Input: сообщение чата.
    /// - Output: словарь со всеми полями сообщения для полного JSON.
    /// - What: явное `state` (streaming/finished/interrupted); у идущего хода незакрытый
    ///   ```tool блок вынесен из `content` и частей в `partialToolCall` (п. 7.5).
    /// - Dependencies: `ChatExportStreamingLogic`, `fullPart`, `roleName`, `iso`.
    private static func fullMessage(_ message: Message) -> [String: Any] {
        let split = ChatExportStreamingLogic.split(message)
        var dict: [String: Any] = [
            "id": message.id,
            "role": roleName(message.role),
            "content": split.content,
            "timestamp": iso(message.timestamp),
            "isFinished": message.isFinished,
            "state": ChatExportStreamingLogic.state(of: message),
            "reasoning": message.reasoning,
            "reasoningSegments": message.reasoningSegments,
            "parts": split.parts.map { part in
                fullPart(part, callState: ChatExportStreamingLogic.callState(of: part, in: message))
            }
        ]
        if let partial = split.partialToolCall { dict["partialToolCall"] = partial }
        if ChatExportStreamingLogic.hasIncompleteNativeToolCall(message) { dict["hasIncompleteNativeToolCall"] = true }
        if let agentName = message.agentName { dict["agentName"] = agentName }
        if let command = message.command { dict["command"] = command }
        if let summary = message.contextSummary { dict["contextSummary"] = summary }
        return dict
    }

    /// - Input: `part` и метка незавершённого вызова.
    /// - Output: JSON-словарь части.
    /// - What: маппит каждый вид части в тип и поля.
    /// - Dependencies: `MessagePartContent`.
    private static func fullPart(_ part: MessagePartContent, callState: String?) -> [String: Any] {
        switch part {
        case .text(let text):
            return ["type": "text", "text": text]
        case .reasoning(let text):
            return ["type": "reasoning", "text": text]
        case .toolCall(let name, let args, let result, let callID):
            var dict: [String: Any] = [
                "type": "tool_call", "name": name, "args": RawDiagnosticRedaction.redact(args)
            ]
            if let result { dict["result"] = RawDiagnosticRedaction.redact(result) }
            if let callID { dict["callID"] = callID }
            if let callState { dict["state"] = callState }
            return dict
        case .stepStart:
            return ["type": "step_start"]
        case .stepFinish:
            return ["type": "step_finish"]
        case .image(let base64, let mimeType):
            return ["type": "image", "mimeType": mimeType, "base64": base64]
        case .routeInfo(let chips):
            return ["type": "route_info", "chips": chips]
        case .compiledContext(let text):
            return ["type": "compiled_context", "text": text]
        case .orchestratorNote(let text):
            return ["type": "orchestrator_note", "text": text]
        case .contextAssembly(let report):
            var dict: [String: Any] = [
                "type": "context_assembly",
                "summary": report.summary,
                "entries": report.entries.map { entry -> [String: Any] in
                    var item: [String: Any] = [
                        "id": entry.id,
                        "key": entry.key,
                        "title": entry.title,
                        "request": entry.request,
                        "processing": entry.processing,
                        "result": entry.result,
                        "status": entry.status.rawValue
                    ]
                    if let duration = entry.durationMilliseconds {
                        item["durationMilliseconds"] = duration
                    }
                    return item
                }
            ]
            if let duration = report.durationMilliseconds {
                dict["durationMilliseconds"] = duration
            }
            return dict
        }
    }

    /// - Input: `role`.
    /// - Output: `user`, `assistant` или `system`.
    /// - What: строковое имя роли.
    /// - Dependencies: `MessageRole`.
    private static func roleName(_ role: MessageRole) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }

    /// - Input: `date`.
    /// - Output: ISO8601-строка.
    /// - What: форматирует дату.
    /// - Dependencies: `ISO8601DateFormatter`.
    private static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}
