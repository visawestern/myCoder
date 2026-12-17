import Foundation

/// Одна строка разобранной карточки одобрения.
package struct ApprovalMessageRow: Equatable, Sendable {
    package let label: String
    package let value: String
    /// Строка из блока Parameters (рисуется моноширинной таблицей).
    package let isParameter: Bool

    package init(label: String, value: String, isParameter: Bool) {
        self.label = label
        self.value = value
        self.isParameter = isParameter
    }
}

/// Разобранное содержимое карточки одобрения: инструмент, пояснения и
/// параметры вызова отдельно, чтобы карточка читалась таблицей, а не
/// простынёй текста (владелец 17.12).
package struct ApprovalMessageDetail: Equatable, Sendable {
    package let tool: String?
    package let rows: [ApprovalMessageRow]
    package let parameters: [ApprovalMessageRow]

    package init(tool: String?, rows: [ApprovalMessageRow], parameters: [ApprovalMessageRow]) {
        self.tool = tool
        self.rows = rows
        self.parameters = parameters
    }
}

/// Разбор текста карточки одобрения на строки и параметры.
package enum ApprovalMessageLogic {

    /// - Input: текст вида `Tool: …`, `Action: …`, `Parameters: - k = v`, `Effect: …`.
    /// - Output: инструмент, обычные строки и параметры по отдельности.
    /// - What: `Label: value` становится строкой; `- k = v` после `Parameters:`
    ///   становится параметром; пустые строки пропускаются.
    /// - Dependencies: нет.
    package static func parse(_ message: String) -> ApprovalMessageDetail {
        var tool: String?
        var rows: [ApprovalMessageRow] = []
        var parameters: [ApprovalMessageRow] = []
        var inParameters = false
        for raw in message.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            // Только точный маркер «Parameters:», а не строка команды,
            // начинающаяся с этого слова.
            if line.lowercased() == "parameters:" {
                inParameters = true
                continue
            }
            if inParameters, line.hasPrefix("-") {
                let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
                if let equals = body.firstIndex(of: "=") {
                    parameters.append(ApprovalMessageRow(
                        label: String(body[..<equals]).trimmingCharacters(in: .whitespaces),
                        value: String(body[body.index(after: equals)...]).trimmingCharacters(in: .whitespaces),
                        isParameter: true))
                } else {
                    parameters.append(ApprovalMessageRow(label: "", value: String(body), isParameter: true))
                }
                continue
            }
            if inParameters, !line.contains(":"), !parameters.isEmpty {
                // Продолжение многострочного значения (например, команды):
                // не теряем текст, дописываем к последнему параметру.
                let last = parameters.removeLast()
                parameters.append(ApprovalMessageRow(
                    label: last.label, value: last.value + "\n" + line, isParameter: true))
                continue
            }
            inParameters = false
            if let colon = line.firstIndex(of: ":") {
                let label = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if label.lowercased() == "tool" {
                    tool = value
                    continue
                }
                rows.append(ApprovalMessageRow(label: label, value: value, isParameter: false))
            } else {
                rows.append(ApprovalMessageRow(label: "", value: line, isParameter: false))
            }
        }
        return ApprovalMessageDetail(tool: tool, rows: rows, parameters: parameters)
    }
}
