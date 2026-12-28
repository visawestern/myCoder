import Foundation
import MyCoderCore

/// The compiler keeps its stable section keys for provenance, deduplication
/// and selection. Language applies only to generated text sent on the wire.
enum ContextPromptLabels {
    private static let english: [String: String] = [
        "Системная инструкция": "System instruction",
        "Точечный контекст": "Point context",
        "План запроса": "Request plan",
        "Состояние задачи": "Task state",
        "Память проекта": "Project memory",
        "Фоновые терминалы": "Background terminals",
        "Вопросы внутренней модели": "Internal model questions",
        "Инструкции задачи": "Task instructions",
        "Критерии приёмки": "Acceptance criteria",
        "Диагностика LSP (источник: языковой сервер)": "LSP diagnostics (source: language server)",
        "Чтение файлов": "File reads",
        "Приложенные файлы": "Attached files",
        "История чата": "Chat history",
        "Пробелы": "Gaps",
        "Не вошло": "Omitted",
        "Как читать этот контекст": "How to read this context",
        "Запрос": "Request",
        "Запрос пользователя": "User request",
        ContextSection.impactTitle: "Dependency review",
        ContextSection.codeGraphTitle: "Code graph"
    ]
    private static let keys = Dictionary(uniqueKeysWithValues: english.map { ($1, $0) })

    /// - Input: a compiler key, including any literal file or skill suffix.
    /// - Output: the localized generated heading.
    /// - What: preserve non-generated data without string replacement in the body.
    /// - Dependencies: ContextSection and AppLanguage.
    static func title(_ key: String, language: AppLanguage) -> String {
        guard language != .russian else { return key }
        if let value = english[key] { return value }
        for (prefix, translated) in [("Инструкции проекта (", "Project instructions ("), ("Скилл: ", "Skill: ")]
            where key.hasPrefix(prefix) {
            return translated + key.dropFirst(prefix.count)
        }
        let dependency = " — зависимость"
        if key.hasSuffix(dependency) { return String(key.dropLast(dependency.count)) + " — dependency" }
        return key
    }

    /// - Input: a heading read from a saved request.
    /// - Output: its grouping key, preserving the recorded title for display.
    /// - What: accept both historical Russian and new English prompt layouts.
    /// - Dependencies: title mapping.
    static func key(_ title: String) -> String {
        if title.hasPrefix("Project instructions (") { return "Инструкции проекта" }
        if title.hasPrefix("Skill: ") { return "Скилл:" }
        return keys[title] ?? title
    }

    static let contract = """
    The host read the code blocks below from disk before this turn. Line numbers refer to the actual files. \
    Read only missing lines, omitted material and files changed during this turn. \
    If acceptance criteria are listed, the result must satisfy each one.
    """
}
