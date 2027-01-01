import Foundation

import MyCoderCore
import MyCoderStorage
package enum ChatCopyResult: Equatable {
    case copied(String)
    case empty
}

package enum ChatCopyLogic {
    /// - Input: `messages`.
    /// - Output: `.empty` или `.copied(transcript)`.
    /// - What: строит транскрипт и решает, что копировать.
    /// - Dependencies: `transcript`.
    package static func result(from messages: [Message]) -> ChatCopyResult {
        let value = transcript(from: messages)
        return value.isEmpty ? .empty : .copied(value)
    }

    /// - Input: `messages`.
    /// - Output: транскрипт для буфера обмена.
    /// - What: берёт отображаемые сообщения, их видимый текст и подписывает роли.
    /// - Dependencies: `MessageDisplayLogic`, `visibleText`.
    package static func transcript(from messages: [Message]) -> String {
        MessageDisplayLogic.messagesForDisplay(messages).compactMap { message -> String? in
            let text = visibleText(for: message)
            guard !text.isEmpty else { return nil }
            let role: String
            switch message.role {
            case .user: role = "User"
            case .assistant: role = "Assistant"
            case .system: role = "System"
            }
            return "\(role):\n\(text)"
        }
        .joined(separator: "\n\n---\n\n")
    }

    /// - Input: `message`.
    /// - Output: очищенный видимый текст.
    /// - What: собирает sanitized-текстовые части из отображаемых.
    /// - Dependencies: `MessageDisplayLogic.chatDisplayParts`, `MessageContentSanitizerLogic`.
    private static func visibleText(for message: Message) -> String {
        var chunks: [String] = []
        for part in MessageDisplayLogic.chatDisplayParts(message.parts) {
            if case .text(let value) = part,
               let sanitized = MessageContentSanitizerLogic.sanitizedTextPart(value) {
                chunks.append(sanitized)
            }
        }
        if chunks.isEmpty,
           let sanitized = MessageContentSanitizerLogic.sanitizedTextPart(message.content) {
            chunks.append(sanitized)
        }
        return chunks.joined(separator: "\n\n")
    }
}

extension Notification.Name {
    package static let copyEntireChat = Notification.Name("MiMoCopyEntireChat")
    package static let copyEntireChatCompleted = Notification.Name("MiMoCopyEntireChatCompleted")
    package static let copyEntireChatUnavailable = Notification.Name("MiMoCopyEntireChatUnavailable")
}
