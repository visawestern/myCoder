import Foundation

import MyCoderCore
import MyCoderStorage
/// Фильтрация блоков промпта по режиму взаимодействия (книга, п. 1.7).
///
/// «Спроси пользователя» и «работай автономно» не отправляются вместе:
/// строки противоположного режима удаляются из всех блоков, а строка самого
/// режима добавляется одна. Живёт рядом с `NamedBlock` в модуле Services.
extension HarnessPromptQuality {

    /// - Input: режим и блоки промпта (заголовок, текст).
    /// - Output: блоки без строк противоположного режима.
    /// - What: гарантирует отсутствие противоречащих пар, не меняя остальной
    ///   текст; заголовки и порядок блоков сохраняются.
    /// - Dependencies: `PromptRuleBudgetLogic.markersToDrop`.
    package static func applyingInteractionMode(_ mode: PromptInteractionMode,
                                                to blocks: [NamedBlock]) -> [NamedBlock] {
        let markers = PromptRuleBudgetLogic.markersToDrop(for: mode)
        return blocks.map { block in
            let lines = block.text.components(separatedBy: "\n").filter { line in
                let lower = line.lowercased()
                return !markers.contains { lower.contains($0) }
            }
            return NamedBlock(title: block.title, text: lines.joined(separator: "\n"))
        }
    }
}
