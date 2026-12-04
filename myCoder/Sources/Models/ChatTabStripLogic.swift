import Foundation

/// Одна вкладка чата в строке заголовка окна.
///
/// Хранит минимум, нужный чтобы открыть чат даже из другого проекта:
/// id, последний известный заголовок и папку проекта (по ней находится
/// workspace, его логотип и буква).
struct ChatTab: Codable, Equatable, Identifiable {
    let id: String
    var title: String
    var directory: String
}

/// Чистая логика вкладок чатов: открытие, закрытие, выбор соседа, подписи.
enum ChatTabStripLogic {
    static let defaultsKey = "com.mycoder.openChatTabs"

    /// - Input: текущие вкладки и открываемый чат.
    /// - Output: вкладки, где чат есть ровно один раз.
    /// - What: новый чат добавляется в конец; уже открытый остаётся на месте,
    ///   но получает свежие заголовок и папку (чат переименовали).
    /// - Dependencies: нет.
    static func open(_ tabs: [ChatTab], _ tab: ChatTab) -> [ChatTab] {
        var result = tabs
        if let index = result.firstIndex(where: { $0.id == tab.id }) {
            result[index] = tab
        } else {
            result.append(tab)
        }
        return result
    }

    /// - Input: вкладки, закрываемый id и id выбранного чата.
    /// - Output: вкладки без закрытой и id чата, который надо выбрать
    ///   (`nil` — выбор не меняется или вкладок больше нет).
    /// - What: при закрытии ВЫБРАННОЙ вкладки выбирается правая соседка,
    ///   а если её нет — левая; закрытие невыбранной выбор не трогает.
    /// - Dependencies: нет.
    static func close(_ tabs: [ChatTab], id: String,
                      selectedID: String?) -> (tabs: [ChatTab], nextSelectedID: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return (tabs, nil) }
        var result = tabs
        result.remove(at: index)
        guard id == selectedID, !result.isEmpty else { return (result, nil) }
        return (result, result[min(index, result.count - 1)].id)
    }

    /// - Input: вкладки и id вкладки, справа от которой закрываем.
    /// - Output: вкладки без всех, что стоят правее.
    /// - What: сама вкладка и всё левее остаются на месте; если id нет —
    ///   список не меняется (чужой правый клик ничего не ломает).
    /// - Dependencies: нет (чистая функция).
    static func closeTabsToTheRight(_ tabs: [ChatTab], id: String) -> [ChatTab] {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return tabs }
        return Array(tabs.prefix(through: index))
    }

    /// - Input: вкладки и id вкладки, которую оставляем.
    /// - Output: ровно одна вкладка — указанная (или пусто, если её нет).
    /// - What: «закрыть остальные» в контекстном меню.
    /// - Dependencies: нет (чистая функция).
    static func closeAllExcept(_ tabs: [ChatTab], id: String) -> [ChatTab] {
        tabs.filter { $0.id == id }
    }

    /// - Input: вкладка и живой заголовок чата (если чат загружен).
    /// - Output: текст вкладки.
    /// - What: живой заголовок важнее сохранённого; пустой → «New chat».
    /// - Dependencies: нет.
    static func displayTitle(_ tab: ChatTab, liveTitle: String?) -> String {
        let title = (liveTitle ?? tab.title).trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "New chat" : title
    }

    /// - Input: папка чата и проекты.
    /// - Output: проект чата или nil (чат без проекта).
    /// - Dependencies: `ChatSession.normalizedPath`.
    static func project(forDirectory directory: String, in workspaces: [Workspace]) -> Workspace? {
        guard directory != ChatSession.standaloneProjectKey, !directory.isEmpty else { return nil }
        let normalized = ChatSession.normalizedPath(directory)
        return workspaces.first { ChatSession.normalizedPath($0.path) == normalized }
    }

    /// Убирает вкладки чатов, которых больше нет.
    ///
    /// - Input: `tabs` — вкладки; `isLive` — чат загружен в память;
    ///   `existsInStore` — есть ли чат в БД (nil — БД не ответила).
    /// - Output: вкладки в прежнем порядке без точно удалённых чатов.
    /// - What: вкладка уходит, только если чат не загружен И БД уверенно
    ///   ответила «нет»; при ошибке БД вкладка остаётся (не терять живые).
    /// - Dependencies: нет (чистая функция).
    static func pruningDeleted(_ tabs: [ChatTab],
                               isLive: (String) -> Bool,
                               existsInStore: (String) -> Bool?) -> [ChatTab] {
        tabs.filter { isLive($0.id) || existsInStore($0.id) != false }
    }

    /// Сериализует вкладки чатов в JSON.
    ///
    /// - Input: `tabs` — список вкладок.
    /// - Output: `Data` или nil при ошибке кодирования.
    /// - What: использует `JSONEncoder`; ошибка гасится через `try?`.
    /// - Dependencies: `ChatTab`.
    static func encode(_ tabs: [ChatTab]) -> Data? { try? JSONEncoder().encode(tabs) }

    /// Повреждённые или отсутствующие данные дают пустую полосу, а не падение.
    static func decode(_ data: Data?) -> [ChatTab] {
        guard let data, let tabs = try? JSONDecoder().decode([ChatTab].self, from: data) else { return [] }
        var seen = Set<String>()
        return tabs.filter { seen.insert($0.id).inserted }
    }
}
