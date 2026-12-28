import Foundation

import MyCoderCore
import MyCoderStorage
/// Compacts chat history when it is added to a context pack.
///
/// User directive 2026-11-08: the history section must not be a raw dump of
/// full messages and answers ("тупо текст"). Instead it must be a compact
/// chain of the real theses — key and non-key — each tagged with its status
/// (done / not done) AS THE CHAT ITSELF STATES IT. The extractor never
/// invents facts: everything in the output is derived from the chat's own
/// words, so the "по версии чата" requirement holds by construction.
///
/// This is deterministic (no model, no network), so it keeps the compiler's
/// "deterministic by construction" invariant and is fully unit-testable.
package enum HistoryCompactifier {

    /// The compacted history section body. Empty when there is nothing to
    /// compact (no user/assistant turns).
    /// - Input: `turns` — [ChatHistoryBuilder.Turn]
    /// - Output: String
    /// - What: The compacted history section body. Empty when there is nothing to compact (no user/assistant turns).
    /// - Dependencies: `ChatHistoryBuilder`, `Turn`
    package static func compact(_ turns: [ChatHistoryBuilder.Turn], language: AppLanguage = .russian) -> String {
        let ru = language == .russian
        let cleaned = turns.filter { $0.role == "user" || $0.role == "assistant" }
        guard !cleaned.isEmpty else { return "" }

        var lines: [String] = []
        let header = ru ? "История чата (сжатая, по версии чата; \(cleaned.count) ход\(plural(cleaned.count))):"
            : "Chat history summary (\(cleaned.count) turns):"
        lines.append(header)

        for (index, turn) in cleaned.enumerated() {
            let role = ru ? (turn.role == "user" ? "Пользователь" : "Ассистент") : turn.role.capitalized
            lines.append("\(index + 1). [\(role)]")
            let theses = theses(in: turn.content, role: turn.role)
            if theses.isEmpty {
                lines.append(ru ? "   - (без разборчивых тезисов)" : "   - (no readable points)")
            } else {
                for thesis in theses {
                    lines.append("   - \(thesis.render(language: language))")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Дословные последние обмены «вопрос → ответ» для принудительного
    /// сохранения в контексте (директива 2026-11-14): модель не должна
    /// забывать, о чём спрашивал пользователь и что было решено.
    ///
    /// Выбираются последние вопросительные user-ходы вместе с ответом
    /// ассистента; если вопросительных меньше `count`, хвост дополняется
    /// последними обменами без '?'.
    ///
    /// Вход: ходы чата, желаемое число пар, лимит символов на сообщение.
    /// Выход: текст блоков «Вопрос: … / Ответ: …».
    /// Зависимости: `ChatHistoryBuilder.Turn`.
    package static func recentExchanges(
        _ turns: [ChatHistoryBuilder.Turn],
        count: Int = 2,
        maxChars: Int = 600,
        language: AppLanguage = .russian
    ) -> String {
        let cleaned = turns.filter { $0.role == "user" || $0.role == "assistant" }
        guard !cleaned.isEmpty else { return "" }

        /// - Input: `text`.
        /// - Output: trimmed-текст, обрезанный до `maxChars` с «…».
        /// - What: нормализует и ограничивает длину.
        /// - Dependencies: `maxChars`.
        func trimmed(_ text: String) -> String {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.count > maxChars ? String(t.prefix(maxChars)) + "…" : t
        }

        var pairs: [(q: String, a: String)] = []
        for i in stride(from: cleaned.count - 1, through: 0, by: -1) {
            guard cleaned[i].role == "user",
                  cleaned[i].content.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?"),
                  i + 1 < cleaned.count, cleaned[i + 1].role == "assistant" else { continue }
            pairs.append((trimmed(cleaned[i].content), trimmed(cleaned[i + 1].content)))
            if pairs.count >= count { break }
        }
        var cursor = cleaned.count - 1
        while pairs.count < count && cursor > 0 {
            if cleaned[cursor].role == "assistant", cursor - 1 >= 0,
               cleaned[cursor - 1].role == "user" {
                let q = trimmed(cleaned[cursor - 1].content)
                let a = trimmed(cleaned[cursor].content)
                if !pairs.contains(where: { $0.q == q }) {
                    pairs.append((q, a))
                }
                cursor -= 2
            } else {
                cursor -= 1
            }
        }
        guard !pairs.isEmpty else { return "" }
        return pairs.reversed()
            .map { language == .russian ? "Вопрос: «\($0.q)»\nОтвет: \($0.a)" : "Question: \($0.q)\nAnswer: \($0.a)" }
            .joined(separator: "\n\n")
    }

    /// A single thesis line: `[статус][ключевость] текст`.
    /// Status is always present; keyness is tagged only when the thesis is key.
    package struct Thesis {
        package let text: String
        package let status: Status
        package let isKey: Bool

        package init(text: String, status: Status, isKey: Bool) {
            self.text = text
            self.status = status
            self.isKey = isKey
        }

        /// One rendered thesis line: `[статус][ключевость] текст`.
        /// - Input: нет
        /// - Output: String
        /// - What: One rendered thesis line: `[статус][ключевость] текст`.
        /// - Dependencies: нет
        package func render(language: AppLanguage = .russian) -> String {
            if language != .russian {
                let label = switch status {
                case .done: "done"
                case .notDone: "not done"
                case .open: "open question"
                }
                return "[\(label)] \(isKey ? "[key] " : "")\(text)"
            }
            let keyTag = isKey ? "[ключ.] " : ""
            return "[\(status.rawValue)] \(keyTag)\(text)"
        }
    }

    package enum Status: String {
        case done = "сделано"
        case notDone = "не сделано"
        case open = "открытый вопрос"
    }

    /// Split a message into theses and classify each. A thesis is one
    /// sentence-ish segment.
    /// - Input: `text` — String, `role` — String
    /// - Output: [Thesis]
    /// - What: Split a message into theses and classify each. A thesis is one sentence-ish segment.
    /// - Dependencies: `Thesis`
    package static func theses(in text: String, role: String) -> [Thesis] {
        let segments = splitSentences(text)
        var result: [Thesis] = []
        for segment in segments {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // Drop pure greetings / acknowledgements unless they carry content.
            if isFiller(trimmed) { continue }
            let status = classify(trimmed, role: role)
            let isKey = isKeyThesis(trimmed)
            result.append(Thesis(text: trimmed, status: status, isKey: isKey))
        }
        return result
    }

    // MARK: - Segmentation

    /// Split into sentences on `.`, `!`, `?` followed by whitespace. Avoid
    /// splitting inside paths ("file.swift", "v1.2") and abbreviations.
    /// - Input: `text` — String
    /// - Output: [String]
    /// - What: Split into sentences on `.`, `!`, `?` followed by whitespace. Avoid splitting inside paths ("file.swift", "v1.2") and abbreviations.
    /// - Dependencies: нет
    package static func splitSentences(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var result: [String] = []
        var current = ""
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            current.append(ch)
            var nextIndex = text.index(after: index)
            if ch == "." || ch == "!" || ch == "?" {
                // Don't split if the next char continues an identifier/abbrev
                // (e.g. "file.swift", "т.е.", "v1.2").
                if nextIndex < text.endIndex {
                    let next = text[nextIndex]
                    let isAbbrev = next.isLetter || next.isNumber || next == "_"
                    let isInToken = ch == "." && nextIndex < text.endIndex
                        && (next == "/" || next == "\\")
                    if isAbbrev || isInToken {
                        index = text.index(after: index)
                        continue
                    }
                }
            }
            // Commit when a sentence terminator is followed by whitespace/end.
            let isTerminator = ch == "." || ch == "!" || ch == "?"
            let atEnd = nextIndex >= text.endIndex
            let followedBySpace = nextIndex < text.endIndex && text[nextIndex].isWhitespace
            if isTerminator && (atEnd || followedBySpace) {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { result.append(piece) }
                current = ""
                // skip trailing whitespace
                while nextIndex < text.endIndex && text[nextIndex].isWhitespace {
                    nextIndex = text.index(after: nextIndex)
                }
                index = nextIndex
                continue
            }
            index = text.index(after: index)
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { result.append(tail) }
        return result
    }

    // MARK: - Status classification

    package static let doneMarkers: [String] = [
        "сделано", "сделал", "сделала", "готово", "готова",
        "реализован", "реализована", "реализовано", "реализовал",
        "исправлен", "исправлена", "исправлено", "исправил", "исправила",
        "написал", "написала", "написан", "написана", "написано",
        "добавил", "добавила", "добавлен", "добавлена", "добавлено",
        "обновил", "обновила", "обновлён", "обновлена", "обновлено",
        "удалил", "удалила", "удалён", "удалена", "удалено",
        "переименовал", "переименован", "переименовано",
        "проверил", "проверила", "проверено", "проверен", "проверена",
        "запустил", "запустила", "запущен", "запущена", "запущено",
        "прошёл", "прошла", "прошли", "прошло", "прошел", "прошла",
        "выполнил", "выполнено", "выполнен", "выполнена",
        "закоммитил", "закоммител", "закоммичен", "закоммичено",
        "собрал", "собрано", "собран", "собрана", "собрано",
        "подключил", "подключено", "подключен", "подключена",
        "установил", "установлен", "установлена", "установлено",
        "создал", "создала", "создан", "создана", "создано",
        "заменил", "заменила", "заменён", "заменена", "заменено",
        "рефакторил", "рефакторен", "рефакторено",
        "протестировал", "протестировано", "протестирован",
        "покрыл", "покрыто", "покрыт", "покрыта",
        "смержил", "смержено", "смёржено", "смержен",
        "✅", "☑", "OK", "завершено", "завершён", "завершена",
        "implemented", "done", "completed", "fixed", "added", "updated"
    ]

    package static let notDoneMarkers: [String] = [
        "нужно", "надо", "необходимо", "предстоит", "планирую", "планируем",
        "собираюсь", "собираемся", "собираюсь", "сначала", "затем", "потом",
        "далее", "ожидаю", "ожидаем", "подожди", "уточни", "уточните",
        "проверь", "проверьте", "сделай", "сделайте", "добавь", "добавьте",
        "исправь", "исправьте", "реализуй", "реализуйте", "выполни",
        "выполните", "запусти", "запустите", "попробуй", "попробуйте",
        "нужно будет", "надо будет", "обсудим", "обсудить", "тайм", "todo",
        "fixme", "TODO", "FIXME", "TBD", "WIP", "в процессе", "в работе",
        "продолжим", "продолжить", "дальше", "дальнейш", "следующий",
        "следующим", "следующ", "давай", "давайте", "хотел бы", "хотела бы",
        "хотелось бы", "было бы полезно", "стоит", "попробую", "попробуем",
        "v2", "вторая версия", "потом", "позже"
    ]

    /// - Input: тезис и роль.
    /// - Output: статус тезиса (открытый вопрос/решено/…).
    /// - What: вопрос по `?`/префиксу считает открытым, иначе анализирует текст.
    /// - Dependencies: `Status`.
    package static func classify(_ thesis: String, role: String) -> Status {
        let lower = thesis.lowercased()
        // A sentence that is itself a question is an open question.
        if thesis.trimmingCharacters(in: .whitespaces).hasSuffix("?")
            || lower.hasPrefix("вопрос") || lower.contains("уточни, пожалуйста") {
            return .open
        }
        // Done markers win unless a pending marker explicitly says otherwise
        // in the same sentence ("сделано, но ещё нужно …").
        let hasDone = doneMarkers.contains { lower.contains($0) }
        let hasNotDone = notDoneMarkers.contains { lower.contains($0) }
        if hasDone && !hasNotDone { return .done }
        if hasNotDone { return .notDone }
        if hasDone && hasNotDone { return .notDone }
        // Assistant turns that contain code blocks or explicit completion verbs
        // are treated as having done work; plain user asks are open.
        if role == "assistant" {
            if thesis.contains("```") || thesis.contains("`") {
                return .done
            }
            return .notDone
        }
        return .open
    }

    // MARK: - Keyness

    /// A thesis is key when it names a file, code identifier, tool, or a
    /// decision — things the next turn must not lose. Everything else
    /// (small talk, clarifications without decisions) is non-key.
    /// - Input: `thesis` — String
    /// - Output: Bool
    /// - What: A thesis is key when it names a file, code identifier, tool, or a decision — things the next turn must not lose. Everything else (small talk, clarifications without decisions) is non-key.
    /// - Dependencies: нет
    package static func isKeyThesis(_ thesis: String) -> Bool {
        let lower = thesis.lowercased()
        if containsPath(thesis) { return true }
        if lower.contains("решили") || lower.contains("решил") || lower.contains("решила")
            || lower.contains("выбрали") || lower.contains("выбрал") || lower.contains("выбрала")
            || lower.contains("договорились") || lower.contains("итог") || lower.contains("вывод")
            || lower.contains("решение") || lower.contains("план") {
            return true
        }
        if containsCodeIdentifier(thesis) { return true }
        // Tool names mention.
        let toolHints = ["тест", "тест ", "тесты", "сборк", "коммит", "бренч",
                         "пул", "pr", "модель", "провайдер", "api", "эндпоинт",
                         "endpoint", "файл", "функци", "класс", "структур", "метод"]
        for hint in toolHints where lower.contains(hint) { return true }
        return false
    }

    /// - Input: `text`.
    /// - Output: true, если есть токен, похожий на путь.
    /// - What: регулярка по `name.ext` и слэшам.
    /// - Dependencies: `NSRegularExpression`.
    package static func containsPath(_ text: String) -> Bool {
        // A path-like token: letters/numbers/underscore followed by a dot and
        // extension, or containing "/" with a letter before it.
        let pattern = #"[A-Za-z0-9_./\-]+\.[A-Za-z0-9]{1,8}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) != nil
    }

    /// - Input: `text`.
    /// - Output: true, если есть camelCase или `_identifier`.
    /// - What: две regex-альтернативы.
    /// - Dependencies: `NSRegularExpression`.
    package static func containsCodeIdentifier(_ text: String) -> Bool {
        // Contains an identifier with an uppercase letter after a lowercase one
        // (camelCase) or an underscore — typical of code names.
        let pattern = #"[a-z][A-Z][A-Za-z0-9]*|[_][A-Za-z0-9]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) != nil
    }

    // MARK: - Filler

    package static let fillerMarkers: [String] = [
        "привет", "здравствуй", "добрый день", "спасибо", "благодарю",
        "ок", "окей", "понятно", "понял", "поняла", "ясно", "угу",
        "хорошо", "отлично", "супер", "спс", "пожалуйста", "без проблем",
        "рад помочь", "рада помочь", "чем могу помочь", "как дела"
    ]

    /// - Input: `text`.
    /// - Output: true для коротких/служебных фраз.
    /// - What: длина <= 4 или совпадение с `fillerMarkers`.
    /// - Dependencies: `fillerMarkers`.
    package static func isFiller(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        if lower.count <= 4 { return true }
        for marker in fillerMarkers where lower == marker || lower.hasPrefix(marker + " ") {
            return true
        }
        return false
    }

    /// - Input: `n`.
    /// - Output: окончание «», «а» или «ов».
    /// - What: русское склонение по числу.
    /// - Dependencies: нет.
    private static func plural(_ n: Int) -> String {
        if n % 10 == 1 && n % 100 != 11 { return "" }
        if n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 12 || n % 100 > 14) { return "а" }
        return "ов"
    }
}
