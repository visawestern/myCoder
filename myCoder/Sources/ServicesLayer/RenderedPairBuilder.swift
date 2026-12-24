import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage
/// Чистая сборка данных рендера строки (`RenderedRowData`): разбор
/// markdown-сегментов по каждому текстовому фрагменту, сегменты
/// контента и inline-пути картинок — всё один раз, с последующим
/// кэшированием в `RenderedMessageStore`.
package enum RenderedPairBuilder {
    /// Стабильный хэш контента строки: текст, reasoning, части (включая
    /// результаты тулов), карточки одобрения и стриминг-флаг. Меняется
    /// при изменении любого из них — этого достаточно для инвалидации.
    ///
    /// Вход: `message` и корень проекта (влияет на inline-пути картинок).
    /// Выход: число-хэш.
    /// Зависимости: нет (чистая функция).
    /// - Input: `message` — Message, `projectRoot` — String?
    /// - Output: Int
    /// - What: Стабильный хэш контента строки: текст, reasoning, части (включая результаты тулов), карточки одобрения и стриминг-флаг. Меняется при изменении любого из них — этого достаточно для инвалидации.
    /// - Dependencies: `Message`, `Hasher`
    package static func contentHash(message: Message, projectRoot: String? = nil) -> Int {
        var hasher = Hasher()
        // The same message rendered under a different project root resolves
        // inline image paths differently — the cached row must be rebuilt.
        hasher.combine(projectRoot)
        hasher.combine(message.content)
        hasher.combine(message.reasoning)
        hasher.combine(message.isStreaming)
        for part in message.parts {
            switch part {
            case .toolCall(let name, let args, let result, let callID):
                hasher.combine("tool")
                hasher.combine(name)
                hasher.combine(args)
                hasher.combine(result)
                hasher.combine(callID)
            case .compiledContext(let text):
                // The compiled context is a 1+ MB payload rendered as one
                // static capsule; its body is never laid out in the row.
                // Hashing it per row made the feed re-read the whole chat
                // (live freeze 2026-12-07). Fingerprint = size + head/tail:
                // a same-length replacement changes the hash, cost is O(256).
                hasher.combine("compiled-context")
                hasher.combine(text.count)
                hasher.combine(text.prefix(128))
                hasher.combine(text.suffix(128))
            default:
                hasher.combine(part.id)
            }
        }
        for approval in message.pendingApprovals {
            hasher.combine(approval.id)
            hasher.combine(approval.callID)
        }
        return hasher.finalize()
    }

    /// Собрать данные рендера строки.
    ///
    /// Вход: `message`; `projectRoot` — корень проекта для путей картинок.
    /// Выход: `RenderedRowData` (сегменты по текстам, сегменты контента,
    /// inline-пути).
    /// Зависимости: `MessageContentSanitizerLogic`, `MarkdownMediaSegmentLogic`,
    /// `MessageContentSegment`, `MessageRowPartsLogic`, `MessageDisplayLogic`,
    /// `ChatImagePathLogic`.
    /// - Input: `message` — Message, `projectRoot` — String?, `imagePaths` —
    ///   кэш путей окна (nil — разбор без памяти, для фоновой сборки).
    /// - Output: RenderedRowData
    /// - What: Собрать данные рендера строки.
    /// - Dependencies: `Message`, `RenderedRowData`, `MessageContentSanitizerLogic.displayTexts`, `MarkdownMediaSegment`, `MarkdownMediaSegmentLogic.segments`, `MessageContentSegment.build`
    package static func buildRow(message: Message, projectRoot: String?,
                                 imagePaths: ChatImagePathExtractionCache? = nil) -> RenderedRowData {
        buildRow(
            message: message, projectRoot: projectRoot, imagePaths: imagePaths,
            contentHash: contentHash(message: message, projectRoot: projectRoot)
        )
    }

    /// - Input: тот же снимок сообщения/корня и уже вычисленный для него хэш.
    /// - Output: данные отрисовки с переданным хэшем.
    /// - What: повторно не хэширует строку при промахе кэша.
    /// - Dependencies: разбор Markdown и путей картинок.
    static func buildRow(message: Message, projectRoot: String?,
                         imagePaths: ChatImagePathExtractionCache?, contentHash: Int) -> RenderedRowData {
        let partTexts = message.parts.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }
        let displayTexts = MessageContentSanitizerLogic.displayTexts(
            partTexts: partTexts,
            fallback: message.content
        )

        // displayTexts already passed sanitizedTextPart inside displayTexts().
        // The usual single fragment needs neither a map allocation nor a key hash;
        // multiple fragments retain exact dictionary semantics, including duplicates.
        let segmentsByText: RenderedSegmentIndex
        if displayTexts.count == 1, let text = displayTexts.first {
            segmentsByText = .single(text: text, segments: MarkdownMediaSegmentLogic.segments(from: text))
        } else {
            var mapped: [String: [MarkdownMediaSegment]] = [:]
            for text in displayTexts {
                mapped[text] = MarkdownMediaSegmentLogic.segments(from: text)
            }
            segmentsByText = .mapped(mapped)
        }

        let contentSegments = MessageContentSegment.build(
            from: MessageRowPartsLogic.displayParts(
                parts: MessageDisplayLogic.withoutImageParts(
                    MessageDisplayLogic.chatDisplayParts(message.parts)
                ),
                content: message.content
            ),
            approvals: message.pendingApprovals,
            toolResultMeta: message.toolResultMeta
        )

        let joinedText = displayTexts.joined(separator: "\n\n")
        let inlineImagePaths = ChatImagePathLogic.extractImagePaths(
            from: joinedText,
            projectRoot: (projectRoot?.isEmpty == false) ? projectRoot : nil,
            cache: imagePaths
        )

        return RenderedRowData(
            contentHash: contentHash,
            displayTexts: displayTexts,
            segmentsByText: segmentsByText,
            contentSegments: contentSegments,
            inlineImagePaths: inlineImagePaths
        )
    }
}
