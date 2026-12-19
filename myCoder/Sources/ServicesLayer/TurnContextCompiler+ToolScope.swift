import Foundation
import MyCoderCore

extension TurnContextCompiler {
    /// Правила из пакета контекста в рамках инструментов хода (книга, п. 1.4).
    ///
    /// Инструкции проекта (AGENTS.md, CLAUDE.md и др.) и подобранные навыки
    /// (SKILL.md) уходят в итоговый запрос рядом с системными правилами. Раньше
    /// согласованность с контрактом проверялась только для системного промпта:
    /// AGENTS.md с «use the task tool» в ходе без `task` снова требовал
    /// недоступный инструмент.
    ///
    /// - Input: секция правил и имена инструментов контракта хода
    ///   (nil — контракт неизвестен, например в превью контекста).
    /// - Output: та же секция, если она не ссылается на отсутствующие
    ///   инструменты; иначе текст с ограничением области и пометками.
    /// - What: применяет ту же проекцию, что и к правилам владельца
    ///   (`TurnRulePrompt.scoped`): запреты, условия, примеры и остальной текст
    ///   сохраняются, явная команда вызвать недоступный инструмент становится
    ///   пометкой «inactive this turn». Сохранённый файл на диске не меняется.
    /// - Dependencies: `HarnessDecisionLogic.missingTools`, `TurnRulePrompt.scoped`,
    ///   `WebEmulatedTool`.
    static func scopedToTurnTools(_ section: ContextSection, toolNames: [String]?) -> ContextSection {
        guard let toolNames else { return section }
        let tools = toolNames.compactMap(WebEmulatedTool.init(rawValue:))
        let missingBuiltins = HarnessDecisionLogic.missingTools(requiredBy: [section.body], tools: tools)
        // Даже полный штатный каталог не гарантирует доступность динамических
        // MCP-схем. Разбор явных команд сверяет имя с контрактом целиком.
        let body = TurnRulePrompt.scoped(section.body, allowed: toolNames, archiveTools: nil,
                                         onlyIfChanged: missingBuiltins.isEmpty)
        return ContextSection(title: section.title, body: body)
    }
}
