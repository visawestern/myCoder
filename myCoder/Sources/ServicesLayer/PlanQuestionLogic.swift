import Foundation

import MyCoderCore
import MyCoderStorage
package struct PlanQuestionOption: Identifiable, Equatable, Sendable {
    package let id: String
    package let label: String
    package let description: String

    package init(id: String, label: String, description: String) {
        self.id = id
        self.label = label
        self.description = description
    }

}

package struct PlanQuestion: Identifiable, Equatable, Sendable {
    package let id: String
    package let header: String
    package let prompt: String
    package let options: [PlanQuestionOption]
    package let allowsMultiple: Bool

    package init(id: String, header: String, prompt: String, options: [PlanQuestionOption], allowsMultiple: Bool) {
        self.id = id
        self.header = header
        self.prompt = prompt
        self.options = options
        self.allowsMultiple = allowsMultiple
    }

}

package struct PendingQuestionRequest: Equatable, Sendable {
    package enum ReplyOrigin: Equatable, Sendable {
        case existingRoute, capturedLocal
    }

    package let requestID: String
    package let sessionID: String
    package let questions: [PlanQuestion]
    package let replyOrigin: ReplyOrigin

    package init(requestID: String, sessionID: String, questions: [PlanQuestion],
                 replyOrigin: ReplyOrigin = .existingRoute) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.questions = questions
        self.replyOrigin = replyOrigin
    }

    /// Binds an unbound question to a concrete chat session.
    ///
    /// - Input: session id supplied by the caller (may be empty when unknown).
    /// - Output: self when already bound, otherwise a copy with that id.
    /// - What: the card is rendered only when its session id matches the open
    ///   chat, so an empty id makes the question invisible while the agent
    ///   keeps waiting for an answer.
    /// - Dependencies: none (pure value copy).
    package func withSessionID(_ sessionID: String) -> PendingQuestionRequest {
        guard self.sessionID.isEmpty else { return self }
        return PendingQuestionRequest(
            requestID: requestID, sessionID: sessionID, questions: questions, replyOrigin: replyOrigin
        )
    }
}

package struct OpenCodeToolPartParseResult: Equatable {
    package let toolName: String
    package let argsJSON: String
    package let isPending: Bool
    package let result: String?
    package let questions: [PlanQuestion]
    package let callID: String?

    package init(toolName: String, argsJSON: String, isPending: Bool, result: String? = nil, questions: [PlanQuestion], callID: String? = nil) {
        self.toolName = toolName
        self.argsJSON = argsJSON
        self.isPending = isPending
        self.result = result
        self.questions = questions
        self.callID = callID
    }

}

