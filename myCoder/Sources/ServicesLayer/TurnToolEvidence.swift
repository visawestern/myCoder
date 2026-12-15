import Foundation

import MyCoderCore
import MyCoderStorage
/// Факты выполненного хода для ревьюеров (гейт качества, верификация цели).
///
/// Раньше ревьюер получал только `Message.content` — финальную прозу, а все
/// вызовы инструментов лежат в `parts` свёрнутыми спойлерами. Ревьюер писал
/// «инструмент не вызван» при реально выполненной работе, авто-продолжение
/// заставляло модель повторять уже сделанное — повторные вызовы и сожжённые
/// токены (live 2026-12-08). Здесь проза дополняется компактным списком
/// ИСПОЛНЕННЫХ инструментов со статусами; рассуждения и служебные части
/// не включаются (экономия токенов ревьюера).
package enum TurnToolEvidence {

    /// Верхняя граница evidence, отдаваемого ревьюеру.
    package static let maxEvidenceCharacters = 16_000
    /// Обрезка одного результата инструмента в evidence.
    package static let maxResultSnippetCharacters = 240
    /// Обрезка сводки аргументов одного вызова.
    package static let maxArgsSnippetCharacters = 160

    /// - Input: части сообщения и fallback (финальная проза `content`).
    /// - Output: проза + раздел исполненных инструментов, либо fallback как есть.
    /// - What: собирает из `parts` факты вызовов (имя, аргументы, статус, сниппет результата); без tool-вызовов возвращает fallback без изменений.
    /// - Dependencies: `MessagePartContent`.
    package static func evidenceText(parts: [MessagePartContent], fallbackContent: String) -> String {
        let tools = parts.compactMap { part -> MessagePartContent.ToolCallInfo? in
            if case .toolCall(let name, let args, let result, _) = part {
                return toolInfo(name: name, args: args, result: result)
            }
            return nil
        }
        guard !tools.isEmpty else { return fallbackContent }
        var sections: [String] = []
        let prose = parts.compactMap { part -> String? in
            if case .text(let text) = part, !text.isEmpty { return text }
            return nil
        }.joined(separator: "\n")
        if !prose.isEmpty { sections.append(prose) }
        sections.append(toolLines(tools).joined(separator: "\n"))
        let joined = sections.joined(separator: "\n\n")
        guard joined.count > maxEvidenceCharacters else { return joined }
        return String(joined.prefix(maxEvidenceCharacters)) + "\n…[evidence truncated]"
    }

    /// - Input: части сообщения.
    /// - Output: только раздел «ИСПОЛНЕННЫЕ ИНСТРУМЕНТЫ» (без прозы), пустая строка без вызовов.
    /// - What: компактный журнал вызовов хода для отдельной секции промпта ревьюера (без дублей прозы).
    /// - Dependencies: `MessagePartContent`.
    package static func toolsSection(parts: [MessagePartContent]) -> String {
        let tools = parts.compactMap { part -> MessagePartContent.ToolCallInfo? in
            if case .toolCall(let name, let args, let result, _) = part {
                return toolInfo(name: name, args: args, result: result)
            }
            return nil
        }
        guard !tools.isEmpty else { return "" }
        var lines = toolLines(tools)
        let joined = lines.joined(separator: "\n")
        guard joined.count > maxEvidenceCharacters else { return joined }
        lines = []
        return String(joined.prefix(maxEvidenceCharacters)) + "\n…[evidence truncated]"
    }

    /// - Input: нормализованные записи вызовов.
    /// - Output: строки журнала с заголовком секции.
    /// - What: единое форматирование линий evidence для обоих путей сборки.
    /// - Dependencies: `snippet(_:limit:)`.
    private static func toolLines(_ tools: [MessagePartContent.ToolCallInfo]) -> [String] {
        var lines = ["--- ИСПОЛНЕННЫЕ ИНСТРУМЕНТЫ (факт хоста) ---"]
        for tool in tools {
            var line = "- \(tool.name) \(snippet(tool.args, limit: maxArgsSnippetCharacters)) -> \(tool.status)"
            if let result = tool.resultSnippet, !result.isEmpty {
                line += ": \(result)"
            }
            lines.append(line)
        }
        return lines
    }

    /// - Input: части сообщения.
    /// - Output: строки успешных вызовов (`- name key=value -> OK`), пустая строка если успешных нет.
    /// - What: итог «уже выполнено» для feedback авто-продолжения, чтобы модель не повторяла сделанное; ключевой аргумент (путь/команда/запрос) делает строки осмысленными, дубли схлопнуты.
    /// - Dependencies: `MessagePartContent`, `argumentSummary`.
    package static func successfulCallsSummary(parts: [MessagePartContent]) -> String {
        var lines: [String] = []
        var seen = Set<String>()
        for part in parts {
            guard case .toolCall(let name, let args, let result, _) = part,
                  let result, !isFailed(result) else { continue }
            let line = "- \(name)\(argumentSummary(name: name, args: args)) -> OK"
            guard seen.insert(line).inserted else { continue }
            lines.append(line)
            if lines.count >= 25 { break }
        }
        return lines.joined(separator: "\n")
    }

    /// - Input: имя тула и сырые JSON-аргументы.
    /// - Output: ` key=value` сниппет или пустая строка.
    /// - What: выбирает самый идентифицирующий аргумент (путь, команду, запрос, url, паттерн), чтобы сводка называла ЧТО сделано, а не только тул.
    /// - Dependencies: `ChatWorkStateService.arguments`, `snippet`.
    private static func argumentSummary(name: String, args: String) -> String {
        guard let dict = ChatWorkStateService.arguments(from: args) else { return "" }
        for key in ["path", "file_path", "filePath", "command", "query", "url", "pattern", "directory"] {
            if let value = dict[key], !value.isEmpty {
                return " \(key)=\(snippet(value, limit: 100))"
            }
        }
        return ""
    }

    /// - Input: результат инструмента модельной строкой.
    /// - Output: true при признаках отказа/ошибки в начале или тексте результата.
    /// - What: детерминированная классификация OK/FAILED для evidence без модели.
    /// - Dependencies: none.
    package static func isFailed(_ result: String) -> Bool {
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("error")
            || trimmed.contains("validation error")
            || trimmed.contains("was not executed")
            || trimmed.contains("not executed")
    }

    /// - Input: имя/аргументы/результат одного tool-вызова.
    /// - Output: нормализованная запись evidence со статусом.
    /// - What: приводит результат к одной строке-сниппету с жёсткими границами длины.
    /// - Dependencies: none.
    private static func toolInfo(
        name: String, args: String, result: String?
    ) -> MessagePartContent.ToolCallInfo {
        let status: String
        let resultSnippet: String?
        switch result {
        case nil:
            status = "NO RESULT"
            resultSnippet = nil
        case let value? where isFailed(value):
            status = "FAILED"
            resultSnippet = snippet(value, limit: maxResultSnippetCharacters)
        case let value?:
            status = "OK"
            resultSnippet = snippet(value, limit: maxResultSnippetCharacters)
        }
        return MessagePartContent.ToolCallInfo(
            name: name, args: args, status: status, resultSnippet: resultSnippet)
    }

    /// - Input: строка и лимит символов.
    /// - Output: одна строка длиной не больше лимита.
    /// - What: схлопывает переносы и обрезает сниппет для evidence.
    /// - Dependencies: none.
    private static func snippet(_ text: String, limit: Int) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard oneLine.count > limit else { return oneLine }
        return String(oneLine.prefix(limit)) + "…"
    }
}

extension MessagePartContent {
    /// Нормализованная запись tool-вызова для evidence.
    package struct ToolCallInfo {
        package let name: String
        package let args: String
        package let status: String
        package let resultSnippet: String?

        package init(name: String, args: String, status: String, resultSnippet: String? = nil) {
            self.name = name
            self.args = args
            self.status = status
            self.resultSnippet = resultSnippet
        }
    }
}
