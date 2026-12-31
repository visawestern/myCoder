import Foundation

/// Живая карточка вызова инструмента, пока блок ещё печатается (книга, п. 7.1).
package struct StreamingToolCard: Equatable, Sendable {
    package enum Origin: Equatable, Sendable {
        case unspecified, textFence, nativeToolCall
    }

    package let origin: Origin
    package let toolName: String
    package let target: String?
    package let bytes: Int
    package let elapsed: TimeInterval
    package let preview: String
    package let truncatedByLimit: Bool

    package init(toolName: String, target: String?, bytes: Int,
                 elapsed: TimeInterval, preview: String, truncatedByLimit: Bool,
                 origin: Origin = .unspecified) {
        self.origin = origin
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
    package var headline: String { title(seconds: elapsed) }

    /// - Input: время с момента последнего полученного фрагмента.
    /// - Output: заголовок карточки с текущей длительностью.
    /// - What: обновляет таймер при паузах и замораживает при обрыве.
    /// - Dependencies: truncatedHeadline, title.
    package func displayHeadline(after interval: TimeInterval) -> String {
        truncatedByLimit ? truncatedHeadline : title(seconds: elapsed + max(0, interval))
    }

    /// - Input: время с начала вызова.
    /// - Output: строка с названием инструмента, целью, размером и временем.
    /// - What: одинаковое представление для живого и последнего среза.
    /// - Dependencies: sizeText.
    private func title(seconds: TimeInterval) -> String {
        var parts = ["🔧", toolName]
        if let target, !target.isEmpty { parts.append(target) }
        parts.append(sizeText)
        parts.append("\(Int(seconds)) s")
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
    /// - Dependencies: toolFences, card(block:startedAt:now:truncatedByLimit:).
    package static func card(from partial: String,
                             startedAt: Date?,
                             now: Date,
                             truncatedByLimit: Bool = false) -> StreamingToolCard? {
        guard let fence = toolFences(in: partial).last,
              !fence.closed || truncatedByLimit else { return nil }
        return card(block: partial[fence.range], startedAt: startedAt, now: now,
                    truncatedByLimit: truncatedByLimit)
    }

    /// - Input: один внешний блок tool до закрывающего маркера и часы.
    /// - Output: карточка этого вызова или nil.
    /// - What: обрабатывает также последний фрагмент, закрывающий блок.
    /// - Dependencies: StreamingJSONFields, card(name:arguments:fields:startedAt:now:truncatedByLimit:).
    static func card(block source: Substring, startedAt: Date?, now: Date,
                     truncatedByLimit: Bool) -> StreamingToolCard? {
        let block = String(source.dropFirst("```tool".count)
            .drop(while: \.isWhitespace))
        // Text wrappers can put unrelated data around the actual arguments.
        // Count only those arguments. Avoid newly bringing raw values into
        // view by shrinking the former envelope's tail preview.
        let prefix = block.prefix(while: { !$0.isWhitespace && $0 != "{" })
        if WebToolProtocolEmulator.canonicalToolName(String(prefix)) != nil {
            let arguments = String(block.dropFirst(prefix.count))
            return card(name: String(prefix), preview: (StreamingJSONFields.argumentByteCount(in: arguments), ""),
                        fields: StreamingJSONFields.strings(in: arguments), startedAt: startedAt,
                        now: now, truncatedByLimit: truncatedByLimit, origin: .textFence)
        }
        guard let decoded = StreamingJSONFields.call(in: block) else { return nil }
        return card(name: decoded.name, preview: (decoded.scope.byteCount, ""), fields: decoded.arguments,
                    startedAt: startedAt, now: now, truncatedByLimit: truncatedByLimit, origin: .textFence)
    }

    /// - Input: имя нативного инструмента и ещё не обязательно закрытый JSON.
    /// - Output: карточка с размером данных в байтах UTF-8.
    /// - What: сопоставляет имена полей с теми же ключами, что и исполнитель.
    /// - Dependencies: WebToolProtocolEmulator, StreamingJSONFields, SecretRedactor.
    package static func card(name: String, arguments: String, startedAt: Date?, now: Date,
                             truncatedByLimit: Bool) -> StreamingToolCard? {
        return card(name: name, preview: (arguments.utf8.count, arguments),
                    fields: StreamingJSONFields.strings(in: arguments), startedAt: startedAt,
                    now: now, truncatedByLimit: truncatedByLimit, origin: .nativeToolCall)
    }

    /// - Input: имя, ленивое превью аргументов, строки выбранного объекта и часы.
    /// - Output: живая карточка для известного инструмента.
    /// - What: канонизирует аргументы, показывает размер UTF-8 и маскирует хвост.
    /// - Dependencies: WebToolProtocolEmulator, SecretRedactor, previewText.
    private static func card(name: String, preview: @autoclosure () -> (bytes: Int, text: String),
                             fields parsed: [String: String],
                             startedAt: Date?, now: Date, truncatedByLimit: Bool,
                             origin: StreamingToolCard.Origin) -> StreamingToolCard? {
        guard let canonical = WebToolProtocolEmulator.canonicalToolName(name),
              let tool = WebEmulatedTool(rawValue: canonical) else { return nil }
        let fields = WebToolProtocolEmulator.normalizedArguments(for: tool, from: parsed)
        let target: String?
        if tool == .listDir {
            // This is a partial display, not execution: the executor's default
            // "." must not be presented as an observed path. A conflicting
            // string projection cannot identify one target either.
            let observedPath = parsed.keys.contains(where: ListDirectoryPathArguments.isPathAlias)
            target = observedPath && ListDirectoryPathArguments.violation(parsed) == nil ? fields["path"] : nil
        } else {
            target = ["path", "command", "query", "pattern", "url", "branch", "message"]
                .compactMap { fields[$0] }.first
        }
        let payload: (bytes: Int, text: String)
        if let fileField = tool.streamingFileBodyField {
            let content = fields[fileField] ?? ""
            payload = (content.utf8.count, content)
        } else {
            payload = preview()
        }
        return StreamingToolCard(
            toolName: canonical,
            target: target.map { SecretRedactor.redact($0) },
            bytes: payload.bytes,
            elapsed: startedAt.map { now.timeIntervalSince($0) } ?? 0,
            preview: previewText(SecretRedactor.redact(payload.text)),
            truncatedByLimit: truncatedByLimit,
            origin: origin
        )
    }

    /// - Input: накопленный текст ответа.
    /// - Output: позиция последнего открытого блока ```tool или nil.
    /// - What: смотрит только на начало строк; примеры внутри обычных Markdown-блоков
    ///   пропускаются до отдельной закрывающей строки соответствующей длины.
    /// - Dependencies: isIndent.
    package static func lastOpenFence(in text: String) -> String.Index? {
        guard let last = toolFences(in: text).last, !last.closed else { return nil }
        return last.range.lowerBound
    }

    struct ToolFence {
        let range: Range<String.Index>
        let closed: Bool
    }

    /// - Input: текущий накопленный ответ.
    /// - Output: диапазоны внешних вызовов tool в порядке появления.
    /// - What: фиксирует закрытые блоки для финального подсчёта байтов,
    ///   отличая их от следующего вызова в том же обновлении.
    /// - Dependencies: isIndent.
    static func toolFences(in text: String) -> [ToolFence] {
        guard text.contains("```tool") else { return [] }
        var blocks: [ToolFence] = []
        let bytes = text.utf8
        var start = bytes.startIndex
        var fence: (marker: UInt8, width: Int)?
        var toolStart: String.Index?
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(of: 0x0A) ?? bytes.endIndex
            var line = bytes[start..<end]
            start = end == bytes.endIndex ? end : bytes.index(after: end)
            if line.last == 0x0D { line = line.dropLast() } // CRLF
            let body = line.drop(while: isIndent)
            guard let marker = body.first, marker == 0x60 || marker == 0x7E else { continue }
            let run = body.prefix(while: { $0 == marker })
            guard run.count >= 3 else { continue }
            let info = body[run.endIndex...]
            if let active = fence {
                if marker == active.marker, run.count >= active.width, info.allSatisfy(isIndent) {
                    if let open = toolStart {
                        blocks.append(ToolFence(range: open..<body.startIndex, closed: true))
                    }
                    fence = nil
                    toolStart = nil
                }
            } else {
                let tool = marker == 0x60 && run.count == 3 && info.starts(with: "tool".utf8)
                    && (info.dropFirst(4).first.map(isIndent) ?? true)
                // Строка с парными маркерами (```пример```) — это код в тексте, не заголовок.
                if !tool && marker == 0x60 && info.contains(marker) { continue }
                fence = (marker, run.count)
                toolStart = tool ? body.startIndex : nil
            }
        }
        if let open = toolStart {
            blocks.append(ToolFence(range: open..<text.endIndex, closed: false))
        }
        return blocks
    }

    /// - Input: байт UTF-8.
    /// - Output: true для пробела и табуляции.
    /// - What: отделяет отступ или горизонтальный разделитель от содержимого строки.
    /// - Dependencies: нет.
    private static func isIndent(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09
    }

    /// - Input: содержимое без секретов.
    /// - Output: последние три непустые строки, до 240 символов.
    /// - What: ограничивает объём данных, остающийся в карточке.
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
}

extension WebEmulatedTool {
    /// The displayed payload is file content, not serialized arguments, for these tools.
    var streamingFileBodyField: String? {
        switch self {
        case .writeFile, .appendFile: "content"
        case .editFile: "new"
        default: nil
        }
    }
}
