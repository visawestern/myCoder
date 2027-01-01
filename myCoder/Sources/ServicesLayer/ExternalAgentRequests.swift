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
                            authorizeDispatch: DirectRequestDispatch.Authorization? = nil,
                            onRetry: @escaping (RetryNotice) async -> Void) async throws -> ExternalAgentReply {
        let response = try await ACPClient.retryingCompletion(
            retryNow: retryNow, onStatus: onRetry, onCountdown: onRetry
        ) {
            try await client.sendChatCompletion(messages: messages, model: model, agent: agent,
                                                variant: variant, parameters: parameters, stream: false,
                                                authorizeDispatch: authorizeDispatch)
        }
        let choice = response.choices.first
        return ExternalAgentReply(
            text: choice?.message.content ?? "",
            reasoning: choice?.message.reasoning,
            usage: response.usage.map { UsageCapture(acpUsage: $0, modelID: response.model, providerID: providerID) },
            finishReason: choice?.finishReason)
    }

}

extension MimoServeClient {
    /// - Input: сессия сервера, текст сообщения, настройки отправки,
    ///   параметры модели и консоль окружения.
    /// - Output: текст ответа ассистента.
    /// - What: шаг хода MiMo Serve через движок (книга, п. 2.2, 3.1): сервер
    ///   помнит историю, уходит только последнее сообщение движка.
    /// - Dependencies: `sendMessage`, `SessionSendLogic.assistantResponse`,
    ///   `ChatConsole`.
    package func sessionReply(sessionID: String, text: String, options: MessageSendOptions,
                              parameters: ModelCallParameters, console: ChatConsole?,
                              authorizeDispatch: @escaping DirectRequestDispatch.Authorization,
                              recordRequestTrace: @Sendable (String) -> Void) async throws -> String {
        if let console {
            try await DirectRequestDispatch.check(authorizeDispatch)
            await console.record(sessionID, "loop sendBack \(text.count) chars")
        }
        let messages = try await sendMessage(sessionID: sessionID, parts: [.text(text)],
                                             options: options, parameters: parameters,
                                             authorizeDispatch: authorizeDispatch, recordRequestTrace: recordRequestTrace)
        return SessionSendLogic.assistantResponse(from: messages)?.textContent ?? ""
    }
}
