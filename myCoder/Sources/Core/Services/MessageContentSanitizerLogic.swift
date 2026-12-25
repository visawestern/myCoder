import Foundation

package enum MessageContentSanitizerLogic {
    private static let systemReminderPattern = #"(?s)<system-reminder>.*?</system-reminder>"#

    /// - Input: текст.
    /// - Output: текст без system-reminder и лишних краёв.
    /// - What: вырезает служебные вставки регуляркой и тримит.
    /// - Dependencies: `systemReminderPattern`.
    package static func sanitizedForDisplay(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let regex = try? NSRegularExpression(pattern: systemReminderPattern) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let stripped = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        // Inline <think> blocks belong in the thinking spoiler, not the answer.
        let thinkCleaned = ThinkTagLogic.extract(from: stripped).cleaned
        // Сырые блоки вызовов (DSML/Anthropic/```tool) и служебные статусы
        // не должны попадать в пузырь: вызовы живут в tool-call частях.
        // Это же чистит уже сохранённые сообщения при отображении.
        let visible = ToolProtocolStripping.visibleText(from: thinkCleaned)
        // Служебные токены MiniMax разделителей ходов — мусор в пузыре.
        let noMiniMax = ToolProtocolStripping.stripMiniMaxTokens(visible)
        // Литеральные \n из double-encoded ответов — в настоящие переводы
        // строк; нераспознанные escape (пути) остаются печатными.
        return SmartEscapeLogic.decodeOutsideFences(noMiniMax)
    }

    /// - Input: текст.
    /// - Output: очищенный текст или nil, если пусто.
    /// - What: оборачивает sanitizedForDisplay.
    /// - Dependencies: `sanitizedForDisplay`.
    package static func sanitizedTextPart(_ text: String) -> String? {
        let cleaned = sanitizedForDisplay(text)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// - Input: тексты частей и запасной текст.
    /// - Output: видимые тексты или fallback.
    /// - What: очищает части и подставляет fallback, если ничего не осталось.
    /// - Dependencies: `sanitizedTextPart`.
    package static func displayTexts(partTexts: [String], fallback: String) -> [String] {
        let visibleParts = partTexts.compactMap(sanitizedTextPart)
        if !visibleParts.isEmpty {
            return visibleParts
        }
        guard let fallbackText = sanitizedTextPart(fallback) else {
            return []
        }
        return [fallbackText]
    }
}

/// Inline `<think>...</think>` reasoning that some models (Qwen, DeepSeek,
/// free-tier routers) emit directly in the answer text instead of a separate
/// reasoning channel. Without handling, stray tags like `</think>` leak into
/// the rendered bubble. Closed blocks move to the thinking spoiler; lone
/// tags are deleted; fenced code is never touched.
package enum ThinkTagLogic {
    private static let closedPattern = #"(?i)<think\s*>(.*?)</think\s*>"#
    private static let strayPattern = #"(?i)</?think\s*>"#

    /// Split inline think blocks out of model text.
    /// - Closed `<think>…</think>` pairs: inner text → `thinking`, removed.
    /// - Stray tags without a pair: deleted, surrounding text kept.
    /// - Unclosed opener (mid-stream truncation): tag deleted, text stays
    ///   visible rather than vanishing into the spoiler.
    /// - Input: `text` — String
    /// - Output: (cleaned: String, thinking: [String])
    /// - What: Split inline think blocks out of model text. - Closed `<think>…</think>` pairs: inner text → `thinking`, removed. - Stray tags without a pair: deleted, surrounding text kept. - Unclosed opener (mid-stream truncation): tag deleted, text stays visible rather than vanishing into the spoiler.
    /// - Dependencies: нет
    package static func extract(from text: String) -> (cleaned: String, thinking: [String]) {
        var thinking: [String] = []
        // Process line runs outside fenced code blocks only.
        var outLines: [String] = []
        var buffer: [String] = []
        var inFence = false
        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет буфер как чанк, вырезая незакрытые thinking-блоки.
        /// - Dependencies: `stripUnfenced`, `buffer`, `thinking`.
        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            let chunk = buffer.joined(separator: "\n")
            let (cleanedChunk, found) = stripUnfenced(chunk)
            thinking.append(contentsOf: found)
            outLines.append(cleanedChunk)
            buffer = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flushBuffer()
                inFence.toggle()
                outLines.append(line)
            } else if inFence {
                outLines.append(line)
            } else {
                buffer.append(line)
            }
        }
        flushBuffer()
        return (outLines.joined(separator: "\n"), thinking)
    }

    /// Thinking chunks joined for the spoiler, or "" when there is none.
    /// - Input: `text` — String
    /// - Output: String
    /// - What: Thinking chunks joined for the spoiler, or "" when there is none.
    /// - Dependencies: нет
    package static func inlineThinking(in text: String) -> String {
        // Every supported tag requires an ASCII '<'. Scan bytes rather than
        // Characters so a combining mark cannot hide that delimiter.
        guard text.utf8.contains(0x3C) else { return "" }
        return extract(from: text).thinking.joined(separator: "\n\n")
    }

    /// - Input: текст.
    /// - Output: очищенный текст и найденные thinking-фрагменты.
    /// - What: вырезает незакрытые блоки размышлений.
    /// - Dependencies: `closedPattern`.
    private static func stripUnfenced(_ text: String) -> (String, [String]) {
        var thinking: [String] = []
        var result = text
        if let regex = try? NSRegularExpression(
            pattern: closedPattern,
            options: [.dotMatchesLineSeparators]
        ) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                if match.numberOfRanges >= 2,
                   let inner = Range(match.range(at: 1), in: result) {
                    thinking.insert(String(result[inner]), at: 0)
                }
                if let whole = Range(match.range(at: 0), in: result) {
                    result.removeSubrange(whole)
                }
            }
        }
        if let stray = try? NSRegularExpression(pattern: strayPattern) {
            let ns = result as NSString
            result = stray.stringByReplacingMatches(
                in: result,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            )
        }
        return (result, thinking)
    }
}

