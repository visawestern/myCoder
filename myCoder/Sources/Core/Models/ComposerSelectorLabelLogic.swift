import Foundation

/// Метки селектов в тулбаре композера.
///
/// Провайдер и модель показываются целиком до 20 символов.
/// Более длинные имена режутся посередине: начало и конец gguf-id
/// остаются читаемыми, а селекты не растягивают одну строку тулбара.
public enum ComposerSelectorLabelLogic {
    /// Лимит для провайдера/варианта/маршрутизации.
    public static let maxLength = 20
    /// Лимит для модели совпадает с остальными селектами композера.
    public static let modelMaxLength = 20

    /// - Input: имя провайдера/варианта/режима.
    /// - Output: метка не длиннее 20 символов.
    /// - What: короткие строки возвращает как есть.
    /// - Dependencies: нет.
    public static func truncate(_ raw: String) -> String {
        truncate(raw, limit: maxLength)
    }

    /// - Input: имя модели.
    /// - Output: метка не длиннее 20 символов.
    /// - What: короткие строки возвращает как есть.
    /// - Dependencies: нет.
    public static func truncateModel(_ raw: String) -> String {
        truncate(raw, limit: modelMaxLength)
    }

    /// - Input: строка и предел в символах (grapheme clusters).
    /// - Output: усечённая строка с эллипсисом посередине ровно `limit` символов.
    /// - What: общая часть для провайдера и модели.
    /// - Dependencies: нет.
    private static func truncate(_ raw: String, limit: Int) -> String {
        let chars = Array(raw)
        guard chars.count > limit else { return raw }
        let head = (limit - 1) / 2
        let tail = limit - 1 - head
        return String(chars.prefix(head)) + "…" + String(chars.suffix(tail))
    }
}
