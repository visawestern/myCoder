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
    package let requestID: String
    package let sessionID: String
    package let questions: [PlanQuestion]

    package init(requestID: String, sessionID: String, questions: [PlanQuestion]) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.questions = questions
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
            requestID: requestID, sessionID: sessionID, questions: questions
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
    package static func parseQuestionAskedEvent(properties: [String: Any]) -> PendingQuestionRequest? {
        guard let requestID = properties["requestID"] as? String,
              !requestID.isEmpty else {
            return nil
        }
        let sessionID = properties["sessionID"] as? String ?? ""
        let rawQuestions = properties["questions"] as? [[String: Any]] ?? []
        let questions = parseQuestionsArray(rawQuestions)
        guard !questions.isEmpty else { return nil }
        return PendingQuestionRequest(requestID: requestID, sessionID: sessionID, questions: questions)
    }

    /// - Input: часть tool-сообщения.
    /// - Output: разобранный результат или nil.
    /// - What: для type == "tool" разбирает имя и аргументы.
    /// - Dependencies: `OpenCodeToolPartParseResult`.
    package static func parseOpenCodeToolPart(_ part: [String: Any]) -> OpenCodeToolPartParseResult? {
        guard let partType = part["type"] as? String else { return nil }

        if partType == "tool" {
            let toolName = part["tool"] as? String ?? "tool"
            let callID = part["callID"] as? String ?? part["id"] as? String
            let state = part["state"] as? [String: Any]
            let status = state?["status"] as? String
            let input = state?["input"] as? [String: Any] ?? part["input"] as? [String: Any] ?? [:]
            let argsJSON = jsonString(from: input) ?? "{}"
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
            let toolName = part["toolName"] as? String ?? part["name"] as? String ?? "tool"
            let callID = part["callID"] as? String ?? part["id"] as? String
            let input = stringInput(from: part["input"])
                ?? stringInput(from: part["args"])
                ?? stringInput(from: part["arguments"])
                ?? "{}"
            let result = part["result"] as? String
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
    /// - Dependencies: `decodeEscapes`, `JSONSerialization`, `parseQuestionsArray`.
    package static func parseQuestions(from argsJSON: String) -> [PlanQuestion] {
        let decoded = decodeEscapes(argsJSON)
        guard let data = decoded.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        if let dict = root as? [String: Any],
           let rawQuestions = dict["questions"] as? [[String: Any]] {
            return parseQuestionsArray(rawQuestions)
        }

        if let rawQuestions = root as? [[String: Any]] {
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
    /// - Dependencies: `PlanQuestionOption`, `JSONSerialization.jsonObject`, `ToolArgumentNormalizer.openStepObject`, `PlanQuestion`, `Question`, `Answers`
    package static func parseOptions(_ raw: String) -> [PlanQuestionOption] {
        let trimmed = decodeEscapes(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8),
           let list = try? JSONSerialization.jsonObject(with: data) as? [String] {
            return list.enumerated().map { index, label in
                PlanQuestionOption(id: "o-\(index)", label: label, description: "")
            }
        }
        if trimmed.hasPrefix("(") || trimmed.hasPrefix("{"),
           let plist = ToolArgumentNormalizer.openStepObject(trimmed) {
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
    package static func parseQuestionsArray(_ rawQuestions: [[String: Any]]) -> [PlanQuestion] {
        rawQuestions.enumerated().compactMap { index, item in
            let prompt = decodeEscapes((item["question"] as? String) ?? (item["prompt"] as? String) ?? "")
            guard !prompt.isEmpty else { return nil }

            let header = decodeEscapes((item["header"] as? String) ?? "Question \(index + 1)")
            let allowsMultiple = (item["multiple"] as? Bool)
                ?? (item["multiSelect"] as? Bool)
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
    /// - Input: `raw` — Any?
    /// - Output: [PlanQuestionOption]
    /// - What: Разобрать опции из любого JSON-значения: либо массив объектов `[{"label": ...}]`, либо простой массив строк `["A", "B"]`.
    /// - Dependencies: `PlanQuestionOption`
    package static func parseOptions(_ raw: Any?) -> [PlanQuestionOption] {
        if let options = raw as? [[String: Any]] {
            return options.enumerated().compactMap { index, option in
                let label = decodeEscapes((option["label"] as? String) ?? (option["title"] as? String) ?? "")
                guard !label.isEmpty else { return nil }
                let description = decodeEscapes((option["description"] as? String) ?? "")
                return PlanQuestionOption(id: "opt-\(index)", label: label, description: description)
            }
        }
        if let labels = raw as? [String] {
            return labels.enumerated().map { index, label in
                PlanQuestionOption(id: "opt-\(index)", label: decodeEscapes(label), description: "")
            }
        }
        return []
    }

    /// - Input: произвольное значение.
    /// - Output: строка или nil.
    /// - What: строку отдаёт как есть, словарь кодирует в JSON.
    /// - Dependencies: `jsonString`.
    private static func stringInput(from value: Any?) -> String? {
        switch value {
        case let string as String:
            return string
        case let dict as [String: Any]:
            return jsonString(from: dict)
        case let array as [[String: Any]]:
            return jsonString(from: ["questions": array])
        default:
            return nil
        }
    }

    /// - Input: значение.
    /// - Output: JSON-строка или nil.
    /// - What: проверяет валидность и сериализует.
    /// - Dependencies: `JSONSerialization`.
    private static func jsonString(from value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
    }
}
