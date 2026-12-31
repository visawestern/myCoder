import Foundation

import MyCoderCore
import MyCoderStorage
// MARK: - ACP Protocol Client

/// Agent Coder Protocol (ACP) client for communicating with ACP-compatible agent servers.
/// ACP extends the OpenAI-compatible chat API with agent-specific capabilities:
/// - Agent mode (build/plan/compose)
/// - Tool calling
/// - Streaming via SSE
/// - Session management
package final class ACPClient {
    package let baseURL: URL
    package let apiKey: String
    
    private let session: URLSession
    private let decoder: JSONDecoder
    
    /// DI-шов для тестов: инъецированная `URLSession` (с URLProtocol-фейком).
    /// Дефолт — реальная сессия с таймаутами, прод-поведение не меняется.
    package init(baseURL: URL, apiKey: String = "", session: URLSession? = nil) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            // ACP-ход — это тоже ответ модели: не обрываем его по времени,
            // ждём сервер (owner directive 2026-12-03).
            config.timeoutIntervalForRequest = ChatNetworkTimeouts.noTimeout
            config.timeoutIntervalForResource = ChatNetworkTimeouts.noTimeout
            self.session = URLSession(configuration: config)
        }
        self.decoder = JSONDecoder()
    }
    
    package convenience init?(baseURLString: String, apiKey: String = "") {
        guard let url = URL(string: baseURLString) else { return nil }
        self.init(baseURL: url, apiKey: apiKey)
    }
    
    // MARK: - Chat Completions
    
    /// Sends a chat completion request to the ACP server
    /// - Input: `messages` — [ACPRequestMessage], `model` — String, `agent` — String, `variant` — String?, `tools` — [ACPRequestTool]?, `parameters` — ModelCallParameters, `stream` — Bool
    /// - Output: ACPChatResponse
    /// - What: Sends a chat completion request to the ACP server
    /// - Dependencies: `ACPRequestMessage`, `ACPRequestTool`, `ModelCallParameters`, `ACPChatResponse`, `ACPRequestBodyBuilder.body`, `URLRequest`
    package func sendChatCompletion(
        messages: [ACPRequestMessage],
        model: String,
        agent: String = "build",
        variant: String? = nil,
        tools: [ACPRequestTool]? = nil,
        parameters: ModelCallParameters = ModelCallParameters(),
        stream: Bool = false,
        authorizeDispatch: DirectRequestDispatch.Authorization? = nil
    ) async throws -> ACPChatResponse {
        let body = ACPRequestBodyBuilder.body(
            model: model, messages: messages, agent: agent, variant: variant,
            tools: tools, apiKey: apiKey, parameters: parameters
        ).setting("stream", to: .bool(stream))
        
        let url = baseURL.appendingPathComponent("chat/completions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try body.encoded()
        
        if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
        let responsePair: (Data, URLResponse)
        do {
            responsePair = try await session.data(for: request)
        } catch {
            if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
            throw error
        }
        if let authorizeDispatch { try await DirectRequestDispatch.check(authorizeDispatch) }
        let (data, response) = responsePair
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ACPError.httpError(statusCode: code, message: errorBody)
        }
        
        return try decoder.decode(ACPChatResponse.self, from: data)
    }

    // MARK: - Retrying Chat Completion

    /// - Input: сигнал «Повторить сейчас», часы и джиттер (подменяются в
    ///   тестах), подписчики статуса повтора и обратного отсчёта, операция.
    /// - Output: первый ответ с видимым содержимым.
    /// - What: пустой или пробельный ответ (HTTP 200) — временный сбой:
    ///   повторяется по общей политике (книга, п. 1.2) до отмены.
    ///   `onStatus` получает строку повтора один раз перед паузой,
    ///   `onCountdown` — обновление не реже раза в 5 секунд.
    /// - Dependencies: `RequestRetryPolicy`, `ProviderResponseValidationLogic`.
    package static func retryingCompletion(
        retryNow: RetryNowSignal? = nil,
        sleep: @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep,
        jitter: @Sendable () -> Double = RequestRetryPolicy.defaultJitter,
        onStatus: ((RetryNotice) async -> Void)? = nil,
        onCountdown: ((RetryNotice) async -> Void)? = nil,
        operation: @escaping () async throws -> ACPChatResponse
    ) async throws -> ACPChatResponse {
        try await RequestRetryPolicy.withRetries(
            retryNow: retryNow, sleep: sleep, jitter: jitter, onRetry: onStatus,
            onStatus: onCountdown.map { publish in
                { notice in if notice.isCountdown { await publish(notice) } }
            }
        ) {
            let response = try await operation()
            let text = response.choices.first?.message.content ?? ""
            guard ProviderResponseValidationLogic.hasVisibleContent(text) else {
                throw ACPError.emptyResponse
            }
            return response
        }
    }

    // MARK: - Streaming Chat Completions
    
    /// Sends a streaming chat completion request via SSE
    /// - Input: `messages` — [ACPRequestMessage], `model` — String, `agent` — String, `variant` — String?, `tools` — [ACPRequestTool]?, `parameters` — ModelCallParameters, `onEvent` — @escaping (ACPStreamEvent) -> Void
    /// - Output: нет
    /// - What: Sends a streaming chat completion request via SSE
    /// - Dependencies: `ACPRequestMessage`, `ACPRequestTool`, `ModelCallParameters`, `ACPStreamEvent`, `ACPRequestBodyBuilder.streamBody`, `URLRequest`
    package func streamChatCompletion(
        messages: [ACPRequestMessage],
        model: String,
        agent: String = "build",
        variant: String? = nil,
        tools: [ACPRequestTool]? = nil,
        parameters: ModelCallParameters = ModelCallParameters(),
        onEvent: @escaping (ACPStreamEvent) -> Void
    ) async throws {
        let body = ACPRequestBodyBuilder.streamBody(
            model: model, messages: messages, agent: agent, variant: variant,
            tools: tools, apiKey: apiKey, parameters: parameters
        )
        
        let url = baseURL.appendingPathComponent("chat/completions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try body.encoded()
        
        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw ACPError.httpError(statusCode: code, message: "Stream connection failed")
        }
        
        var currentEvent = ""
        /// SSE-кадр закрывается пустой строкой. НО `AsyncBytes.lines`
        /// (проверено 2026-11-19: и \n, и \r\n) Пустые строки НЕ отдаёт —
        /// ожидание blank line делало content/reasoning/finish события
        /// мёртвыми (в потоке возможно было только .done). Поэтому кадр
        /// флашится и на пустой строке, и на следующей `data:`-строке,
        /// и на конце потока.
        /// - Input: нет
        /// - Output: нет
        /// - What: SSE-кадр закрывается пустой строкой. НО `AsyncBytes.lines` (проверено 2026-11-19: и \n, и \r\n) Пустые строки НЕ отдаёт — ожидание blank line делало content/reasoning/finish события мёртвыми (в потоке возможно было только .done). Поэтому кадр флашится и на пустой строке, и на следующей `data:`-строке, и на конце потока.
        /// - Dependencies: `ACPChatStreamChunk.self`
        func flushEvent() {
            if let jsonData = currentEvent.data(using: .utf8),
               let chunk = AppLog.attempt("Decode ACP stream frame: \(currentEvent.prefix(300))", {
                   try decoder.decode(ACPChatStreamChunk.self, from: jsonData)
               }) {
                if let choice = chunk.choices?.first {
                    if let delta = choice.delta {
                        if let content = delta.content {
                            onEvent(.content(content))
                        }
                        if let reasoning = delta.reasoning {
                            onEvent(.reasoning(reasoning))
                        }
                        if let toolCalls = delta.toolCalls {
                            onEvent(.toolCalls(toolCalls))
                        }
                    }
                    if choice.finishReason != nil {
                        onEvent(.finish(choice.finishReason ?? ""))
                    }
                }
            }
            currentEvent = ""
        }
        for try await line in bytes.lines {
            if line.hasPrefix("data: ") {
                let data = String(line.dropFirst(6))
                if data == "[DONE]" {
                    // Хвостовой кадр (поток без финального blank line)
                    // не теряется: флашим перед завершением.
                    if !currentEvent.isEmpty { flushEvent() }
                    onEvent(.done)
                    return
                }
                // Предыдущий кадр закрылся новой data-строкой.
                if !currentEvent.isEmpty { flushEvent() }
                currentEvent = data
            } else if line.isEmpty && !currentEvent.isEmpty {
                flushEvent()
            }
        }
        // Поток без [DONE]: хвостовой кадр не теряется.
        if !currentEvent.isEmpty { flushEvent() }
    }
    
    // MARK: - Health Check
    
    /// Checks if the ACP server is reachable
    /// - Input: нет
    /// - Output: ACPHealthResponse
    /// - What: Checks if the ACP server is reachable
    /// - Dependencies: `ACPHealthResponse`, `URLRequest`, `GET`, `Accept`, `HTTPURLResponse`, `ACPError.connectionFailed`
    package func health() async throws -> ACPHealthResponse {
        let url = baseURL.appendingPathComponent("health")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw ACPError.connectionFailed
        }
        
        return try decoder.decode(ACPHealthResponse.self, from: data)
    }
    
    // MARK: - Models
    
    /// Lists available models from the ACP server
    /// - Input: нет
    /// - Output: [ACPModel]
    /// - What: Lists available models from the ACP server
    /// - Dependencies: `ACPModel`, `URLRequest`, `GET`, `Accept`, `HTTPURLResponse`, `ACPError.connectionFailed`
    package func listModels() async throws -> [ACPModel] {
        let url = baseURL.appendingPathComponent("models")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw ACPError.connectionFailed
        }
        
        let wrapper = try decoder.decode(ACPModelsWrapper.self, from: data)
        return wrapper.data ?? wrapper.models ?? []
    }
}

