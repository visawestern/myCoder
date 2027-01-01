import Foundation

import MyCoderCore
import MyCoderStorage

/// Only the image values the collage actually renders, plus the complete
/// count used by the existing +N badge. The full image API remains unchanged.
package struct MessageImageCollageProjection {
    package let visibleImages: [ClipboardImage]
    package let totalImageCount: Int

    fileprivate init(visibleImages: [ClipboardImage], totalImageCount: Int) {
        self.visibleImages = visibleImages
        self.totalImageCount = totalImageCount
    }
}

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

    /// - Input: the current message's already loaded parts and legacy attachments.
    /// - Output: the visible collage tiles in the same order, plus the exact total.
    /// - What: scans the chosen source once. Hidden images only increment the
    ///   count; they do not need new ClipboardImage identities for their badge.
    ///   Nonempty image parts retain precedence over legacy attachments.
    /// - Dependencies: MessageImageCollageLogic's existing side-image limit.
    package static func imagesForCollage(_ message: Message) -> MessageImageCollageProjection {
        // A pair always shows both images, even if a future side limit changes.
        let limit = max(2, 1 + max(0, MessageImageCollageLogic.maxSideImages))
        var visible: [ClipboardImage] = []
        var total = 0
        for part in message.parts {
            guard case .image(let base64, let mimeType) = part, !base64.isEmpty else { continue }
            total += 1
            if visible.count < limit {
                visible.append(ClipboardImage(base64: base64, mimeType: mimeType))
            }
        }
        // Match imagesForDisplay: even empty .image parts do not suppress
        // valid legacy attachments when no nonempty part image exists.
        if total == 0 {
            for image in message.attachedImages ?? [] where !image.base64.isEmpty {
                total += 1
                if visible.count < limit { visible.append(image) }
            }
        }
        return MessageImageCollageProjection(visibleImages: visible, totalImageCount: total)
    }

    /// - Input: a message's ordered parts, tool metadata and approvals.
    /// - Output: the interleaved screenshot timeline, or nil to keep the normal collage.
    /// - What: only nonempty image parts activate the browser timeline, preserving legacy attachment fallback.
    /// - Dependencies: chatDisplayParts, MessageRowPartsLogic, MessageContentSegment.
    package static func browserScreenshotTimeline(_ message: Message) -> [MessageContentSegment]? {
        guard message.role != .user,
              message.parts.contains(where: {
                  if case .toolCall("browser_fetch", _, _, _) = $0 { return true }
                  return false
              }), message.parts.contains(where: {
                  if case .image(let base64, _) = $0 { return !base64.isEmpty }
                  return false
              }) else { return nil }
        let parts = chatDisplayParts(message.parts).filter {
            if case .image(let base64, _) = $0 { return !base64.isEmpty }
            return true
        }
        return MessageContentSegment.build(
            from: MessageRowPartsLogic.displayParts(parts: parts, content: message.content),
            approvals: message.pendingApprovals, toolResultMeta: message.toolResultMeta)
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
