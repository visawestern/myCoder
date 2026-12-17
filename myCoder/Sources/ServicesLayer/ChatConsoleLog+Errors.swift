import Foundation

import MyCoderServicesLogging

/// Диагностика сетевых ошибок остаётся в Services: базовый Logging-модуль
/// не знает о `DirectChatError` и потому не зависит от сетевого слоя.
extension ChatConsoleLog {
    /// - Input: ошибка запроса к провайдеру.
    /// - Output: короткий человекочитаемый текст (HTTP-код + `error.message`).
    /// - What: из JSON-тела достаёт `error.message`/`detail`, иначе начало тела.
    /// - Dependencies: `DirectChatError`, `ChatConsoleLog.providerMessage`.
    package static func shortError(_ error: Error) -> String {
        if case DirectChatError.http(let status, let body) = error {
            let message = providerMessage(in: body) ?? String(body.prefix(160))
            return message.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(message)"
        }
        if let local = error as? LocalizedError, let text = local.errorDescription {
            return String(text.prefix(200))
        }
        return String(String(describing: error).prefix(200))
    }
}
