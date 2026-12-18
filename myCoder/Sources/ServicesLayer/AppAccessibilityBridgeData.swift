import Foundation

import MyCoderCore
import MyCoderStorage
/// Чистые data-функции моста доступности (`AppAccessibilityBridge`).
///
/// Зачем отдельно: сборка словарей ответов и разбор `path` не требуют живого
/// AX-дерева, но внутри моста перемешаны с AX-вызовами и потому недостижимы
/// для юнит-тестов. Здесь они изолированы по тому же принципу, что уже
/// применён в `AppAccessibilityMatcher`: мост наполняет Entry через AX, а
/// преобразование данных живёт здесь и покрывается без прав доступа.
///
/// Вход: уже собранные `AppAccessibilityMatcher.Entry` и имена/пути.
/// Выход: словари для REST-ответов и массив индексов path.
/// Зависимости: только `AppAccessibilityMatcher.Entry` (тип данных).
package enum AppAccessibilityBridgeData {

    /// Ответ при отсутствии AX-разрешения: честный отказ с подсказкой.
    /// - Input: нет
    /// - Output: [String: Any]
    /// - What: Ответ при отсутствии AX-разрешения: честный отказ с подсказкой.
    /// - Dependencies: `Accessibility`, `System`, `Settings`, `Privacy`, `Security`
    package static func treeUntrustedPayload() -> [String: Any] {
        [
            "trusted": false,
            "error": "Accessibility permission is not granted to myCoder",
            "hint": "System Settings → Privacy & Security → Accessibility → enable myCoder",
            "nodes": []
        ]
    }

    /// Ответ при отсутствии ключевого окна.
    /// - Input: нет
    /// - Output: [String: Any]
    /// - What: Ответ при отсутствии ключевого окна.
    /// - Dependencies: `No`
    package static func treeNoWindowPayload() -> [String: Any] {
        ["trusted": true, "error": "No key window", "nodes": []]
    }

    /// Успешный ответ дерева: строки узлов со всеми полями. `value`
    /// добавляется только когда не пустой (пустой не несёт информации).
    /// - Input: `appName` — String, `windowTitle` — String, `entries` — [AppAccessibilityMatcher.Entry]
    /// - Output: [String: Any]
    /// - What: Успешный ответ дерева: строки узлов со всеми полями. `value` добавляется только когда не пустой (пустой не несёт информации).
    /// - Dependencies: `AppAccessibilityMatcher`, `Entry`
    package static func treePayload(appName: String, windowTitle: String,
                            entries: [AppAccessibilityMatcher.Entry]) -> [String: Any] {
        [
            "trusted": true,
            "app": appName,
            "window": windowTitle,
            "count": entries.count,
            "nodes": entries.map { entry in
                var row: [String: Any] = [
                    "path": entry.path,
                    "index": entry.index,
                    "role": entry.role,
                    "title": entry.title,
                    "description": entry.description,
                    "identifier": entry.identifier,
                    "enabled": entry.enabled,
                    "children": entry.children
                ]
                if !entry.value.isEmpty { row["value"] = entry.value }
                if let frame = entry.frame {
                    row["frame"] = [
                        "x": frame.x, "y": frame.y,
                        "width": frame.width, "height": frame.height
                    ]
                }
                return row
            }
        ]
    }

    /// Ответ успешного нажатия.
    /// - Input: `target` — AppAccessibilityMatcher.Entry
    /// - Output: [String: Any]
    /// - What: Ответ успешного нажатия.
    /// - Dependencies: `AppAccessibilityMatcher`, `Entry`
    package static func clickPayload(_ target: AppAccessibilityMatcher.Entry) -> [String: Any] {
        [
            "status": "pressed",
            "path": target.path,
            "role": target.role,
            "title": target.title,
            "identifier": target.identifier
        ]
    }

    /// Ответ успешной установки значения.
    /// - Input: `target` — AppAccessibilityMatcher.Entry, `value` — String
    /// - Output: [String: Any]
    /// - What: Ответ успешной установки значения.
    /// - Dependencies: `AppAccessibilityMatcher`, `Entry`
    package static func setValuePayload(_ target: AppAccessibilityMatcher.Entry,
                                value: String) -> [String: Any] {
        [
            "status": "set",
            "path": target.path,
            "role": target.role,
            "title": target.title,
            "value": value
        ]
    }

    /// Ответ `ui.menu`: пункты открытых меню с индексом среди пунктов, а не
    /// среди всех узлов AX-приложения (по нему `ui.menuClick` выбирает пункт).
    /// - Input: `items` — отфильтрованные пункты `AXMenuItem`.
    /// - Output: словарь `count` + `items` (index/title/identifier/frame).
    /// - What: превращает Entry в REST-строки без AX-вызовов.
    /// - Dependencies: `AppAccessibilityMatcher.Entry`.
    package static func menuPayload(items: [AppAccessibilityMatcher.Entry]) -> [String: Any] {
        [
            "count": items.count,
            "items": items.enumerated().map { offset, entry in
                var row: [String: Any] = [
                    "index": offset,
                    "role": entry.role,
                    "title": entry.title,
                    "identifier": entry.identifier,
                    "enabled": entry.enabled
                ]
                if let frame = entry.frame {
                    row["frame"] = [
                        "x": frame.x, "y": frame.y,
                        "width": frame.width, "height": frame.height
                    ]
                }
                return row
            }
        ]
    }

    /// Разбор `path` вида `0.1.2` в индексы. Первый индекс обязан быть 0
    /// (корень дерева). Не-int компоненты отбрасываются (как и в мосте).
    /// - Input: `path` — String
    /// - Output: [Int]?
    /// - What: Разбор `path` вида `0.1.2` в индексы. Первый индекс обязан быть 0 (корень дерева). Не-int компоненты отбрасываются (как и в мосте).
    /// - Dependencies: нет
    package static func pathComponents(_ path: String) -> [Int]? {
        let components = path.split(separator: ".").compactMap { Int($0) }
        guard !components.isEmpty, components[0] == 0,
              components.allSatisfy({ $0 >= 0 }) else { return nil }
        return components
    }
}