// MARK: - Request Models

// ACPContentPart, ACPRequestMessage, ACPRequestToolCall, ACPRequestToolCallFunction,
// ACPRequestTool, ACPRequestToolFunction and ACPRequestBodyBuilder moved to
// ACPMessageTypes.swift (Foundation-only, unit-testable).

// MARK: - Response Models

package struct ACPChatResponse: Codable {
    package let id: String
    package let object: String
    package let created: Int64
    package let model: String
    package let choices: [ACPChoice]
    package let usage: ACPUsage?

}

package struct ACPChoice: Codable {
    package let index: Int
    package let message: ACPResponseMessage
    package let finishReason: String?

    
    package enum CodingKeys: String, CodingKey {
        case index
        case message
        case finishReason = "finish_reason"
    }
}

package struct ACPResponseMessage: Codable {
    package let role: String
    package let content: String?
    package let reasoning: String?
    package let toolCalls: [ACPResponseToolCall]?

    
    package enum CodingKeys: String, CodingKey {
        case role, content, reasoning
        case toolCalls = "tool_calls"
    }
}

package struct ACPResponseToolCall: Codable {
    package let id: String
    package let type: String
    package let function: ACPResponseToolCallFunction

}

package struct ACPResponseToolCallFunction: Codable {
    package let name: String
    package let arguments: String

}

