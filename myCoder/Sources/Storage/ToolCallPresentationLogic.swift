import Foundation
import MyCoderCore

package struct ToolCallArgumentSection: Identifiable, Equatable {
    package let key: String
    package let value: String

    package init(key: String, value: String) {
        self.key = key
        self.value = value
    }

    package var id: String { key }
}

package struct ToolCallInspectorStep: Identifiable {
    package let id: String
    package let name: String
    package let args: String
    package let result: String?
    /// Идентификатор вызова (callID) — ключ, по которому результат хранится
    /// в `ToolResultStore` и БД. `nil` допустим для шагов без callID
    /// (тогда ключом хранилища служит `id`).
    package let callID: String?
    /// True, когда результат вызова существует в хранилище (БД или
    /// `ToolResultStore`), но ещё не загружен в `result`. Позволяет
    /// отличать «ещё не загружен» от «результата нет вовсе» — например,
    /// при ленивой загрузке истории без текстов результатов тулов.
    package let hasStoredResult: Bool

    package init(
        id: String,
        name: String,
        args: String,
        result: String?,
        callID: String? = nil,
        hasStoredResult: Bool = false
    ) {
        self.id = id
        self.name = name
        self.args = args
        self.result = result
        self.callID = callID
        self.hasStoredResult = hasStoredResult
    }
}

