import Foundation

import MyCoderCore
import MyCoderStorage
/// Chooses the part flow a message row renders.
///
/// Direct turns used to persist reasoning and tool parts while
/// keeping the answer only in `content`. The row rendered that content above
/// every part, so a finished reply showed its answer first and the reasoning
/// spoiler at the very end. New turns store the answer as a real text part;
/// this fallback keeps already-persisted messages in the same order by
/// appending the missing text at the end of their block flow.
package enum MessageRowPartsLogic {
    /// - Input: `parts` — разобранные части; `content` — сырой текст сообщения.
    /// - Output: части для показа: исходные или с добавленной очищенной текстовой частью.
    /// - What: подставляет очищенный текст, чтобы в поток не попал блок вызова тула.
    /// - Dependencies: `MessagePartContent`, `MessageContentSanitizerLogic`.
    package static func displayParts(
        parts: [MessagePartContent],
        content: String
    ) -> [MessagePartContent] {
        for part in parts {
            if case .text(let text) = part,
               MessageContentSanitizerLogic.sanitizedTextPart(text) != nil {
                return parts
            }
        }
        // Важно класть в поток ОЧИЩЕННЫЙ текст: сырой `content` может
        // содержать блок вызова (DSML/```tool) и статус-строку.
        guard let text = MessageContentSanitizerLogic.sanitizedTextPart(content) else {
            return parts
        }
        return parts + [.text(text)]
    }
}
