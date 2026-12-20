import Foundation
import MyCoderCore

/// Проекция текста правил на один ход. Не проверка разрешений и не анализ произвольного языка.
enum TurnRulePrompt {
    private static let scope = """
    Apply these rules within this turn's tool catalog and higher-priority constraints. Preserve all prohibitions and other applicable clauses. An unavailable-tool request is inactive: report the limitation, don't attempt or simulate it.
    """

    // Одинаковая форма имени для команд и запретов, в том числе «инструмент task».
    private static let toolReference = #"""
        (?:the\h+)?(?:(?:tool|function|инструмент|функцию)\h+)?
        (?<quote>[`"]?)(?<tool>[a-z][a-z0-9_]*)\k<quote>
        (?:\h+(?:tool|function)\b)?+
        """#

    // Только явная команда или обязанность в начале строки или после границы фразы.
    // Остальные формы (условия, естественные имена, косвенные просьбы) остаются
    // текстом под явным ограничением scope, без догадок о намерении владельца.
    // Ветки справа поглощают цитаты/примеры, прежде чем совпадёт «; use …» внутри.
    private static let directive = try! NSRegularExpression(pattern: #"""
        (?ix)
        (?: ^ \h* (?: (?:[-*+]|\d+[.)]) \h+ )?
          | [.;!?]\h+
          | ,\h+(?:and|but|then|и|но|затем)\h+ )
        (?: (?:then|затем|потом|also|также)\h+ )?
        (?<action>
            (?: (?:always|всегда)\h+ | (?:please|пожалуйста),?\h+ )*
            (?: use|call|invoke|используй(?:те)?|вызови(?:те)?|примени(?:те)?
              | you\h+must\h+(?:use|call|invoke)
              | нужно\h+(?:использовать|вызвать|применить) )\h+
            \#(toolReference)
            (?! [\p{L}\p{N}_/:\-`"] | \.[\p{L}\p{N}_] | \h+(?:as|как|в\h+качестве)\h )
        )
        | "(?:\\.|[^"\\])*" | [`]+[^`]*[`]+ | <[^>]*> | “[^”]*” | «[^»]*»
        """#)

    // Цитаты, inline-код и угловые заполнители не являются границами фразы.
    private static let archiveSeparators = try! NSRegularExpression(pattern: #"""
        (?ix)
        "(?:\\.|[^"\\])*" | [`]+[^`]*[`]+ | <[^<>]*>
        | (?<separator>[.;!?]\h+|,\h+(?=(?:and|but|then|и|но|затем)\h+))
        """#)
    private static let archiveProhibition = try! NSRegularExpression(pattern: #"""
        (?ix)
        ^\h*(?:(?:[-*+]|\d+[.)])\h+)?(?:(?:and|but|then|и|но|затем)\h+)?
        (?:(?:you\h+)?(?:never|(?:must|should|do)\h+not|don['’]t)|(?:никогда\h+)?не)\h+
        (?:use|call|invoke|используй(?:те)?|вызови(?:те)?|вызывай(?:те)?|примени(?:те)?)\h+
        \#(toolReference)
        (?![\p{L}\p{N}_/:`"-]|\.[\p{L}\p{N}_])
        """#)
    private static let inactiveNote = #"\[inactive this turn: [a-z0-9_]+ is unavailable\]"#

    /// - Input: копия текста владельца и имена контракта.
    /// - Output: правила с локальными пометками, без изменения сохранённого текста.
    /// - What: проекция только явных требований; архивный фильтр к владельцу не применяется.
    /// - Dependencies: scoped(_:allowed:archiveTools:).
    static func scoped(_ text: String, allowed names: [String]) -> String {
        scoped(text, allowed: names, archiveTools: nil)
    }

    /// - Input: копия текста, имена контракта, для архива — доступные штатные инструменты.
    ///   В секциях контекста без конфликтов можно опустить вводное ограничение.
    /// - Output: все строки текста с ограничением области и локальными пометками.
    /// - What: маркирует явные требования отсутствующих известных тулов,
    ///   не меняя правила в профиле, запреты, условия, JSON и Markdown-примеры.
    /// - Dependencies: WebEmulatedTool, annotate, fenceRun, restrictArchive.
    static func scoped(_ text: String, allowed names: [String],
                       archiveTools: [WebEmulatedTool]?, onlyIfChanged: Bool = false) -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        let allowed = Set(names)
        var fence: (marker: Character, width: Int)?
        let lines = text.components(separatedBy: "\n").map { line -> String in
            let start = line.drop(while: { $0 == " " || $0 == "\t" })
            if let open = fence {
                if let run = fenceRun(start), run.marker == open.marker, run.width >= open.width,
                   start.dropFirst(run.width).allSatisfy(\.isWhitespace) {
                    fence = nil
                }
                return line
            }
            if let run = fenceRun(start),
               run.marker == "~" || !start.dropFirst(run.width).contains(run.marker) {
                fence = run
                return line
            }
            let annotated = annotate(line, allowed: allowed)
            guard let archiveTools else { return annotated }
            return restrictArchive(annotated, tools: archiveTools)
        }
        let projected = lines.joined(separator: "\n")
        if onlyIfChanged && projected == text { return text }
        return scope + "\n\n" + projected
    }

    /// - Input: строка вне Markdown-блока, разрешённые имена.
    /// - Output: строка с пометками вместо несовместимых повелительных оборотов.
    /// - What: меняет только оборот «вызови инструмент», а не сопутствующие
    ///   запреты, цель и последующие команды этой же строки.
    /// - Dependencies: directive, WebEmulatedTool.
    private static func annotate(_ line: String, allowed: Set<String>) -> String {
        if line.drop(while: { $0 == " " || $0 == "\t" }).first == ">" { return line }
        let matches = directive.matches(in: line, range: NSRange(line.startIndex..., in: line))
        let result = NSMutableString(string: line)
        for match in matches.reversed() {
            let action = match.range(withName: "action")
            guard let toolRange = Range(match.range(withName: "tool"), in: line) else { continue }
            let name = line[toolRange].lowercased()
            guard !allowed.contains(name),
                  WebEmulatedTool(rawValue: name) != nil || name.hasPrefix("mcp__") else { continue }
            result.replaceCharacters(in: action, with: "[inactive this turn: \(name) is unavailable]")
        }
        return result as String
    }

    /// - Input: архивная строка после точных пометок и её доступные инструменты.
    /// - Output: разделители и безопасные фразы сохраняются; сомнительные отмечены отдельно.
    /// - What: не ослабляет прежний архивный фильтр ссылок на отсутствующие инструменты.
    ///   Только для архива: свободный текст владельца не проходит через этот детектор.
    /// - Dependencies: archiveSeparators, restrictArchiveClause.
    private static func restrictArchive(_ line: String, tools: [WebEmulatedTool]) -> String {
        let end = NSRange(line.startIndex..., in: line).length
        let view = line as NSString
        let separators = archiveSeparators.matches(in: line, range: NSRange(location: 0, length: end))
        var start = 0
        var result = ""
        for separator in separators.map({ $0.range(withName: "separator") }) where separator.location != NSNotFound {
            result += restrictArchiveClause(view.substring(with: NSRange(location: start,
                                  length: separator.location - start)), tools: tools)
            result += view.substring(with: separator)
            start = NSMaxRange(separator)
        }
        return result + restrictArchiveClause(view.substring(from: start), tools: tools)
    }

    /// - Input: одна архивная фраза и доступные инструменты.
    /// - Output: оригинальная фраза либо явно неисполняемая справка с причиной.
    /// - What: проверяет широким детектором лишь часть вне точного запрета,
    ///   пометки недоступности и самостоятельного JSON-примера. Не угадывает
    ///   модальность или исполнение сложного условия.
    /// - Dependencies: HarnessDecisionLogic.missingTools, JSONSerialization, archiveProhibition.
    private static func restrictArchiveClause(_ clause: String, tools: [WebEmulatedTool]) -> String {
        let inspection = clause.replacingOccurrences(of: inactiveNote, with: "", options: .regularExpression)
        var payload = inspection.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prefix = payload.range(of: #"^schema\b\s*:?\s*"#, options: [.regularExpression, .caseInsensitive]) {
            payload.removeSubrange(prefix)
        }
        if payload.hasPrefix("{"),
           (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) != nil { return clause }

        let prohibition = archiveProhibition.firstMatch(in: inspection,
                                                       range: NSRange(inspection.startIndex..., in: inspection))
        let candidate = prohibition.map { (inspection as NSString).substring(from: NSMaxRange($0.range)) }
            ?? inspection
        let missing = HarnessDecisionLogic.missingTools(requiredBy: [candidate], tools: tools)
        guard !missing.isEmpty else { return clause }
        let names = missing.map(\.rawValue).joined(separator: ", ")
        return "[non-executable archive reference; unavailable: \(names) | \(String(reflecting: clause))]"
    }

    /// - Input: начало строки после горизонтального отступа.
    /// - Output: символ и длина Markdown-ограды либо nil.
    /// - What: не позволяет тексту примера внутри открытого блока стать правилом.
    /// - Dependencies: нет.
    private static func fenceRun(_ text: Substring) -> (marker: Character, width: Int)? {
        guard let marker = text.first, marker == "`" || marker == "~" else { return nil }
        let width = text.prefix(while: { $0 == marker }).count
        return width >= 3 ? (marker, width) : nil
    }
}
