import AppKit
import ApplicationServices

import MyCoderCore
import MyCoderStorage
/// Чистая часть `AppAccessibilityBridge.match`: выбор AX-элемента по
/// параметрам действия над уже собранными `Entry`.
///
/// Зачем отдельно: живой AX-walk требует окна приложения и доверенного
/// процесса — в тестах раннера ни того, ни другого нет, а правила выбора
/// элемента (index → identifier → title, с fallback на подстроку и без
/// учёта регистра) надо проверять полностью. Модуль ничего не спрашивает у
/// системы: только сравнивает данные.
///
/// Вход: params действия (index/identifier/title/role) и дерево Entry.
/// Выход: найденный Entry или nil.
/// Зависимости: AppKit/ApplicationServices только ради типа `AXUIElement`
/// внутри `Entry` — AX-вызовов тут нет.
package enum AppAccessibilityMatcher {
    /// Одна строка дерева доступности. Повторяет форму
    /// `AppAccessibilityBridge.Entry`, чтобы мост переносил данные один в один.
    package struct Entry {
        /// Экранный кадр элемента в AX-координатах (начало — левый верхний
        /// угол): по нему REST-клиент ставит настоящий курсор внутрь
        /// приложения (`ui.mouseMove`/`ui.mouseClick`).
        package struct Frame: Equatable {
            package let x: Double
            package let y: Double
            package let width: Double
            package let height: Double

            package init(x: Double, y: Double, width: Double, height: Double) {
                self.x = x
                self.y = y
                self.width = width
                self.height = height
            }
        }

        package let element: AXUIElement
        package let path: String
        package let index: Int
        package let role: String
        package let title: String
        package let description: String
        package let identifier: String
        package let value: String
        package let enabled: Bool
        package let children: Int
        package let frame: Frame?

        /// - Input: все поля строки дерева; `frame` необязателен (nil —
        ///   кадра у элемента нет или AX его не отдал).
        /// - Output: строка дерева.
        /// - What: сохраняет поля как есть; явный init вместо memberwise,
        ///   чтобы параметр `frame` был доступен всем вызывающим.
        /// - Dependencies: нет.
        package init(
            element: AXUIElement, path: String, index: Int, role: String,
            title: String, description: String, identifier: String,
            value: String, enabled: Bool, children: Int, frame: Frame? = nil
        ) {
            self.element = element
            self.path = path
            self.index = index
            self.role = role
            self.title = title
            self.description = description
            self.identifier = identifier
            self.value = value
            self.enabled = enabled
            self.children = children
            self.frame = frame
        }
    }

    /// Выбор целевого элемента без обращения к Accessibility API.
    ///
    /// Порядок совпадает с прежним контрактом моста:
    /// 1. `index` (Int или строка) — прямая позиция в дереве;
    /// 2. `identifier` — точное совпадение с учётом role, затем подстрока;
    /// 3. `title` — точное совпадение с title/description, затем без учёта
    ///    регистра (fallback).
    ///
    /// Ключ `path` сюда не входит: его разрешает мост через AX-walk по окну.
    /// - Input: `params` — [String: Any], `entries` — [Entry]
    /// - Output: подходящая Entry или nil
    /// - What: Выбор целевого элемента без обращения к Accessibility API.
    /// - Dependencies: `Entry`
    package static func match(params: [String: Any], entries: [Entry]) -> Entry? {
        if let index = params["index"] as? Int, entries.indices.contains(index) {
            return entries[index]
        }
        if let index = (params["index"] as? String).flatMap(Int.init),
           entries.indices.contains(index) {
            return entries[index]
        }
        let identifier = (params["identifier"] as? String) ?? ""
        let title = (params["title"] as? String) ?? ""
        let role = params["role"] as? String

        /// - Input: `entry` — элемент дерева.
        /// - Output: true, если роль элемента совпадает с искомой (или роль не задана).
        /// - What: фильтр по роли для обхода accessibility-дерева.
        /// - Dependencies: `Entry`.
        func roleMatches(_ entry: Entry) -> Bool {
            guard let role, !role.isEmpty else { return true }
            return entry.role == role
        }
        if !identifier.isEmpty {
            if let hit = entries.first(where: { roleMatches($0) && $0.identifier == identifier }) {
                return hit
            }
            if let hit = entries.first(where: { roleMatches($0) && $0.identifier.contains(identifier) }) {
                return hit
            }
        }
        if !title.isEmpty {
            if let hit = entries.first(where: { roleMatches($0) && ($0.title == title || $0.description == title) }) {
                return hit
            }
            if let hit = entries.first(where: {
                roleMatches($0) && ($0.title.localizedCaseInsensitiveContains(title)
                                    || $0.description.localizedCaseInsensitiveContains(title))
            }) {
                return hit
            }
        }
        return nil
    }
}