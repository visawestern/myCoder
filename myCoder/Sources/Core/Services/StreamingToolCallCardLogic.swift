import Foundation

/// Живая карточка вызова инструмента, пока блок ещё печатается (книга, п. 7.1).
package struct StreamingToolCard: Equatable, Sendable {
    package let toolName: String
    package let target: String?
    package let bytes: Int
    package let elapsed: TimeInterval
    package let preview: String
    package let truncatedByLimit: Bool

    package init(toolName: String, target: String?, bytes: Int,
                 elapsed: TimeInterval, preview: String, truncatedByLimit: Bool) {
        self.toolName = toolName
        self.target = target
        self.bytes = max(0, bytes)
        self.elapsed = max(0, elapsed)
        self.preview = preview
        self.truncatedByLimit = truncatedByLimit
    }

    /// Размер для человека: 812 B, 12.4 KB, 1.2 MB.
    package var sizeText: String {
        let bytes = Double(self.bytes)
        if bytes < 1024 { return "\(self.bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", bytes / 1024) }
        return String(format: "%.1f MB", bytes / (1024 * 1024))
    }

    /// Одна строка карточки: инструмент, цель, размер, время.
    package var headline: String {
        var parts = ["🔧", toolName]
        if let target, !target.isEmpty { parts.append(target) }
        parts.append(sizeText)
        parts.append("\(Int(elapsed)) s")
        return parts.joined(separator: " · ")
    }

    /// Строка с пометкой обрыва лимитом вывода (п. 1.1).
    package var truncatedHeadline: String {
        truncatedByLimit ? headline + " · " + L.t("cut by the output limit") : headline
    }
}

/// Разбор частичного ответа модели: если в тексте есть незакрытый ```tool
/// блок, пользователь должен видеть, что именно генерируется, а не только
/// «Генерация...» (книга, п. 7.1).
///
/// Input: накопленный текст ответа и время начала блока.
/// Output: карточка вызова или nil, когда незакрытого блока нет.
/// Dependencies: нет (чистая логика).
package enum StreamingToolCallCardLogic {

    /// - Input: частичный текст, момент появления карточки, «сейчас» и
    ///   признак обрыва лимитом вывода.
    /// - Output: карточка незакрытого блока или nil.
    /// - What: разбирает последний незакрытый ```tool блок: имя инструмента,
    ///   цель, накопленный размер, прошедшее время и превью хвоста.
    /// - Dependencies: `lastOpenFence`, `toolName`, `targetValue`, `contentSoFar`.
    package static func card(from partial: String,
                             startedAt: Date?,
                             now: Date,
                             truncatedByLimit: Bool = false) -> StreamingToolCard? {
        guard let fence = lastOpenFence(in: partial) else { return nil }
        let block = String(partial[fence...].dropFirst("```tool".count)
            .drop(while: { $0 == "\n" || $0 == "\r" }))
        let firstLine = block.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        let name = toolName(in: firstLine, block: block)
        guard !name.isEmpty else { return nil }
        let target = targetValue(in: block)
        let content = contentSoFar(in: block)
        let preview = previewText(content)
        return StreamingToolCard(
            toolName: name,
            target: target,
            bytes: block.utf8.count,
            elapsed: startedAt.map { now.timeIntervalSince($0) } ?? 0,
            preview: preview,
            truncatedByLimit: truncatedByLimit
        )
    }

    /// - Input: накопленный текст ответа.
    /// - Output: позиция последнего открытого блока ```tool или nil.
    /// - What: блок считается закрытым, если после него есть строка с ```.
    /// - Dependencies: нет.
    package static func lastOpenFence(in text: String) -> String.Index? {
        var searchStart = text.startIndex
        var lastOpen: String.Index?
        while let range = text.range(of: "```tool", range: searchStart..<text.endIndex) {
            lastOpen = range.lowerBound
            searchStart = range.upperBound
        }
        guard let open = lastOpen else { return nil }
        // Блок закрыт, если после него есть строка, начинающаяся с ```.
        // Экранированные ``` внутри содержимого файла (маркдаун в JSON-строке)
        // строками не являются и блок не закрывают.
        let after = text[open...].dropFirst("```tool".count)
        let closed = after.split(separator: "\n", omittingEmptySubsequences: false)
            .dropFirst()
            .contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
        return closed ? nil : open
    }

    /// - Input: первая строка блока и весь блок.
    /// - Output: имя известного инструмента или пустая строка.
    /// - What: понимает JSON (`"name": "write_file"`) и сокращённую запись.
    /// - Dependencies: `WebEmulatedTool.allCases`, `match`.
    private static func toolName(in firstLine: String, block: String) -> String {
        let known = WebEmulatedTool.allCases.map(\.rawValue)
        if let jsonName = match(#""name"\s*:\s*"([A-Za-z0-9_\-]+)""#, in: block), known.contains(jsonName) {
            return jsonName
        }
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        if let first = trimmed.split(separator: " ").first {
            let candidate = String(first).trimmingCharacters(in: CharacterSet(charactersIn: "{\"',"))
            if known.contains(candidate) { return candidate }
        }
        return known.first { trimmed.hasPrefix($0) } ?? ""
    }

    /// - Input: текст блока вызова.
    /// - Output: значение первого найденного ключа-цели или nil.
    /// - What: для карточки важен путь/команда/запрос, а не весь JSON.
    /// - Dependencies: `match`, `unescape`.
    private static func targetValue(in block: String) -> String? {
        for key in ["path", "command", "query", "pattern", "url", "branch", "message"] {
            if let value = match(#""\#(key)"\s*:\s*"((?:[^"\\]|\\.)+)""#, in: block) {
                return unescape(value)
            }
        }
        return nil
    }

    /// - Input: текст блока вызова.
    /// - Output: накопленное содержимое файла (поле content) или весь блок.
    /// - What: показывает, что именно печатается, даже если JSON ещё не закрыт.
    /// - Dependencies: `unescape`.
    private static func contentSoFar(in block: String) -> String {
        if let range = block.range(of: #""content"\s*:\s*""#) {
            var text = String(block[range.upperBound...])
            if let close = text.range(of: #""\s*[,}]"#) {
                text = String(text[..<close.lowerBound])
            }
            return unescape(text)
        }
        return block
    }

    /// - Input: накопленный текст содержимого.
    /// - Output: последние непустые строки, не длиннее 240 символов.
    /// - What: свёрнутое превью того, что модель пишет прямо сейчас.
    /// - Dependencies: нет.
    private static func previewText(_ content: String) -> String {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let tail = lines.suffix(3).joined(separator: "\n")
        let limit = 240
        if tail.count <= limit { return tail }
        return "…" + String(tail.suffix(limit))
    }

    /// - Input: экранированный фрагмент JSON-строки.
    /// - Output: текст с реальными переводами строк и кавычками.
    /// - What: минимальный набор escape-последовательностей для превью.
    /// - Dependencies: нет.
    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "\t")
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    /// - Input: регулярное выражение и текст.
    /// - Output: первая захваченная группа или nil.
    /// - What: общий помощник разбора JSON-подобных полей частичного блока.
    /// - Dependencies: `NSRegularExpression`.
    private static func match(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}