// MARK: - Streaming Models

package struct ACPChatStreamChunk: Codable {
    package let id: String?
    package let object: String?
    package let created: Int64?
    package let model: String?
    package let choices: [ACPStreamChoice]?

}

package struct ACPStreamChoice: Codable {
    package let index: Int?
    package let delta: ACPStreamDelta?
    package let finishReason: String?

    
    package enum CodingKeys: String, CodingKey {
        case index, delta
        case finishReason = "finish_reason"
    }
}

package struct ACPStreamDelta: Codable {
    package let role: String?
    package let content: String?
    package let reasoning: String?
    package let toolCalls: [ACPResponseToolCall]?

    
    package enum CodingKeys: String, CodingKey {
        case role, content, reasoning
        case toolCalls = "tool_calls"
    }
}

// MARK: - Stream Events

package enum ACPStreamEvent {
    case content(String)
    case reasoning(String)
    case toolCalls([ACPResponseToolCall])
    case finish(String)
    case done
}

// MARK: - Health & Models

package struct ACPHealthResponse: Codable {
    package let status: String
    package let version: String?
    package let message: String?

}

package struct ACPModelsWrapper: Codable {
    package let data: [ACPModel]?
    package let models: [ACPModel]?  // Fallback for non-OpenAI format

}

package struct ACPModel: Codable {
    package let id: String
    package let object: String?
    package let created: Int64?
    package let ownedBy: String?

    
    package enum CodingKeys: String, CodingKey {
        case id, object, created
        case ownedBy = "owned_by"
    }
}

// MARK: - ACP Error

package enum ACPError: Error, LocalizedError {
    case httpError(statusCode: Int, message: String)
    case connectionFailed
    case invalidURL
    case decodingError(Error)
    case emptyResponse
    
    package var errorDescription: String? {
        switch self {
        case .httpError(let code, let message):
            return "ACP HTTP error \(code): \(message)"
        case .connectionFailed:
            return "ACP connection failed"
        case .invalidURL:
            return "Invalid ACP server URL"
        case .decodingError(let error):
            return "ACP decoding error: \(error.localizedDescription)"
        case .emptyResponse:
            return "The ACP provider returned an empty response. Check the selected model and retry."
        }
    }
}
