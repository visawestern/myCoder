import Foundation

import MyCoderCore
import MyCoderStorage
/// Папка проекта в жёсткой защите удаления (owner 2026-12-13): удаление
/// внутри папки проекта жёстко не блокируется — раньше `rm -rf` по
/// абсолютному пути проекта (`/Users/<имя>/…`) или `cd <проект> && rm -rf *`
/// считались удалением домашней или системной папки. Жёсткий запрет остаётся
/// для критичных удалений вне проекта; опасные удаления внутри проекта
/// по-прежнему идут на красную карточку (`risk(for:)`).
extension DestructiveCommandGuard {

    /// - Input: цель удаления (lowercase, без кавычек), папка проекта,
    ///   домашний каталог; `allowRoot` — считать ли саму папку проекта.
    /// - Output: true, если путь лежит внутри папки проекта.
    /// - What: раскрывает `~`, `$HOME`, `${HOME}`; путь с `..` или
    ///   относительный не считается внутренним; папка проекта должна быть
    ///   не мельче трёх уровней и не совпадать с домашним каталогом.
    /// - Dependencies: `usableProjectRoot`, `expandingHome`.
    package static func isWithinProject(_ target: String,
                                projectRoot: String,
                                home: String = NSHomeDirectory(),
                                allowRoot: Bool = false) -> Bool {
        guard let root = usableProjectRoot(projectRoot, home: home),
              !target.contains("..") else { return false }
        var path = expandingHome(target, home: home)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard path.hasPrefix("/") else { return false }
        if allowRoot, path == root { return true }
        return path.hasPrefix(root + "/") && path.count > root.count + 1
    }

    /// - Input: папка проекта и домашний каталог.
    /// - Output: нормализованная папка проекта (lowercase) или nil.
    /// - What: пустая, относительная, слишком мелкая (`/`, `/Users`,
    ///   `/Users/<имя>`) или равная домашнему каталогу папка не даёт
    ///   исключения, иначе под «проект» попала бы вся машина.
    /// - Dependencies: Foundation.
    package static func usableProjectRoot(_ projectRoot: String, home: String) -> String? {
        guard !projectRoot.isEmpty else { return nil }
        var root = (projectRoot as NSString).standardizingPath.lowercased()
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        let homeRoot = (home as NSString).standardizingPath.lowercased()
        guard root.hasPrefix("/"),
              root.split(separator: "/").count >= 3,
              root != homeRoot else { return nil }
        return root
    }

    /// - Input: путь (lowercase) и домашний каталог.
    /// - Output: путь с раскрытыми `~`, `~/`, `$HOME`, `${HOME}`.
    /// - What: `~user` не раскрывается и остаётся «не внутри проекта».
    /// - Dependencies: Foundation.
    package static func expandingHome(_ value: String, home: String) -> String {
        let homeRoot = (home as NSString).standardizingPath.lowercased()
        if value == "~" { return homeRoot }
        if value.hasPrefix("~/") { return homeRoot + value.dropFirst(1) }
        for prefix in ["${home}", "$home"] where value.hasPrefix(prefix) {
            let rest = value.dropFirst(prefix.count)
            if rest.isEmpty || rest.hasPrefix("/") { return homeRoot + rest }
        }
        return value
    }
}
