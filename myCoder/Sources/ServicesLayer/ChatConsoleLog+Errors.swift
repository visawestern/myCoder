import Foundation

import MyCoderServicesLogging

/// Диагностика сетевых ошибок остаётся в Services: базовый Logging-модуль
/// не знает о `DirectChatError` и потому не зависит от сетевого слоя.
extension ChatConsoleLog {
    /// - Input: ошибка запроса к провайдеру.
    /// - Output: короткий человекочитаемый текст (HTTP-код + `error.message`).
    /// - What: маскирует извлечённую причину или тело до обрезки; слишком большой ответ скрыт.
    /// - Dependencies: `DirectChatError`, `ChatConsoleLog.providerMessage`, `RawDiagnosticRedaction`.
    package static func shortError(_ error: Error) -> String {
        if case DirectChatError.http(let status, let body) = error {
            return shortHTTPError(status: status, body: body)
        }
        if let local = error as? LocalizedError, let text = local.errorDescription {
            if case DirectChatError.transport = error {
                // Retry notices reach status and timeline before console sanitization.
                let maximumInspectionBytes = 512 * 1024
                guard text.utf8.prefix(maximumInspectionBytes + 1).count <= maximumInspectionBytes else {
                    return "…[masked]"
                }
                return String(RawDiagnosticRedaction.redact(text).prefix(200))
            }
            return String(text.prefix(200))
        }
        return String(String(describing: error).prefix(200))
    }

    /// - Input: HTTP status and the untrusted response body.
    /// - Output: the status with a safe provider reason, short preview or no detail.
    /// - What: bounds parsing and redacts before trimming the fallback preview.
    /// - Dependencies: `providerMessage`, `RawDiagnosticRedaction`.
    private static func shortHTTPError(status: Int, body: String) -> String {
        let prefix = "HTTP \(status)"
        let maximumInspectionBytes = 512 * 1024
        guard body.utf8.prefix(maximumInspectionBytes + 1).count <= maximumInspectionBytes else {
            return prefix + ": …[masked]"
        }
        let message: String
        if let reason = providerMessage(in: body) {
            message = RawDiagnosticRedaction.redact(reason)
        } else {
            message = String(RawDiagnosticRedaction.redact(body).prefix(160))
        }
        return message.isEmpty ? prefix : prefix + ": " + message
    }
}
