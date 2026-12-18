import Foundation

/// Компактный ярлык селектора маршрутизации в композере.
///
/// Зачем: ярлык «Единая: <полный gguf-id>» показывал то же имя модели, что и
/// соседний селектор модели, а с `.fixedSize()` пара длинных строк раздувала
/// окно шире экрана (живой прогон 2026-11-21). Логика чистая: имя модели
/// обрезается посередине, полное значение остаётся в `help`/поповере.
///
/// Вход: режим маршрутизации, id модели и число настроенных ролей.
/// Выход: строка ярлыка.
/// Зависимости: только Foundation.
package enum ModelRoutingLabelLogic {
    /// Максимальная длина имени модели в ярлыке.
    package static let maxModelLabelLength = 20
    /// Префикс одиночного режима (контракт `modelRoutingShortLabel`).
    package static let singlePrefix = "Единая: "
    /// Префикс посолевого режима с номером по номеру ролей.
    package static let perRolePrefix = "Маршруты: "

    /// «Единая: <модель, обрезанная посередине>».
    ///
    /// Пустое/пробельное имя — прочерк, как и в прежнем контракте.
    /// - Input: `model` — String
    /// - Output: String
    /// - What: «Единая: <модель, обрезанная посередине>».
    /// - Dependencies: нет
    package static func single(model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return singlePrefix + "—" }
        return singlePrefix + truncated(trimmed, limit: maxModelLabelLength)
    }

    /// «Маршруты: N».
    /// - Input: `count` — Int
    /// - Output: String
    /// - What: «Маршруты: N».
    /// - Dependencies: нет
    package static func perRole(count: Int) -> String {
        perRolePrefix + "\(count)"
    }

    /// «Маршруты: готово/всего» (S12).
    ///
    /// Вход: число ролей цепочки с моделью и длина цепочки.
    /// Выход: «Маршруты: 6/6»; при пустой цепочке — как `perRole(count:)`.
    /// Что: ярлык считает роли цепочки, получившие модель (свою или основную).
    /// Зависимости: нет.
    package static func perRole(ready: Int, total: Int) -> String {
        guard total > 0 else { return perRole(count: ready) }
        return perRolePrefix + "\(ready)/\(total)"
    }

    /// Обрезка строки посередине с многоточием; не удлиняет исходную строку.
    ///
    /// Вход: строка и предел длины.
    /// Выход: строка не длиннее предела, либо исходная если она короче.
    /// Зависимости: только Foundation.
    /// - Input: `text` — String, `limit` — Int
    /// - Output: String
    /// - What: Обрезка строки посередине с многоточием; не удлиняет исходную строку.
    /// - Dependencies: нет
    package static func truncated(_ text: String, limit: Int = maxModelLabelLength) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit >= 1, trimmed.count > limit else { return trimmed }
        return "\(trimmed.prefix(limit - 1))…"
    }
}