package enum PlanQuestionLogic {
    /// Decode `\UXXXX` / `\uXXXX` escape sequences into real characters.
    ///
    /// Values that travelled through `NSArray`/`NSDictionary` `description`
    /// (OpenStep notation) carry literal `\U043a` text instead of «к» — the
    /// question card then showed `\U043a\U043e\U0439...` instead of Russian
    /// options (owner report 2026-12-03). Pure and unit-tested.
    /// - Input: `text` — String
    /// - Output: String
    /// - What: Decode `\UXXXX` / `\uXXXX` escape sequences into real characters.
    /// - Dependencies: `UnicodeEscapeDecoder.decode`
    package static func decodeEscapes(_ text: String) -> String {
        UnicodeEscapeDecoder.decode(text)
    }
    /// - Input: имя инструмента.
    /// - Output: true для question/ask_user/askuserquestion.
    /// - What: нормализует дефисы и регистр.
    /// - Dependencies: нет.
    package static func isQuestionTool(_ name: String) -> Bool {
        let normalized = name.lowercased()
            .replacingOccurrences(of: "-", with: "_")
        if normalized == "question" { return true }
        if normalized == "askuserquestion" || normalized == "ask_user" { return true }
        if normalized.hasSuffix("ask_user") || normalized.hasSuffix("askuserquestion") { return true }
        return normalized.contains("askuserquestion") || normalized.contains("ask_user")
    }

    /// - Input: свойства SSE-события.
    /// - Output: запрос вопроса или nil.
    /// - What: требует непустой requestID и разбирает вопросы.
    /// - Dependencies: `parseQuestions`, `PendingQuestionRequest`.
    package static func parseQuestionAskedEvent(properties: [String: JSONValue]) -> PendingQuestionRequest? {
        guard let requestID = properties["requestID"]?.stringValue,
              !requestID.isEmpty else {
            return nil
        }
        let sessionID = properties["sessionID"]?.stringValue ?? ""
        let questions = parseQuestionsArray(properties["questions"]?.arrayValue ?? [])
        guard !questions.isEmpty else { return nil }
        return PendingQuestionRequest(requestID: requestID, sessionID: sessionID, questions: questions)
    }

    /// - Input: часть tool-сообщения.
    /// - Output: разобранный результат или nil.
    /// - What: для type == "tool" разбирает имя и аргументы.
    /// - Dependencies: `OpenCodeToolPartParseResult`.
    package static func parseOpenCodeToolPart(_ part: [String: JSONValue]) -> OpenCodeToolPartParseResult? {
        guard let partType = part["type"]?.stringValue else { return nil }

        if partType == "tool" {
            let toolName = part["tool"]?.stringValue ?? "tool"
            let callID = part["callID"]?.stringValue ?? part["id"]?.stringValue
            let state = part["state"]?.objectValue
            let status = state?["status"]?.stringValue
            let input = state?["input"]?.objectValue ?? part["input"]?.objectValue ?? [:]
            let argsJSON = JSONValue.object(input).jsonText
            let questions = parseQuestions(from: argsJSON)
            let output = OpenCodeToolStatusLogic.extractOutput(from: state)
            let isPending = OpenCodeToolStatusLogic.isPending(status: status, output: output)
            let result = isPending ? nil : output
            return OpenCodeToolPartParseResult(
                toolName: toolName,
                argsJSON: argsJSON,
                isPending: isPending,
                result: result,
                questions: questions,
                callID: callID
            )
        }

        if partType == "tool-invocation" || partType == "tool-call" {
            let toolName = part["toolName"]?.stringValue ?? part["name"]?.stringValue ?? "tool"
            let callID = part["callID"]?.stringValue ?? part["id"]?.stringValue
            let input = stringInput(from: part["input"])
                ?? stringInput(from: part["args"])
                ?? stringInput(from: part["arguments"])
                ?? "{}"
            let result = part["result"]?.stringValue
            let questions = parseQuestions(from: input)
            return OpenCodeToolPartParseResult(
                toolName: toolName,
                argsJSON: input,
                isPending: result == nil,
                result: result,
                questions: questions,
                callID: callID
            )
        }

        return nil
    }

    /// - Input: JSON-строка аргументов.
    /// - Output: вопросы или [].
    /// - What: декодирует escape-ы и JSON и разбирает массив.
    /// - Dependencies: `decodeEscapes`, `JSONValue.decode`, `parseQuestionsArray`.
    package static func parseQuestions(from argsJSON: String) -> [PlanQuestion] {
        let root: JSONValue
        do {
            root = try JSONValue.decode(Data(decodeEscapes(argsJSON).utf8))
        } catch {
            return [] // аргументы ещё не дописаны или это не JSON — вопросов нет
        }
        if let rawQuestions = root["questions"]?.arrayValue, rawQuestions.allSatisfy({ $0.objectValue != nil }) {
            return parseQuestionsArray(rawQuestions)
        }
        if let rawQuestions = root.arrayValue, rawQuestions.allSatisfy({ $0.objectValue != nil }) {
            return parseQuestionsArray(rawQuestions)
        }
        return []
    }

    /// Разобрать вопросы из словаря аргументов вызова `ask_user`:
    /// либо `{"questions": [...]}`, либо одиночный `{question, options}`.
    ///
    /// Вход: словарь аргументов вызова (значения — строки; `options` и
    /// `questions` — JSON-строки).
    /// Выход: массив вопросов (пустой, если форма не распознана).
    /// Зависимости: `parseQuestions`, `parseQuestionsArray`.
    /// - Input: `arguments` — [String: String]
    /// - Output: [PlanQuestion]
    /// - What: Разобрать вопросы из словаря аргументов вызова `ask_user`: либо `{"questions": [...]}`, либо одиночный `{question, options}`.
    /// - Dependencies: `PlanQuestion`, `Question`
    package static func questions(fromArguments arguments: [String: String]) -> [PlanQuestion] {
        if let raw = arguments["questions"],
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return parseQuestions(from: raw)
        }
        guard let prompt = arguments["question"],
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let rawOptions = arguments["options"],
              !rawOptions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        let options = parseOptions(rawOptions)
        guard !options.isEmpty else { return [] }
        let allowsMultiple = arguments["multiple"] == "true" || arguments["multiSelect"] == "true"
        return [
            PlanQuestion(
                id: "q-0",
                header: arguments["header"] ?? "Question 1",
                prompt: prompt,
                options: options,
                allowsMultiple: allowsMultiple
            )
        ]
    }

    /// Разобрать options из JSON-строки массива (`["a","b"]`) или из
    /// строки, разделённой запятыми.
    ///
    /// Вход: JSON-строка или CSV-строка. Выход: опции.
    /// Зависимости: нет.
    /// - Input: `raw` — String
    /// - Output: [PlanQuestionOption]
    /// - What: Разобрать options из JSON-строки массива (`["a","b"]`) или из строки, разделённой запятыми.
    /// - Dependencies: `PlanQuestionOption`, `JSONValue`, `ToolArgumentNormalizer.openStepObject`, `PlanQuestion`, `Question`, `Answers`
    package static func parseOptions(_ raw: String) -> [PlanQuestionOption] {
        let trimmed = decodeEscapes(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let labels = stringList(trimmed) {
            return labels.enumerated().map { index, label in
                PlanQuestionOption(id: "o-\(index)", label: label, description: "")
            }
        }
        if trimmed.hasPrefix("(") || trimmed.hasPrefix("{"),
           let plist = ToolArgumentNormalizer.openStepObject(trimmed).flatMap(JSONValue.init(propertyList:)) {
            return parseOptions(plist)
        }
        return trimmed.split(separator: ",").map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .enumerated()
            .map { index, label in
                PlanQuestionOption(
                    id: "o-\(index)",
                    label: label.trimmingCharacters(in: .whitespacesAndNewlines),
                    description: ""
                )
            }
    }

    /// - Input: массив словарей.
    /// - Output: вопросы.
    /// - What: маппит каждый элемент, отбрасывая пустые prompt.
    /// - Dependencies: `decodeEscapes`, `PlanQuestion`.
    package static func parseQuestionsArray(_ rawQuestions: [JSONValue]) -> [PlanQuestion] {
        rawQuestions.enumerated().compactMap { index, item in
            let prompt = decodeEscapes(item["question"]?.stringValue ?? item["prompt"]?.stringValue ?? "")
            guard !prompt.isEmpty else { return nil }

            let header = decodeEscapes(item["header"]?.stringValue ?? "Question \(index + 1)")
            let allowsMultiple = item["multiple"]?.boolValue
                ?? item["multiSelect"]?.boolValue
                ?? false
            let options = parseOptions(item["options"])

            return PlanQuestion(
                id: "q-\(index)",
                header: header,
                prompt: prompt,
                options: options,
                allowsMultiple: allowsMultiple
            )
        }
    }

    /// - Input: вопросы, выборы, тексты «другое».
    /// - Output: ответы по вопросам.
    /// - What: отбирает выбранные варианты и добавляет текстовые ответы.
    /// - Dependencies: `PlanQuestion`.
    package static func buildReplyAnswers(
        questions: [PlanQuestion],
        selections: [String: Set<String>],
        otherTexts: [String: String]
    ) -> [[String]] {
        questions.map { question in
            var labels = question.options
                .filter { (selections[question.id] ?? []).contains($0.id) }
                .map(\.label)
            if let other = otherTexts[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !other.isEmpty {
                labels.append(other)
            }
            return labels
        }
    }

    /// - Input: вопросы и выборы.
    /// - Output: человекочитаемый список ответов.
    /// - What: склеивает подписи выбранных вариантов.
    /// - Dependencies: `PlanQuestion`.
    package static func formatAnswers(_ questions: [PlanQuestion], selections: [String: Set<String>]) -> String {
        var lines: [String] = ["Answers:"]
        for question in questions {
            let selected = selections[question.id] ?? []
            let labels = question.options.filter { selected.contains($0.id) }.map(\.label)
            if labels.isEmpty {
                lines.append("- \(question.prompt): Other")
            } else {
                lines.append("- \(question.prompt): \(labels.joined(separator: ", "))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// - Input: части сообщения.
    /// - Output: true, если есть toolCall-вопрос без результата.
    /// - What: проверяет isQuestionTool и отсутствие result.
    /// - Dependencies: `isQuestionTool`, `MessagePartContent`.
    package static func hasPendingQuestions(in parts: [MessagePartContent]) -> Bool {
        parts.contains { part in
            if case .toolCall(let name, let args, let result, _) = part {
                guard isQuestionTool(name) else { return false }
                if result != nil { return false }
                return !parseQuestions(from: args).isEmpty || name.lowercased() == "question"
            }
            return false
        }
    }

    /// - Input: части и поля вызова.
    /// - Output: нет.
    /// - What: обновляет существующий вызов или добавляет новый.
    /// - Dependencies: `MessagePartContent`.
    package static func upsertToolCall(
        _ parts: inout [MessagePartContent],
        name: String,
        args: String,
        result: String?,
        callID: String? = nil
    ) {
        if let callID, !callID.isEmpty,
           let index = parts.lastIndex(where: { part in
               if case .toolCall(_, _, _, let existingID) = part {
                   return existingID == callID
               }
               return false
           }) {
            parts[index] = .toolCall(name: name, args: args, result: result, callID: callID)
            return
        }

        if let index = parts.lastIndex(where: { part in
            if case .toolCall(let existingName, _, _, _) = part {
                return existingName == name
            }
            return false
        }) {
            parts[index] = .toolCall(name: name, args: args, result: result, callID: callID)
        } else {
            parts.append(.toolCall(name: name, args: args, result: result, callID: callID))
        }
    }

    /// Разобрать опции из любого JSON-значения: либо массив объектов
    /// `[{"label": ...}]`, либо простой массив строк `["A", "B"]`.
    ///
    /// Вход: JSON-значение `options` (массив словарей или массив строк).
    /// Выход: опции (пусто, если форма не распознана).
    /// Зависимости: нет.
    /// - Input: `raw` — значение `options`
    /// - Output: [PlanQuestionOption]
    /// - What: Разобрать опции из любого JSON-значения: либо массив объектов `[{"label": ...}]`, либо простой массив строк `["A", "B"]`.
    /// - Dependencies: `PlanQuestionOption`, `JSONValue`
    package static func parseOptions(_ raw: JSONValue?) -> [PlanQuestionOption] {
        guard let items = raw?.arrayValue else { return [] }
        if !items.isEmpty, items.allSatisfy({ $0.objectValue != nil }) {
            return items.enumerated().compactMap { index, option in
                let label = decodeEscapes(option["label"]?.stringValue ?? option["title"]?.stringValue ?? "")
                guard !label.isEmpty else { return nil }
                let description = decodeEscapes(option["description"]?.stringValue ?? "")
                return PlanQuestionOption(id: "opt-\(index)", label: label, description: description)
            }
        }
        let labels = items.compactMap(\.stringValue)
        guard labels.count == items.count else { return [] }
        return labels.enumerated().map { index, label in
            PlanQuestionOption(id: "opt-\(index)", label: decodeEscapes(label), description: "")
        }
    }

    /// - Input: текст.
    /// - Output: строки, если текст — JSON-массив строк; иначе nil.
    /// - What: отличает `["a","b"]` от CSV и OpenStep.
    /// - Dependencies: `JSONValue.decode`.
    private static func stringList(_ text: String) -> [String]? {
        let items: [JSONValue]
        do {
            guard let array = try JSONValue.decode(Data(text.utf8)).arrayValue else { return nil }
            items = array
        } catch {
            return nil
        }
        let labels = items.compactMap(\.stringValue)
        return labels.count == items.count ? labels : nil
    }

    /// - Input: значение аргументов вызова.
    /// - Output: строка или nil.
    /// - What: строку отдаёт как есть, объект кодирует в JSON, массив
    ///   объектов оборачивает в `{"questions": [...]}`.
    /// - Dependencies: `JSONValue.jsonText`.
    private static func stringInput(from value: JSONValue?) -> String? {
        switch value {
        case .string(let text)?:
            return text
        case .object?:
            return value?.jsonText
        case .array(let items)? where items.allSatisfy({ $0.objectValue != nil }):
            return JSONValue.object(["questions": .array(items)]).jsonText
        default:
            return nil
        }
    }
}
