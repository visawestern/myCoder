import Foundation

import MyCoderCore
import MyCoderStorage
/// Builds a portable transcript for the sidebar's Share / Export actions.
/// Pure and stable so both can render identical content.
package enum SessionTranscriptLogic {
    /// - Input: заголовок, сообщения, дата экспорта.
    /// - Output: markdown-транскрипт чата.
    /// - What: собирает заголовок, дату и сообщения по ролям, скрывая секреты.
    /// - Dependencies: `Message`, `ISO8601DateFormatter`, `SecretRedactor`.
    package static func markdown(title: String, messages: [Message], exportedAt: Date = Date()) -> String {
        var lines: [String] = ["# \(SecretRedactor.redact(title))", ""]
        let formatter = ISO8601DateFormatter()
        lines.append("_Exported from myCoder on \(formatter.string(from: exportedAt))_")
        lines.append("")

        for message in messages {
            let role: String
            switch message.role {
            case .user: role = "User"
            case .assistant: role = "Assistant"
            case .system: role = "System"
            }
            let body = bodyText(for: message)
            guard !body.isEmpty else { continue }
            lines.append("## \(role)")
            lines.append(body)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Content plus tool interactions. Tool calls are part of what happened in
    /// the chat and must survive export even when `content` is empty.
    /// - Input: `message` — Message
    /// - Output: String
    /// - What: Content plus tool interactions, with secrets removed before formatting.
    /// - Dependencies: `Message`, `SecretRedactor`, `RawDiagnosticRedaction`.
    package static func bodyText(for message: Message) -> String {
        var chunks: [String] = []
        let content = SecretRedactor.redact(message.content).trimmingCharacters(in: .whitespacesAndNewlines)
        if !content.isEmpty { chunks.append(content) }

        for part in message.parts {
            switch part {
            case .toolCall(let name, let args, let result, _):
                var line = "`tool: \(SecretRedactor.redact(name))`"
                if !args.isEmpty { line += " \(RawDiagnosticRedaction.redact(args))" }
                if let result, !result.isEmpty {
                    line += "\n```\n\(RawDiagnosticRedaction.redact(result))\n```"
                }
                chunks.append(line)
            case .image:
                chunks.append("[image]")
            case .orchestratorNote(let text):
                chunks.append(SecretRedactor.redact(text))
            case .text, .reasoning, .stepStart, .stepFinish, .routeInfo, .compiledContext, .contextAssembly:
                break
            }
        }
        return chunks.joined(separator: "\n\n")
    }

    /// Filesystem-safe file name for the export panel.
    /// - Input: `title` — String
    /// - Output: String
    /// - What: Cleans the export file name after masking secrets in the title.
    /// - Dependencies: `CharacterSet.alphanumerics`, `CharacterSet`, `SecretRedactor`.
    package static func fileName(title: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let cleaned = SecretRedactor.redact(title).unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "-" }
            .reduce(into: "") { $0.append($1) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? "chat-transcript" : cleaned
        return "\(String(base.prefix(60))).md"
    }
}
