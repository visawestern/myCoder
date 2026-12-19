import Foundation

import MyCoderCore
import MyCoderServicesLogging

/// Запросы к внешним агентам для хода через движок (книга, п. 3.1): вью не
/// обращается к модели сама, а передаёт настройки и колбэки показа.
extension ExternalAgentReply {
    /// - Input: клиент ACP, сообщения, модель, агент, вариант, параметры,
    ///   id провайдера для учёта, кнопка «Повторить сейчас» и показ повтора.
    /// - Output: ответ агента.
    /// - What: один нестриминговый запрос с повторами клиента (пустой ответ
    ///   повторяется и в конце даёт `ACPError.emptyResponse`); параметры
    ///   модели доходят до ACP (E06).
    /// - Dependencies: `ACPClient.retryingCompletion`, `ACPClient.sendChatCompletion`.
    package static func acp(client: ACPClient,
                            messages: [ACPRequestMessage],
                            model: String,
                            agent: String,
                            variant: String?,
                            parameters: ModelCallParameters,
                            providerID: String,
                            retryNow: RetryNowSignal?,
                            onRetry: @escaping (RetryNotice) async -> Void) async throws -> ExternalAgentReply {
        let response = try await ACPClient.retryingCompletion(
            retryNow: retryNow, onStatus: onRetry, onCountdown: onRetry
        ) {
            try await client.sendChatCompletion(messages: messages, model: model, agent: agent,
                                                variant: variant, parameters: parameters, stream: false)
        }
        return ExternalAgentReply(
            text: response.choices.first?.message.content ?? "",
            reasoning: response.choices.first?.message.reasoning,
            usage: response.usage.map { UsageCapture(acpUsage: $0, modelID: response.model, providerID: providerID) })
    }

    /// - Input: адрес и заголовки `opencode serve`, провайдер, модель, текст
    ///   хода, ключ чата для сессии сервера, «Повторить сейчас», показ
    ///   повтора и живого хода инструментов сервера.
    /// - Output: ответ агента.
    /// - What: один путь с повторами (книга, п. 1.2): после принятия запроса
    ///   ответ восстанавливается чтением, а не повторной отправкой; сессия
    ///   сервера запоминается для следующего хода чата.
    /// - Dependencies: `OpenCodeServeClient.retryingTurn`, `OpenCodeServeSessionStore`.
    package static func openCode(baseURL: String,
                                 headers: [String: String],
                                 providerID: String,
                                 model: String,
                                 text: String,
                                 chatKey: String,
                                 retryNow: RetryNowSignal?,
                                 onRetry: @escaping (RetryNotice) async -> Void,
                                 onProgress: @escaping (String, [StreamingToolCard], [String]) async -> Void)
        async throws -> ExternalAgentReply {
        let result = try await OpenCodeServeClient.retryingTurn(
            baseURL: baseURL, headers: headers, modelID: model, text: text,
            providerID: providerID, sessionID: OpenCodeServeSessionStore.shared.sessionID(for: chatKey),
            retryNow: retryNow, onStatus: onRetry, onProgress: onProgress)
        OpenCodeServeSessionStore.shared.remember(sessionID: result.sessionID, for: chatKey)
        return ExternalAgentReply(text: result.content)
    }
}

extension MimoServeClient {
    /// - Input: сессия сервера, текст сообщения, настройки отправки и
    ///   параметры модели.
    /// - Output: текст ответа ассистента.
    /// - What: шаг хода MiMo Serve через движок (книга, п. 2.2, 3.1): сервер
    ///   помнит историю, уходит только последнее сообщение движка.
    /// - Dependencies: `sendMessage`, `SessionSendLogic.assistantResponse`,
    ///   `GenerationLogStore.record`.
    package func sessionReply(sessionID: String, text: String, options: MessageSendOptions,
                              parameters: ModelCallParameters) async throws -> String {
        await GenerationLogStore.record(sessionID, "loop sendBack \(text.count) chars")
        let messages = try await sendMessage(sessionID: sessionID, parts: [["type": "text", "text": text]],
                                             options: options, parameters: parameters)
        return SessionSendLogic.assistantResponse(from: messages)?.textContent ?? ""
    }
}