package enum ToolCallInspectorLogic {
    /// - Input: шаги.
    /// - Output: заголовок «имя · N steps» или Execution.
    /// - What: берёт title первого шага и добавляет число шагов.
    /// - Dependencies: `title`.
    package static func headerTitle(for steps: [ToolCallInspectorStep]) -> String {
        guard let first = steps.first else { return "Execution" }
        let title = ToolCallPresentationLogic.title(name: first.name, args: first.args)
        guard steps.count > 1 else { return title }
        return "\(title) · \(steps.count) steps"
    }

    /// Завершён ли набор шагов: у каждого шага либо уже загружен текст
    /// результата (`result != nil`), либо результат существует в хранилище
    /// (`hasStoredResult`) — незагруженный, но существующий результат не
    /// делает шаг «активным».
    /// - Input: `steps` — [ToolCallInspectorStep]
    /// - Output: Bool
    /// - What: Завершён ли набор шагов: у каждого шага либо уже загружен текст результата (`result != nil`), либо результат существует в хранилище (`hasStoredResult`) — незагруженный, но существующий результат не делает шаг «активным».
    /// - Dependencies: `ToolCallInspectorStep`
    package static func isComplete(_ steps: [ToolCallInspectorStep]) -> Bool {
        !steps.isEmpty && steps.allSatisfy { $0.result != nil || $0.hasStoredResult }
    }

    /// Активный тул живого хода: сообщение ещё не завершено (`!isFinished`)
    /// и хотя бы один шаг не завершён. Такой спойлер обязан быть раскрыт на
    /// полную, пока в него пишется, и закрывается сам, когда шаг завершён
    /// (owner directive 2026-12-07). Раньше проверялся флаг текстового
    /// стриминга, который падает между итерациями тулов, — из-за этого
    /// первый вызов был открыт, а остальные рождались закрытыми навсегда.
    ///
    /// - Input: `isLive` — ход жив (`!message.isFinished`); `steps` — шаги.
    /// - Output: true, пока идёт запись в спойлер.
    /// - What: живой ход и незавершённые шаги; пустой набор не активен.
    /// - Dependencies: `isComplete`.
    package static func isActive(isLive: Bool,
                         steps: [ToolCallInspectorStep]) -> Bool {
        isLive && !steps.isEmpty && !isComplete(steps)
    }

    /// Шаг завершился ошибкой: результат есть, но это отказ/валидация хоста.
    ///
    /// - Input: шаг инспектора.
    /// - Output: true при error-результате (validation error / error:).
    /// - What: делегирует распознаванию `ToolCallPresentationLogic`.
    /// - Dependencies: `ToolCallPresentationLogic.looksLikeToolError`.
    package static func isFailed(_ step: ToolCallInspectorStep) -> Bool {
        guard let result = step.result else { return false }
        return ToolCallPresentationLogic.looksLikeToolError(result)
    }

    /// Есть ли среди шагов ошибочный результат.
    ///
    /// - Input: шаги инспектора.
    /// - Output: true, если хотя бы один шаг — `isFailed`.
    /// - What: шапка группы тогда показывает ошибку вместо зелёного done.
    /// - Dependencies: `isFailed`.
    package static func hasFailure(_ steps: [ToolCallInspectorStep]) -> Bool {
        steps.contains(where: isFailed)
    }
    /// - Input: шаги инспектора.
    /// - Output: текст для копирования.
    /// - What: нумерует шаги и добавляет аргументы и результат.
    /// - Dependencies: `ToolCallInspectorStep`.
    package static func copyText(for steps: [ToolCallInspectorStep]) -> String {
        steps.enumerated().map { index, step in
            var chunks = [
                "\(index + 1). \(step.name)",
                "Arguments:",
                ToolCallPresentationLogic.presentableArguments(step.args),
            ]
            if let result = step.result, !result.isEmpty {
                chunks.append(contentsOf: ["Result:", result])
            }
            return chunks.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

package enum ToolCallPresentationLogic {

    /// Похож ли результат тула на отказ/ошибку хоста.
    ///
    /// - Input: executed tool result text.
    /// - Output: true for `validation error:` / `error:` prefixes.
    /// - What: catches validation failures and host refusals that used to
    ///   render as green "completed" steps (owner report 2026-12-07);
    ///   ordinary output merely containing "error:" mid-line is not matched.
    /// - Dependencies: none.
    package static func looksLikeToolError(_ result: String) -> Bool {
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("validation error:") || trimmed.hasPrefix("error:")
    }

    /// Max width of the "what it reads/writes" summary in a plan-tool header.
    /// Longer content is cut with an ellipsis so the header always fits one
    /// line (user directive 2026-11-10, T1).
    package static let planSummaryMaxWidth = 80

    /// Plan/checklist tools always keep their real tool name plus a one-line
    /// summary of what the call reads or writes. The generic
    /// contains("read")/contains("write") heuristics in `title` used to render
    /// `todo_read` as "Reading file" and `todo_write`/`task_create` as
    /// "Writing code" (T1 bug).
    ///
    /// Вход: имя инструмента в любом алиасе (todoread, read_todos, …) и
    /// JSON-строка аргументов.
    /// Выход: заголовок вида «todo_read · reads checklist + plan» или nil для
    /// непла новых инструментов.
    /// Зависимости: `WebToolProtocolEmulator.canonicalToolName`, `WebEmulatedTool`.
    package static func planToolTitle(name: String, args: String) -> String? {
        guard let canonical = WebToolProtocolEmulator.canonicalToolName(name),
              let tool = WebEmulatedTool(rawValue: canonical) else { return nil }
        switch tool {
        case .todoRead:
            return "todo_read · reads checklist + plan"
        case .taskList:
            return "task_list · reads the step list"
        case .todoWrite:
            let items = planItems(from: args)
            guard let first = items.first.flatMap(planItemText) else {
                return "todo_write · writes the checklist"
            }
            return "todo_write · writes checklist (\(items.count)): \(oneLineTruncated(first))"
        case .taskCreate:
            guard let content = planArgument(args, keys: ["content", "title", "description", "task", "text"]) else {
                return "task_create · adds a plan step"
            }
            return "task_create · adds step: \(oneLineTruncated(content))"
        case .taskUpdate:
            let id = planArgument(args, keys: ["id"])
            let status = planArgument(args, keys: ["status"])
            let content = planArgument(args, keys: ["content", "title", "description"])
            if let id {
                if let status {
                    return "task_update · step \(oneLineTruncated(id)) → \(oneLineTruncated(status))"
                }
                if let content {
                    return "task_update · step \(oneLineTruncated(id)): \(oneLineTruncated(content))"
                }
                return "task_update · step \(oneLineTruncated(id))"
            }
            if let status {
                return "task_update · sets status \(oneLineTruncated(status))"
            }
            return "task_update · updates a plan step"
        default:
            // Not a plan tool (task/todo aliases are exhaustive above).
            return nil
        }
    }

    /// Аргументы вызова в нормальном виде: декодированные `\U`-эскейпы и,
    /// если возможно, pretty JSON (включая легаси-OpenStep `todos=(…)`).
    ///
    /// Вход: сырая строка аргументов. Выход: текст для показа/копирования.
    /// Зависимости: `ToolArgumentNormalizer`, `UnicodeEscapeDecoder`.
    /// - Input: `arguments` — String
    /// - Output: String
    /// - What: Аргументы вызова в нормальном виде: декодированные `\U`-эскейпы и, если возможно, pretty JSON (включая легаси-OpenStep `todos=(…)`).
    /// - Dependencies: `ToolArgumentNormalizer.normalizedJSON`, `UnicodeEscapeDecoder.decode`, `ToolProtocolStripping.containsSpecialTokenProtocol`, `ToolProtocolStripping.containsInlineToolCall`, `ToolProtocolStripping.removeSpecialTokenBlocks`, `ToolProtocolStripping.removeInlineToolCalls`
    package static func presentableArguments(_ arguments: String) -> String {
        let presentable = ToolArgumentNormalizer.normalizedJSON(arguments)
            ?? UnicodeEscapeDecoder.decode(arguments)
        // Модель иногда печатает сам вызов текстом — вместе со служебными
        // токенами. Такой текст утекал в спойлер тула и выглядел как мусор с
        // кликабельной ссылкой (owner report 2026-12-03). Валидный JSON при
        // этом не трогаем.
        guard ToolProtocolStripping.containsSpecialTokenProtocol(presentable)
            || ToolProtocolStripping.containsInlineToolCall(presentable) else {
            return presentable
        }
        var cleaned = ToolProtocolStripping.removeSpecialTokenBlocks(presentable)
        cleaned = ToolProtocolStripping.removeInlineToolCalls(cleaned)
        return cleaned
    }

    /// - Input: строка аргументов.
    /// - Output: секции key/value.
    /// - What: нормализует JSON и разбирает словарь; не-JSON отдаёт одной секцией.
    /// - Dependencies: `presentableArguments`, `ToolArgumentNormalizer`.
    package static func argumentSections(from arguments: String) -> [ToolCallArgumentSection] {
        let presentable = presentableArguments(arguments)
        guard let object = ToolArgumentNormalizer.jsonObject(presentable),
              let dictionary = object as? [String: Any] else {
            return [ToolCallArgumentSection(key: "value", value: presentable)]
        }

        let keys = dictionary.keys.sorted { lhs, rhs in
            argumentPriority(lhs) < argumentPriority(rhs)
                || (argumentPriority(lhs) == argumentPriority(rhs) && lhs < rhs)
        }
        return keys.map { key in
            ToolCallArgumentSection(key: key, value: displayValue(dictionary[key] as Any))
        }
    }

    /// Checklist items from a todo_write payload: accepts a bare array and
    /// the {"todos": [...]} wrapper (same contract as `ProjectWebToolExecutor`).
    ///
    /// Вход: JSON-строка аргументов. Выход: массив словарей-элементов.
    /// Зависимости: `JSONSerialization`.
    /// - Input: `args` — String
    /// - Output: [[String: Any]]
    /// - What: Checklist items from a todo_write payload: accepts a bare array and the {"todos": [...]} wrapper (same contract as `ProjectWebToolExecutor`).
    /// - Dependencies: `ToolArgumentNormalizer.jsonObject`
    private static func planItems(from args: String) -> [[String: Any]] {
        let normalized = presentableArguments(args)
        guard let json = ToolArgumentNormalizer.jsonObject(normalized) else {
            return []
        }
        if let array = json as? [[String: Any]] { return array }
        if let dict = json as? [String: Any] {
            for key in ["todos", "items", "tasks"] {
                if let array = dict[key] as? [[String: Any]] { return array }
            }
        }
        return []
    }

    /// Display text of one checklist item (first non-empty canonical key).
    /// - Input: `item` — [String: Any]
    /// - Output: String?
    /// - What: Display text of one checklist item (first non-empty canonical key).
    /// - Dependencies: нет
    private static func planItemText(_ item: [String: Any]) -> String? {
        planValue(item, keys: ["content", "title", "text", "description"])
    }

    /// First non-empty string value among `keys` in a flat args object.
    /// Keys are matched case-insensitively; numbers are stringified so a
    /// numeric step id still shows in the header.
    /// - Input: `args` — String, `keys` — [String]
    /// - Output: String?
    /// - What: First non-empty string value among `keys` in a flat args object. Keys are matched case-insensitively; numbers are stringified so a numeric step id still shows in the header.
    /// - Dependencies: `ToolArgumentNormalizer.jsonObject`
    private static func planArgument(_ args: String, keys: [String]) -> String? {
        let normalized = presentableArguments(args)
        guard let json = ToolArgumentNormalizer.jsonObject(normalized),
              let dict = json as? [String: Any] else {
            return nil
        }
        return planValue(dict, keys: keys)
    }

    /// - Input: словарь и ключи-кандидаты.
    /// - Output: первое непустое значение или nil.
    /// - What: ищет по lowercase-ключам.
    /// - Dependencies: нет.
    private static func planValue(_ dict: [String: Any], keys: [String]) -> String? {
        let lowered = Dictionary(uniqueKeysWithValues: dict.map { ($0.key.lowercased(), $0.value) })
        for key in keys {
            if let string = lowered[key] as? String,
               !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return UnicodeEscapeDecoder.decode(string)
            }
            if let number = lowered[key] as? NSNumber {
                return number.stringValue
            }
        }
        return nil
    }

    /// Collapses newlines/extra spaces into single spaces and truncates with
    /// an ellipsis so a header never exceeds one line.
    /// - Input: `value` — String
    /// - Output: String
    /// - What: Collapses newlines/extra spaces into single spaces and truncates with an ellipsis so a header never exceeds one line.
    /// - Dependencies: нет
    private static func oneLineTruncated(_ value: String) -> String {
        let cleaned = value
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard cleaned.count > planSummaryMaxWidth else { return cleaned }
        return cleaned.prefix(planSummaryMaxWidth) + "…"
    }

    /// - Input: имя инструмента и аргументы.
    /// - Output: человекочитаемый заголовок.
    /// - What: plan/checklist сохраняют имя, иначе эвристики переименовывают.
    /// - Dependencies: `planToolTitle`.
    package static func title(name: String, args: String) -> String {
        // T1: plan/checklist tools keep their real name — the generic
        // heuristics below would rename todo_read to "Reading file".
        if let planTitle = planToolTitle(name: name, args: args) {
            return planTitle
        }
        let values = Dictionary(
            uniqueKeysWithValues: argumentSections(from: args).map { ($0.key.lowercased(), $0.value) }
        )
        // Пассивный отчёт фоновой задачи: заголовок явно говорит, что это
        // результат фона, а не новый запуск команды (owner 2026-12-12).
        // Имя сверяется литералом: BackgroundCommandLogic живёт слоем выше
        // (Services), Storage от него зависеть не может.
        if name == "background_result" {
            let command = firstValue(keys: ["command", "cmd"], values: values)
            return command.map { "Background · \(singleLine($0))" } ?? "Background result"
        }
        let normalizedName = name.lowercased()
        let path = firstValue(
            keys: ["path", "filepath", "file", "filename"],
            values: values
        )
        let filename = path.map { ($0 as NSString).lastPathComponent }

        if normalizedName.contains("write") || normalizedName.contains("create") {
            return filename.map { "Writing \($0)" } ?? "Writing code"
        }
        if normalizedName.contains("edit") || normalizedName.contains("patch") {
            return filename.map { "Editing \($0)" } ?? "Editing code"
        }
        if normalizedName.contains("read") {
            return filename.map { "Reading \($0)" } ?? "Reading file"
        }
        if normalizedName.contains("search") || normalizedName == "grep" || normalizedName == "rg" {
            let query = firstValue(keys: ["query", "pattern", "search"], values: values)
            return query.map { "Searching for \(singleLine($0))" } ?? "Searching project"
        }
        if normalizedName.contains("shell") || normalizedName == "bash" || normalizedName == "run" {
            let command = firstValue(keys: ["command", "cmd"], values: values)
            return command.map { "Running \(singleLine($0))" } ?? "Running command"
        }
        if normalizedName.contains("fetch") {
            let target = firstValue(keys: ["url", "path"], values: values)
            return target.map { "Fetching \(singleLine($0))" } ?? "Fetching data"
        }
        if normalizedName.contains("task") {
            let description = firstValue(
                keys: ["description", "title", "prompt", "task", "message"],
                values: values
            )
            return description.map(singleLine) ?? "Running task"
        }
        if normalizedName.contains("sleep") || normalizedName == "wait" {
            let duration = firstValue(keys: ["duration", "seconds", "time", "ms", "delay"], values: values)
            return duration.map { "⏳ Waiting \(singleLine($0))s" } ?? "Waiting"
        }

        if let description = firstValue(
            keys: ["description", "title", "prompt", "message"],
            values: values
        ) {
            return singleLine(description)
        }

        return name.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// - Input: результат инструмента.
    /// - Output: pretty JSON, если это валидный JSON, иначе исходный текст.
    /// - What: форматирует JSON с сортировкой ключей.
    /// - Dependencies: `JSONSerialization`.
    package static func formattedResult(_ result: String) -> String {
        guard let data = result.data(using: .utf8) else { return result }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            // Plain-text results are normal: they are shown as is.
            return result
        }
        guard JSONSerialization.isValidJSONObject(object),
              let formatted = AppLog.attempt("Pretty-print a JSON tool result", {
                  try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
              }),
              let string = String(data: formatted, encoding: .utf8) else {
            return result
        }
        return string
    }

    /// - Input: значение.
    /// - Output: читаемое значение.
    /// - What: декодирует `\U`-строки и вложенный JSON, иначе примитивы.
    /// - Dependencies: `UnicodeEscapeDecoder`, `ToolArgumentNormalizer`.
    private static func displayValue(_ value: Any) -> String {
        if let string = value as? String {
            let decoded = UnicodeEscapeDecoder.decode(string)
            if let nested = ToolArgumentNormalizer.jsonObject(decoded),
               let formatted = ToolArgumentNormalizer.prettyJSON(
                   ToolArgumentNormalizer.decodingStrings(in: nested)
               ) {
                return formatted
            }
            return decoded
        }

        let decodedValue = ToolArgumentNormalizer.decodingStrings(in: value)
        if let text = ToolArgumentNormalizer.prettyJSON(decodedValue) {
            return text
        }
        if value is NSNull {
            return "null"
        }
        return UnicodeEscapeDecoder.decode(String(describing: value))
    }

    /// - Input: ключи и словарь.
    /// - Output: первое непустое значение или nil.
    /// - What: идёт по ключам в порядке приоритета.
    /// - Dependencies: нет.
    private static func firstValue(
        keys: [String],
        values: [String: String]
    ) -> String? {
        keys.compactMap { values[$0] }.first { !$0.isEmpty }
    }

    /// - Input: строка.
    /// - Output: первая строка.
    /// - What: берёт первую строку или исходное значение.
    /// - Dependencies: нет.
    private static func singleLine(_ value: String) -> String {
        value.split(whereSeparator: \.isNewline).first.map(String.init) ?? value
    }

    /// - Input: ключ.
    /// - Output: приоритет отображения.
    /// - What: path/content/command идут первыми, остальные ниже.
    /// - Dependencies: нет.
    private static func argumentPriority(_ key: String) -> Int {
        switch key.lowercased() {
        case "path", "filepath", "file", "filename":
            return 0
        case "content", "code", "command":
            return 1
        default:
            return 2
        }
    }
}

// Раскрытие спойлеров чата живёт в ChatSpoilerStore (память, ключ на
// спойлер): прежний UserDefaults-store по сообщению удалён — он переживал
// перезапуск и открывал все спойлеры при входе в чат.
