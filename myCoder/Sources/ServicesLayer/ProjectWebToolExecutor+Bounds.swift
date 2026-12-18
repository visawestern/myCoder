import Foundation

import MyCoderCore
import MyCoderStorage

extension ProjectWebToolExecutor {

    /// - Input: контент, имя навыка, лимит символов.
    /// - Output: текст не длиннее лимита с пометкой об обрезке.
    /// - What: режет по prefix и объясняет причину.
    /// - Dependencies: нет.
    package static func boundedSkillText(_ content: String, name: String, charCap: Int = 12000) -> String {
        guard content.count > charCap else { return content }
        return String(content.prefix(charCap))
            + "\n\n[truncated: skill '\(name)' exceeds \(charCap) chars, first \(charCap) shown]"
    }

    /// - Input: текст страницы и лимит или nil.
    /// - Output: текст не длиннее лимита (по умолчанию 8000) с пометкой.
    /// - What: режет по prefix и подсказывает повторить с большим limit.
    /// - Dependencies: нет.
    package static func truncateFetch(_ text: String, limit: Int?) -> String {
        let cap = max(0, limit ?? 8000)
        guard text.count > cap else { return text }
        return String(text.prefix(cap))
            + "\n\n[truncated: page exceeds \(cap) chars, first \(cap) shown. Re-fetch with a larger limit to read more.]"
    }
}
