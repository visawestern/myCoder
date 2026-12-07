import AppKit
import ApplicationServices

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
enum AppAccessibilityMatcher {
    /// Одна строка дерева доступности. Повторяет форму
    /// `AppAccessibilityBridge.Entry`, чтобы мост переносил данные один в один.
    struct Entry {
        /// Экранный кадр элемента в AX-координатах (начало — левый верхний
        /// угол): по нему REST-клиент ставит настоящий курсор внутрь
        /// приложения (`ui.mouseMove`/`ui.mouseClick`).
        struct Frame: Equatable {
            let x: Double
            let y: Double
            let width: Double
            let height: Double
        }

        let element: AXUIElement
        let path: String
        let index: Int
        let role: String
        let title: String
        let description: String
        let identifier: String
        let value: String
        let enabled: Bool
        let children: Int
        let frame: Frame?

        /// - Input: все поля строки дерева; `frame` необязателен (nil —
        ///   кадра у элемента нет или AX его не отдал).
        /// - Output: строка дерева.
        /// - What: сохраняет поля как есть; явный init вместо memberwise,
        ///   чтобы параметр `frame` был доступен всем вызывающим.
        /// - Dependencies: нет.
        init(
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
    static func match(params: [String: Any], entries: [Entry]) -> Entry? {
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