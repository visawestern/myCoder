import Foundation

import MyCoderCore
import MyCoderStorage

extension MessageDisplayLogic {
    /// - Input: `message`.
    /// - Output: true, если есть image-части.
    /// - What: ищет `.image` среди частей.
    /// - Dependencies: `MessagePartContent`.
    package static func hasImageParts(_ message: Message) -> Bool {
        message.parts.contains { part in
            if case .image = part { return true }
            return false
        }
    }

    /// Legacy `attachedImages` are ignored when the same images already live in `parts`.
    /// - Input: `message` — Message
    /// - Output: [ClipboardImage]
    /// - What: Legacy `attachedImages` are ignored when the same images already live in `parts`.
    /// - Dependencies: `Message`, `ClipboardImage`
    package static func attachedImagesForDisplay(_ message: Message) -> [ClipboardImage] {
        guard !hasImageParts(message), let attached = message.attachedImages else { return [] }
        return attached
    }

    /// Все картинки, которые должно показать сообщение (C5).
    ///
    /// Вход: `message` — сообщение с `.image`-частями или legacy
    /// `attachedImages`.
    /// Выход: непустые картинки в порядке частей; если частей нет — legacy
    /// вложения.
    /// Зависимости: `MessagePartContent`, `ClipboardImage`.
    /// - Input: `message` — Message
    /// - Output: [ClipboardImage]
    /// - What: Все картинки, которые должно показать сообщение (C5).
    /// - Dependencies: `Message`, `ClipboardImage`
    package static func imagesForDisplay(_ message: Message) -> [ClipboardImage] {
        let fromParts: [ClipboardImage] = message.parts.compactMap { part in
            guard case .image(let base64, let mimeType) = part, !base64.isEmpty else {
                return nil
            }
            return ClipboardImage(base64: base64, mimeType: mimeType)
        }
        if !fromParts.isEmpty { return fromParts }
        return (message.attachedImages ?? []).filter { !$0.base64.isEmpty }
    }

    /// Части сообщения без картинок — их рисует коллаж, а не вертикальный
    /// текстовый поток (C5).
    ///
    /// Вход: `parts` — части сообщения.
    /// Выход: тот же порядок без `.image`.
    /// Зависимости: `MessagePartContent`.
    /// - Input: `parts` — [MessagePartContent]
    /// - Output: [MessagePartContent]
    /// - What: Части сообщения без картинок — их рисует коллаж, а не вертикальный текстовый поток (C5).
    /// - Dependencies: `MessagePartContent`
    package static func withoutImageParts(_ parts: [MessagePartContent]) -> [MessagePartContent] {
        parts.filter { part in
            if case .image = part { return false }
            return true
        }
    }
}