package enum OpenCodeToolStatusLogic {
    /// - Input: статус и вывод.
    /// - Output: true для running/pending/in_progress/started.
    /// - What: нормализует статус и проверяет по списку.
    /// - Dependencies: нет.
    package static func isPending(status: String?, output: String?) -> Bool {
        let normalized = status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch normalized {
        case "running", "pending", "in_progress", "started":
            return true
        case "completed", "complete", "done", "success", "finished":
            return false
        case "error", "failed", "cancelled", "canceled":
            return false
        default:
            break
        }
        if let output, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return normalized.isEmpty || normalized == "running"
    }

    /// - Input: состояние тула.
    /// - Output: текст вывода или nil.
    /// - What: пробует стандартные ключи (output/result/…); первый найденный
    ///   `output` или `result` решает, даже если он пуст.
    /// - Dependencies: `displayText`.
    package static func extractOutput(from state: [String: JSONValue]?) -> String? {
        guard let state else { return nil }
        // Standard keys
        if let value = state["output"]?.stringValue, !value.isEmpty { return value }
        if let value = state["result"]?.stringValue, !value.isEmpty { return value }
        if let value = state["output"] { return displayText(value) }
        if let value = state["result"] { return displayText(value) }
        if let metadata = state["metadata"], metadata.objectValue != nil { return displayText(metadata) }

        // agentRouter/OmniRouter format: result может быть в content/message/data/text
        for key in ["content", "message", "data", "text", "response"] {
            if let value = state[key]?.stringValue, !value.isEmpty { return value }
        }

        // OpenAI tool call format: function { arguments, name, output }
        if let function = state["function"]?.objectValue {
            if let value = function["output"]?.stringValue, !value.isEmpty { return value }
            // arguments — это входные данные, но для agentRouter может быть ответом
            if let value = function["arguments"]?.stringValue, !value.isEmpty { return value }
        }

        return nil
    }

    /// - Input: значение вывода.
    /// - Output: JSON с отступами для объекта и массива, непустая строка как есть, иначе nil.
    /// - What: показывает структурный вывод читаемо.
    /// - Dependencies: `JSONValue.prettyJSONText`.
    private static func displayText(_ value: JSONValue) -> String? {
        switch value {
        case .object, .array: return value.prettyJSONText
        case .string(let text): return text.isEmpty ? nil : text
        default: return nil
        }
    }
}
