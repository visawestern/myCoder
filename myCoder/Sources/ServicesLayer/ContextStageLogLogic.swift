import Foundation

import MyCoderCore
import MyCoderStorage
/// One-line, honest progress text for context assembly (user directive
/// 2026-11-03, п.2): the composer shows exactly what is being read right now,
/// not a generic spinner label. Pure and deterministic, so it is testable
/// without the UI.
package enum ContextStageLogLogic {

    package enum Stage: String, CaseIterable, Sendable {
        case planning
        case index
        case memory
        case graph
        case skills
        case impact
        case files
    }

    /// The source each stage is reading. Kept short on purpose: the composer
    /// line is one line, and a long sentence gets truncated by the layout.
    /// - Input: stage, literal detail, and presentation language.
    /// - Output: localized stage label with unmodified detail.
    /// - What: keep the selected source visible without translating diagnostic details.
    /// - Dependencies: `Stage`, `ContextInterfaceCopy`.
    package static func line(for stage: Stage, detail: String = "", language: AppLanguage = .russian) -> String {
        let base: String
        switch stage {
        case .planning:
            base = "Внутренняя модель выбирает файлы и символы"
        case .index:
            base = "Читаю индекс проекта"
        case .memory:
            base = "Загружаю память проекта и историю задачи"
        case .graph:
            base = "Строю граф кода: символы и связи"
        case .skills:
            base = "Подбираю скиллы под запрос"
        case .impact:
            base = "Проверяю связи и зависимости изменяемого кода"
        case .files:
            base = "Читаю выбранные файлы и собираю контекст"
        }
        let title = ContextInterfaceCopy.stage(base, language: language)
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return title }
        return "\(title) · \(trimmed)"
    }

    /// Final line after the pack is built. It states what actually made it in,
    /// so a pack with nothing in it is never presented as a full one.
    /// - Input: `fileCount` — Int, `memoryCount` — Int, `hasGraph` — Bool, `hasImpact` — Bool
    /// - Output: String
    /// - What: Final line after the pack is built. It states what actually made it in, so a pack with nothing in it is never presented as a full one.
    /// - Dependencies: нет
    package static func doneLine(fileCount: Int, memoryCount: Int, hasGraph: Bool,
                         hasImpact: Bool = false) -> String {
        var parts: [String] = []
        if fileCount > 0 { parts.append("файлов: \(fileCount)") }
        if memoryCount > 0 { parts.append("память: \(memoryCount)") }
        if hasGraph { parts.append("граф: да") }
        if hasImpact { parts.append("связи: да") }
        guard !parts.isEmpty else { return "Контекст собран без источников" }
        return "Контекст собран: " + parts.joined(separator: ", ")
    }
}
