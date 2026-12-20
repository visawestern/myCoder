import Foundation

/// Описание запроса на откат диалога (`chat.rollback`). Чистая структура:
/// разбор параметров выполняется без AppState/UI и покрыт юнит-тестами.
package struct RollbackRequest: Equatable, Sendable {
    package let messageID: String
    package let chatID: String?

    package init(messageID: String, chatID: String? = nil) {
        self.messageID = messageID
        self.chatID = chatID
    }
}

extension AppActionRouter {
    /// Чистый разбор параметров `chat.rollback` (покрыт юнит-тестами).
    ///
    /// `nonisolated`: парсер не трогает AppState/UI, поэтому не должен
    /// наследовать `@MainActor` роутера — иначе его нельзя вызвать из
    /// синхронного юнит-теста (это ломало сборку тестового таргета).
    /// - Input: `params` — [String: Any], `defaultChatID` — String?
    /// - Output: RollbackRequest
    /// - What: Чистый разбор параметров `chat.rollback` (покрыт юнит-тестами).
    /// - Dependencies: `RollbackRequest`, `AppActionError.missingParameter`
    package nonisolated static func rollbackRequest(params: [String: Any], defaultChatID: String? = nil) throws -> RollbackRequest {
        // Пробельный идентификатор — это отсутствующий идентификатор: API
        // клиенты часто шлют " " вместо пустой строки.
        let trimmedMessageID = (params["messageId"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedMessageID.isEmpty else {
            throw AppActionError.missingParameter("messageId")
        }
        let trimmedChatID = (params["chatId"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let chatID = (trimmedChatID?.isEmpty == false ? trimmedChatID : nil) ?? defaultChatID
        return RollbackRequest(messageID: trimmedMessageID, chatID: chatID)
    }
}
