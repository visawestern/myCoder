import Foundation
import MyCoderCore

/// Преобразования значений между моделью чата и строками базы.
extension DatabaseBridge {

    // MARK: - Helper Methods

    /// Преобразует роль сообщения в строку для БД.
    ///
    /// - Input: role — MessageRole.
    /// - Output: String — user, assistant или system.
    /// - What: Прямое сопоставление case → строка.
    /// - Dependencies: MessageRole
    package func roleToString(_ role: MessageRole) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }

    /// Преобразует строку из БД в роль сообщения.
    ///
    /// - Input: string — сохранённое значение роли.
    /// - Output: MessageRole — соответствующая роль; неизвестная строка трактуется как .user.
    /// - What: switch по строкам user/assistant/system с запасным вариантом .user.
    /// - Dependencies: MessageRole
    package func stringToRole(_ string: String) -> MessageRole {
        switch string {
        case "user": return .user
        case "assistant": return .assistant
        case "system": return .system
        default: return .user
        }
    }

    /// Декодирует JSON с параметрами отправки сообщения.
    ///
    /// - Input: json — JSON-строка или nil.
    /// - Output: MessageSendInfo? — nil при nil, неверной кодировке или ошибке декодирования.
    /// - What: Переводит строку в UTF-8 Data и декодирует через JSONDecoder.
    /// - Dependencies: MessageSendInfo, JSONDecoder
    package static func decodeSendInfo(_ json: String?) -> MessageSendInfo? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return AppLog.attempt("Decode message send info") {
            try JSONDecoder().decode(MessageSendInfo.self, from: data)
        }
    }

    /// Кодирует параметры отправки сообщения в JSON-строку.
    ///
    /// - Input: info — MessageSendInfo или nil.
    /// - Output: String? — JSON или nil при nil/ошибке кодирования.
    /// - What: Кодирует через JSONEncoder и превращает Data в UTF-8 строку.
    /// - Dependencies: MessageSendInfo, JSONEncoder
    package static func encodeSendInfo(_ info: MessageSendInfo?) -> String? {
        guard let info,
              let data = AppLog.attempt("Encode message send info", { try JSONEncoder().encode(info) })
        else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
