import Foundation

/// Одна строка снапшота архива: фрагмент промпта Claude Code таким, каким он
/// вышел в релизе, с полями служебного комментария исходного файла.
package struct PromptFragment: Codable, Equatable, Sendable, Identifiable {
    /// Имя файла без `.md` — стабильный ключ: `system-prompt-doing-tasks-security`.
    package let id: String
    package let file: String
    /// Группа по префиксу имени: `system-prompt`, `skill`, `tool-description`…
    package let category: String
    /// Имя без префикса категории: `doing-tasks-security`.
    package let topic: String
    package let name: String
    package let description: String
    package let ccVersion: String
    /// Дополнительные поля служебного комментария (`agentType`, `whenToUse`…).
    package let meta: [String: String]
    package let sha256: String
    package let body: String

    /// - Input: нет.
    /// - Output: размер текста фрагмента в байтах UTF-8.
    /// - Dependencies: нет.
    package init(id: String, file: String, category: String, topic: String,
                 name: String, description: String, ccVersion: String,
                 meta: [String: String], sha256: String, body: String) {
        self.id = id
        self.file = file
        self.category = category
        self.topic = topic
        self.name = name
        self.description = description
        self.ccVersion = ccVersion
        self.meta = meta
        self.sha256 = sha256
        self.body = body
    }

    package var bytes: Int { body.utf8.count }

    /// - Input: нет.
    /// - Output: true, когда в тексте остались переменные `${…}`.
    /// - What: шаблон нельзя вставить в промпт как есть — модель увидела бы
    ///   пустые переменные вместо текста.
    /// - Dependencies: нет.
    package var isTemplate: Bool { body.contains("${") }

    package enum CodingKeys: String, CodingKey {
        case id, file, category, topic, name, description
        case ccVersion = "cc_version"
        case meta, sha256, body
    }
}
