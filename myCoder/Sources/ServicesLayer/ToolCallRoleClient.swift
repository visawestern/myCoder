import Foundation

import MyCoderCore
import MyCoderStorage
/// The "Tool calls" role (owner 2026-12-13): when the working model announced
/// an action or broke the call format, a tool-call model (e.g. OpenRouter
/// `scaledown/toolcall:free`, which only ever answers with one call) turns the
/// announcement into ONE native call. The call then goes through the same
/// gates as any other: access level, approvals, plan-mode policy.
package enum ToolCallRoleClient {
    /// Tools left out: their arguments are lists, which this role cannot fill.
    package static let excludedTools: Set<WebEmulatedTool> = [.todoWrite, .askUser]
    /// Most of the chat that the role sees, in characters.
    package static let contextLimit = 6000

    /// - Input: ответ рабочей модели. - Output: true — стоит позвать роль.
    /// - What: битый блок вызова или объявленное действие без вызова.
    /// - Dependencies: `WebToolProtocolEmulator`, `DanglingIntentLogic`.
    package static func shouldAsk(response: String) -> Bool {
        guard !IncompleteToolCallLogic.hasUnclosedObject(in: response) else { return false }
        return WebToolProtocolEmulator.malformedToolBlockFeedback(from: response) != nil
            || DanglingIntentLogic.announcesAction(response)
    }

    /// - Input: текст схемы аргументов. - Output: имена аргументов по порядку.
    /// - What: берёт ключи вида `"имя":` из `argumentSchema`.
    /// - Dependencies: `NSRegularExpression`.
    package static func keys(in schema: String) -> [String] {
        guard let regex = AppLog.attempt("Compile argument-key regex", {
            try NSRegularExpression(pattern: #""([A-Za-z_][A-Za-z0-9_]*)"\s*:"#)
        }) else { return [] }
        let range = NSRange(schema.startIndex..., in: schema)
        var seen: Set<String> = []
        return regex.matches(in: schema, range: range).compactMap { match in
            guard let keyRange = Range(match.range(at: 1), in: schema) else { return nil }
            let key = String(schema[keyRange])
            return seen.insert(key).inserted ? key : nil
        }
    }

    /// - Input: нет. - Output: описания инструментов в формате OpenAI `tools`.
    /// - What: все аргументы — строки (исполнитель и так принимает строки).
    /// - Dependencies: `WebEmulatedTool`.
    package static func toolSpecs() -> [ToolSchema] {
        WebEmulatedTool.allCases.filter { !excludedTools.contains($0) }.map { tool in
            let properties = Dictionary(uniqueKeysWithValues: keys(in: tool.argumentSchema).map {
                ($0, ["type": "string"] as JSONValue)
            })
            return ToolSchema(name: tool.rawValue, description: tool.description,
                              parameters: ["type": "object", "properties": .object(properties)])
        }
    }

    /// - Input: последний запрос пользователя и ответ рабочей модели.
    /// - Output: текст для роли «Вызов инструментов».
    /// - What: только то, что нужно для одного вызова, с обрезкой длины.
    /// - Dependencies: `contextLimit`.
    package static func prompt(userRequest: String, modelResponse: String) -> String {
        let request = String(userRequest.suffix(contextLimit / 2))
        let response = String(modelResponse.suffix(contextLimit / 2))
        return """
        The user asked:
        \(request)

        The coding assistant answered, announcing an action but without a valid tool call:
        \(response)

        Return exactly one tool call that performs the action the assistant announced. Use relative paths.
        """
    }

    /// - Input: модель, текст. - Output: тело запроса JSON.
    /// - What: `tool_choice: required` — модель обязана вернуть вызов.
    /// - Dependencies: `toolSpecs`, `JSONValue.encoded`.
    package static func requestBody(model: String, prompt: String) throws -> Data {
        let body: JSONValue = [
            "model": .string(model),
            "messages": [["role": "user", "content": .string(prompt)]],
            "tools": .array(toolSpecs().map(\.json)),
            "tool_choice": "required",
            "stream": false,
        ]
        return try body.encoded()
    }

    /// - Input: ответ сервера. - Output: один вызов или nil.
    /// - What: первый `tool_calls[0]`; аргументы приводятся к строкам;
    ///   неизвестный инструмент и оборванные аргументы отбрасываются.
    /// - Dependencies: `ChatCompletionChunk`, `JSONValue`, `WebEmulatedTool`, `decodeWithMetadata`.
    package static func parseCall(from data: Data) -> WebToolCall? {
        parseCall(from: data, exactlyOnePermittedBy: nil)
    }

    /// - Input: reply bytes and optionally the actual approved repair schema.
    /// - Output: the existing legacy parse, or one exact supported captured proposal.
    /// - What: a captured caller cannot pick the first of several choices/calls.
    /// - Dependencies: same redacted parsing and exact retained tool subset.
    static func parseCall(from data: Data, exactlyOnePermittedBy permits: ((String) -> Bool)?) -> WebToolCall? {
        guard let chunk = decodeWithMetadata(data, operation: "Parse role response", using: ChatCompletionChunk.decode),
              let calls = chunk.choices.first?.message?.toolCalls,
              permits == nil || (chunk.choices.count == 1 && calls.count == 1),
              let call = calls.first, let name = call.name,
              WebEmulatedTool(rawValue: name) != nil, permits?(name) != false,
              let raw = call.arguments,
              let object = decodeWithMetadata(
                  Data(raw.utf8), operation: "Parse tool-call arguments", using: JSONValue.decode
              )?.objectValue,
              object["__mycoder_truncated"] == nil else { return nil }
        return WebToolCall(name: name, arguments: object.compactMapValues(\.argumentText))
    }

    /// - Input: received bytes, fixed operation label, and the existing decoder.
    /// - Output: decoded object or nil on a parse failure.
    /// - What: logs byte count and stable category, not wire text or decoder details.
    /// - Dependencies: `AppLog.reportFailure`, `DirectChatError.decode`.
    private static func decodeWithMetadata<T>(
        _ data: Data, operation: String, using decode: (Data) throws -> T
    ) -> T? {
        do {
            return try decode(data)
        } catch {
            AppLog.reportFailure("\(operation) (\(data.count) bytes)", error: DirectChatError.decode)
            return nil
        }
    }

    /// Тайм-аут одного запроса роли (строка консоли «repair timeout 60 s»).
    package static let requestTimeout: TimeInterval = 60

    /// Ответ роли с HTTP-кодом вне 2xx.
    package struct HTTPStatusError: LocalizedError, Equatable {
        package let status: Int

        package init(status: Int) { self.status = status }

        package var errorDescription: String? { "HTTP \(status)" }
    }

    /// Sends one request to the tool-call model.
    ///
    /// - Input: адрес, ключ, модель, текст.
    /// - Output: один вызов или nil (ответ без вызова, неверный адрес).
    /// - What: короткий запрос без стрима, тайм-аут `requestTimeout`; ошибка
    ///   сети, тайм-аут и HTTP вне 2xx бросаются — вызывающий пишет их в
    ///   консоль (книга, п. 2.4), ход затем идёт как раньше.
    /// - Dependencies: `URLSession`, `requestBody`, `parseCall`.
    package static func send(baseURL: String, apiKey: String?, model: String, prompt: String) async throws -> WebToolCall? {
        let address = baseURL.hasSuffix("/") ? "\(baseURL)chat/completions" : "\(baseURL)/chat/completions"
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try requestBody(model: model, prompt: prompt)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HTTPStatusError(status: http.statusCode)
        }
        return parseCall(from: data)
    }
}
