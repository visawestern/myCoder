import Foundation

/// Короткая метка для селектов в тулбаре композера.
///
/// Живой прогон 2026-11-21 показал: длинные gguf-id и multi-role routing
/// растягивают селекты так, что модель и часть контролов совсем не видны.
/// Метка режется до 25 символов (эллипсис посередине сохраняет начало и конец
/// идентификатора), а ширина самого селекта ограничивается отдельно — так
/// все селекты остаются видимыми в одной строке тулбара.
enum ComposerSelectorLabelLogic {
    /// Максимум символов в видимой метке селекта. Имя модели/провайдера
    /// показывается целиком до 20 символов; длиннее — усекается.
    static let maxLength = 20

    /// Обрезает метку до `maxLength` символов, сохраняя концы.
    /// Короткие строки (и пустая) возвращаются как есть.
    static func truncate(_ raw: String) -> String {
        let chars = Array(raw)
        guard chars.count > maxLength else { return raw }
        let half = (maxLength - 1) / 2  // 12 при maxLength == 25
        let tail = maxLength - 1 - half // 12
        return String(chars.prefix(half)) + "…" + String(chars.suffix(tail))
    }
}
