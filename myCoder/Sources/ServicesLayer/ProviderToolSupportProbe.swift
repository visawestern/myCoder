import Foundation

import MyCoderCore
import MyCoderStorage
/// Проверка поддержки нативных инструментов у провайдера фактом (книга, п. 2.1):
/// вместо ручного флага `supportsTools` делается короткий запрос с одним
/// инструментом `list_dir`. Нативный вызов доказывает поддержку, 400 с упоминанием
/// tools/function — отказ; остальные ошибки ничего не доказывают и флаг не меняют.
package enum ProviderToolSupportProbe {

    /// - Input: HTTP-статус ответа и тело ошибки.
    /// - Output: true (tools приняты), false (провайдер их отверг) или nil
    ///   (ответ ничего не говорит о tools: сеть, лимит, неверный ключ).
    /// - What: проверяем сам вызов list_dir, поскольку часть прокси игнорирует tools.
    ///   400/404/422 с упоминанием
    ///   tool/function в теле — отказ; всё остальное неоднозначно.
    /// - Dependencies: ChatCompletionChunk, JSONValue.
    package static func classify(status: Int, body: String) -> Bool? {
        if (200..<300).contains(status) {
            do {
                let chunk = try ChatCompletionChunk.decode(Data(body.utf8))
                guard chunk.error == nil, let choice = chunk.choices.first,
                      !StreamContinuationLogic.isCutByOutputLimit(finishReason: choice.finishReason),
                      let calls = choice.message?.toolCalls, calls.count == 1,
                      let call = calls.first, call.name == "list_dir",
                      call.type == nil || call.type == "function",
                      let arguments = call.arguments,
                      try JSONValue.decode(Data(arguments.utf8)).objectValue != nil else { return nil }
                return true
            } catch {
                return nil
            }
        }
        let lower = body.lowercased()
        let mentionsTools = lower.contains("tool") || lower.contains("function")
        if [400, 404, 422].contains(status), mentionsTools { return false }
        return nil
    }

    /// - Input: базовый адрес, ключ, модель, сессия (в тестах подменяется).
    /// - Output: то же решение `classify`, nil если запрос не состоялся.
    /// - What: шлёт одну реплику с инструментом `list_dir` и малым лимитом.
    /// - Dependencies: `DirectChatClient.requestBody`, `WebToolNativeSchema`.
    package static func probe(baseURL: String, apiKey: String?, model: String,
                              session: URLSession = .shared) async -> Bool? {
        guard !baseURL.isEmpty, !model.isEmpty else { return nil }
        let url = baseURL.hasSuffix("/") ? baseURL + "chat/completions" : baseURL + "/chat/completions"
        guard let requestURL = URL(string: url) else { return nil }
        var request = URLRequest(url: requestURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let body = DirectChatClient.requestBody(
            model: model,
            messages: [DirectChatMessage(role: "user", content: "List the current directory using list_dir.")],
            parameters: ModelCallParameters(maxTokens: 64),
            stream: false,
            tools: WebToolNativeSchema.tools(for: [.listDir]))
        request.httpBody = AppLog.attempt("Encode tool-support probe body for \(model)") {
            try body.encoded()
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            // URLs and underlying errors can contain configured endpoint data.
            let diagnostic: ProbeRequestFailure
            if let networkError = error as? URLError {
                diagnostic = .networkCode(networkError.code.rawValue)
            } else if error is CancellationError {
                diagnostic = .cancelled
            } else {
                diagnostic = .requestFailed
            }
            AppLog.reportFailure("Tool-support probe request", error: diagnostic)
            return nil
        }
        guard let http = response as? HTTPURLResponse else { return nil }
        return classify(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
    }

    private enum ProbeRequestFailure: Error {
        case networkCode(Int)
        case cancelled
        case requestFailed
    }
}
