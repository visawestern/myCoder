import Foundation

import MyCoderCore
import MyCoderStorage
package enum MessageEditLogic {

    package struct Draft {
        package let text: String
        package let images: [ClipboardImage]
        package let files: [FileInfo]

        package init(text: String, images: [ClipboardImage], files: [FileInfo]) {
            self.text = text
            self.images = images
            self.files = files
        }
    }

    /// - Input: `message`.
    /// - Output: черновик текста, картинок и файлов.
    /// - What: собирает поля сообщения для повторной отправки/правки.
    /// - Dependencies: `messageText(from:)`, `imagesFromMessage`, `Message`.
    package static func draft(from message: Message) -> Draft {
        Draft(
            text: messageText(from: message),
            images: imagesFromMessage(message),
            files: message.files ?? []
        )
    }

    /// - Input: `message`.
    /// - Output: склеенный текст текстовых частей.
    /// - What: проходит части и собирает непустые `.text`.
    /// - Dependencies: `Message`.
    package static func messageText(from message: Message) -> String {
        var texts: [String] = []
        for part in message.parts {
            if case .text(let value) = part, !value.isEmpty {
                texts.append(value)
            }
        }
        if texts.isEmpty, !message.content.isEmpty {
            texts.append(message.content)
        }
        return texts.joined(separator: "\n\n")
    }

    /// - Input: `message`.
    /// - Output: изображения из частей без повторов.
    /// - What: собирает картинки, дедуплицируя по ключу.
    /// - Dependencies: `ClipboardImage`, `Message`.
    package static func imagesFromMessage(_ message: Message) -> [ClipboardImage] {
        var images: [ClipboardImage] = []
        var seen = Set<String>()

        for part in message.parts {
            if case .image(let base64, let mimeType) = part,
               !base64.isEmpty,
               seen.insert(base64).inserted {
                images.append(ClipboardImage(base64: base64, mimeType: mimeType))
            }
        }

        for image in MessageDisplayLogic.attachedImagesForDisplay(message) where seen.insert(image.base64).inserted {
            images.append(image)
        }

        return images
    }

    /// - Input: `message`.
    /// - Output: true, если сообщение не стримится и роль user/assistant.
    /// - What: условие доступности правки.
    /// - Dependencies: `Message`.
    package static func canEdit(_ message: Message) -> Bool {
        !message.isStreaming && (message.role == .user || message.role == .assistant)
    }

    /// - Input: `message`.
    /// - Output: true, если сообщение можно отправить заново.
    /// - What: не стримится, а для user есть текст или картинки.
    /// - Dependencies: `draft(from:)`, `imagesFromMessage`.
    package static func canResend(_ message: Message) -> Bool {
        guard !message.isStreaming else { return false }
        if message.role == .user {
            return !draft(from: message).text.isEmpty || !imagesFromMessage(message).isEmpty
        }
        return message.role == .assistant
    }

    /// Панель кнопок под сообщением (копировать … сырой ответ).
    ///
    /// `hasToolCalls` больше НЕ скрывает панель (живой дефект 2026-11-08:
    /// у ответа с действиями кнопок не было вовсе). Скрываем только пока
    /// идёт стриминг или у сообщения нет текста/вложений и это не прерванный ответ.
    /// - Input: `hasToolCalls` — Bool, `isStreaming` — Bool, `canEdit` — Bool, `displayText` — String, `hasAttachments` — Bool
    /// - Output: Bool
    /// - What: Панель кнопок под сообщением (копировать … сырой ответ).
    /// - Dependencies: нет
    package static func shouldShowActions(
        hasToolCalls: Bool,
        isStreaming: Bool,
        canEdit: Bool,
        displayText: String,
        hasAttachments: Bool = false,
        isInterruptedAssistant: Bool = false
    ) -> Bool {
        _ = hasToolCalls
        return !isStreaming
            && (!displayText.isEmpty || hasAttachments || isInterruptedAssistant)
            && (canEdit || !displayText.isEmpty)
    }
}

extension Notification.Name {
    package static let editMessage = Notification.Name("MiMoEditMessage")
    package static let resendMessage = Notification.Name("MiMoResendMessage")
    package static let retryMessage = Notification.Name("MiMoRetryMessage")
    package static let stopGeneration = Notification.Name("MiMoStopGeneration")
    package static let undoLastOperation = Notification.Name("MiMoUndoLastOperation")
}
