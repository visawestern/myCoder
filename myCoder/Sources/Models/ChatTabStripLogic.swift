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

/// Уникализация имени нового чата (owner directive 2026-12-03): если чат с
/// таким именем уже есть, новому присваивается номер ПЕРЕД именем, поэтому
/// в списке не возникает двух неразличимых «New chat».
enum ChatSessionNameLogic {

    /// Имя для нового чата при уже существующем `base`.
    ///
    /// - Parameters:
    ///   - base: желаемое имя («New chat»).
    ///   - existing: имена уже существующих чатов.
    /// - Returns: `base`, если свободно, иначе `"2. base"`, `"3. base"`… с
    ///   первым свободным номером.
    static func uniqueTitle(_ base: String, among existing: [String]) -> String {
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedBase.isEmpty ? "New chat" : trimmedBase
        let taken = Set(existing)
        if !taken.contains(name) { return name }
        var number = 2
        while taken.contains("\(number). \(name)") { number += 1 }
        return "\(number). \(name)"
    }
}

extension ChatTabStripLogic {
    /// Закрыть все вкладки кроме указанной (owner directive 2026-12-03:
    /// набор действий как у вкладок браузера).
    static func closeAllExcept(_ tabs: [ChatTab], keepID: String) -> [ChatTab] {
        tabs.filter { $0.id == keepID }
    }

    /// Закрыть вкладки СПРАВА от указанной — как в контекстном меню вкладок
    /// браузера (owner directive 2026-12-04).
    ///
    /// - Input: `tabs` — вкладки в порядке открытия; `id` — вкладка меню.
    /// - Output: вкладки до указанной включительно; неизвестный id не меняет
    ///   набор (лучше ничего не сделать, чем закрыть лишнее).
    /// - What: сам чат вкладки не закрывается — закрываются только следующие
    ///   за ней. Без ключа выбора: закрытие невыбранной вкладки не трогает
    ///   выбор, а выбранная слева остаётся валидной.
    /// - Dependencies: нет (чистая функция).
    static func closeTabsToTheRight(_ tabs: [ChatTab], id: String) -> [ChatTab] {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return tabs }
        return Array(tabs.prefix(index + 1))
    }

    /// Есть ли в открытых вкладках дубликат этого чата. Защита от дубликатов:
    /// повторное открытие уже открытого чата не добавляет вторую вкладку.
    static func contains(_ tabs: [ChatTab], id: String) -> Bool {
        tabs.contains { $0.id == id }
    }
}
