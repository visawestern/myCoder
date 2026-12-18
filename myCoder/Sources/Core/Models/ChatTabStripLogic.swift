import Foundation

/// Одна вкладка чата в строке заголовка окна.
///
/// Хранит минимум, нужный чтобы открыть чат даже из другого проекта:
/// id, последний известный заголовок и папку проекта (по ней находится
/// workspace, его логотип и буква).
package struct ChatTab: Codable, Equatable, Identifiable {
    package let id: String
    package var title: String
    package var directory: String
    /// Закреплённая вкладка: держится в начале полосы (после последней
    /// закреплённой) и не закрывается массовыми командами «закрыть остальные /
    /// слева / справа / все». Явное «Закрыть вкладку» работает и на ней.
    package var isPinned: Bool = false

    package enum CodingKeys: String, CodingKey {
        case id, title, directory, isPinned
    }

    package init(id: String, title: String, directory: String, isPinned: Bool = false) {
        self.id = id
        self.title = title
        self.directory = directory
        self.isPinned = isPinned
    }

    /// Старые сохранённые вкладки без `isPinned` читаются как незакреплённые.
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        directory = try container.decode(String.self, forKey: .directory)
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    }
}

/// Чистая логика вкладок чатов: открытие, закрытие, выбор соседа, подписи.
package enum ChatTabStripLogic {
    package static let defaultsKey = "com.mycoder.openChatTabs"

    /// Число закреплённых вкладок в НАЧАЛЕ списка.
    ///
    /// Инвариант списка: все закреплённые идут подряд с начала полосы.
    /// Поддерживается операциями `open` / `togglePin` / `inserting`.
    /// - Input: `tabs` — [ChatTab]
    /// - Output: Int
    /// - What: Число закреплённых вкладок в НАЧАЛЕ списка.
    /// - Dependencies: `ChatTab`
    package static func pinnedCount(_ tabs: [ChatTab]) -> Int {
        tabs.prefix { $0.isPinned }.count
    }

    /// Стабильно поднимает закреплённые вкладки в начало; внутри каждой
    /// группы исходный порядок сохраняется.
    /// - Input: `tabs` — [ChatTab]
    /// - Output: [ChatTab]
    /// - What: Стабильно поднимает закреплённые вкладки в начало; внутри каждой группы исходный порядок сохраняется.
    /// - Dependencies: `ChatTab`
    package static func normalizedPinned(_ tabs: [ChatTab]) -> [ChatTab] {
        tabs.filter(\.isPinned) + tabs.filter { !$0.isPinned }
    }

    /// - Input: текущие вкладки и открываемый чат.
    /// - Output: вкладки, где чат есть ровно один раз.
    /// - What: новый незакреплённый чат добавляется в конец (закреплённый —
    ///   сразу после последней закреплённой); уже открытый остаётся на месте,
    ///   но получает свежие заголовок и папку (чат переименовали).
    /// - Dependencies: `pinnedCount`, `normalizedPinned`.
    package static func open(_ tabs: [ChatTab], _ tab: ChatTab) -> [ChatTab] {
        var result = tabs
        if let index = result.firstIndex(where: { $0.id == tab.id }) {
            result[index] = tab
            return normalizedPinned(result)
        }
        if tab.isPinned {
            result.insert(tab, at: pinnedCount(result))
            return result
        }
        result.append(tab)
        return result
    }

    /// Закрепляет/открепляет вкладку.
    ///
    /// - Input: вкладки и id вкладки.
    /// - Output: вкладки с переключённым `isPinned`, закреплённые стоят первыми.
    /// - What: закрепление двигает вкладку сразу за последней закреплённой;
    ///   открепление — в начало незакреплённых. Относительный порядок
    ///   остальных вкладок не меняется; чужой id список не меняет.
    /// - Dependencies: `pinnedCount`.
    package static func togglePin(_ tabs: [ChatTab], id: String) -> [ChatTab] {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return tabs }
        var tab = tabs[index]
        tab.isPinned.toggle()
        var rest = tabs
        rest.remove(at: index)
        rest.insert(tab, at: pinnedCount(rest))
        return rest
    }

    /// Вставка ранее закрытой вкладки (меню «Вернуть закрытую вкладку»).
    ///
    /// - Input: `index` — позиция, на которой вкладка была закрыта; зажимается
    ///   в границы списка. Закреплённая вкладка оказывается внутри
    ///   закреплённого префикса.
    /// - Dependencies: `normalizedPinned`.
    /// - Input: `tabs` — [ChatTab], `tab` — ChatTab, `index` — Int
    /// - Output: [ChatTab]
    /// - What: Вставка ранее закрытой вкладки (меню «Вернуть закрытую вкладку»).
    /// - Dependencies: `ChatTab`
    package static func inserting(_ tabs: [ChatTab], _ tab: ChatTab, at index: Int) -> [ChatTab] {
        var result = tabs
        let clamped = max(0, min(index, result.count))
        result.insert(tab, at: clamped)
        return normalizedPinned(result)
    }

    /// - Input: вкладки, закрываемый id и id выбранного чата.
    /// - Output: вкладки без закрытой и id чата, который надо выбрать
    ///   (`nil` — выбор не меняется или вкладок больше нет).
    /// - What: при закрытии ВЫБРАННОЙ вкладки выбирается правая соседка,
    ///   а если её нет — левая; закрытие невыбранной выбор не трогает.
    /// - Dependencies: нет.
    package static func close(_ tabs: [ChatTab], id: String,
                      selectedID: String?) -> (tabs: [ChatTab], nextSelectedID: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return (tabs, nil) }
        var result = tabs
        result.remove(at: index)
        guard id == selectedID, !result.isEmpty else { return (result, nil) }
        return (result, result[min(index, result.count - 1)].id)
    }

    /// Закрытие по предикату с выбором следующей активной вкладки.
    ///
    /// - Input: `keep` решает судьбу каждой вкладки по индексу.
    /// - Output: оставшиеся вкладки и id, который надо выбрать следующим
    ///   (`nil` — выбор не менялся, либо выживших не осталось).
    /// - What: если выбранная вкладка выжила — выбор не трогаем; иначе
    ///   ближайшая выжившая — сначала правая, потом левая (как в `close`).
    /// - Dependencies: `nearestSurviving`.
    package static func closeKeeping(_ tabs: [ChatTab],
                             selectedID: String?,
                             keep: (Int, ChatTab) -> Bool) -> (tabs: [ChatTab], nextSelectedID: String?) {
        let surviving = tabs.enumerated().filter { keep($0.offset, $0.element) }.map(\.element)
        guard let selectedID, let selectedIndex = tabs.firstIndex(where: { $0.id == selectedID }) else {
            return (surviving, nil)
        }
        if surviving.contains(where: { $0.id == selectedID }) {
            return (surviving, nil)
        }
        return (surviving, nearestSurviving(tabs, surviving: surviving, from: selectedIndex))
    }

    /// Ближайшая к `index` выжившая вкладка: сначала справа, потом слева.
    /// - Input: `before` — [ChatTab], `surviving` — [ChatTab], `index` — Int
    /// - Output: String?
    /// - What: Ближайшая к `index` выжившая вкладка: сначала справа, потом слева.
    /// - Dependencies: `ChatTab`
    package static func nearestSurviving(_ before: [ChatTab], surviving: [ChatTab], from index: Int) -> String? {
        guard !surviving.isEmpty else { return nil }
        let alive = Set(surviving.map(\.id))
        if index + 1 < before.count {
            for i in (index + 1)..<before.count where alive.contains(before[i].id) {
                return before[i].id
            }
        }
        if index > 0 {
            for i in stride(from: index - 1, through: 0, by: -1) where alive.contains(before[i].id) {
                return before[i].id
            }
        }
        return surviving.first?.id
    }

    /// - Input: вкладки и id вкладки, справа от которой закрываем.
    /// - Output: вкладки без всех незакреплённых правее неё.
    /// - What: сама вкладка, всё левее и все закреплённые остаются; если id
    ///   нет — список не меняется (чужой правый клик ничего не ломает).
    /// - Dependencies: нет (чистая функция).
    package static func closeTabsToTheRight(_ tabs: [ChatTab], id: String) -> [ChatTab] {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return tabs }
        return tabs.enumerated().filter { $0.offset <= index || $0.element.isPinned }.map(\.element)
    }

    /// То же с выбором следующей активной вкладки (меню «Закрыть справа»).
    /// - Input: `tabs` — [ChatTab], `id` — String, `selectedID` — String?
    /// - Output: (tabs: [ChatTab], nextSelectedID: String?)
    /// - What: То же с выбором следующей активной вкладки (меню «Закрыть справа»).
    /// - Dependencies: `ChatTab`
    package static func closeToRight(_ tabs: [ChatTab], id: String,
                             selectedID: String?) -> (tabs: [ChatTab], nextSelectedID: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return (tabs, nil) }
        return closeKeeping(tabs, selectedID: selectedID) { i, tab in
            tab.isPinned || i <= index
        }
    }

    /// - Input: вкладки и id вкладки, слева от которой закрываем.
    /// - Output: вкладки без всех НЕЗАКРЕПЛЁННЫХ левее неё.
    /// - What: сама вкладка, всё правее и все закреплённые остаются; если id
    ///   нет — список не меняется.
    /// - Dependencies: нет (чистая функция).
    package static func closeTabsToTheLeft(_ tabs: [ChatTab], id: String) -> [ChatTab] {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return tabs }
        return tabs.enumerated().filter { $0.offset >= index || $0.element.isPinned }.map(\.element)
    }

    /// То же с выбором следующей активной вкладки (меню «Закрыть слева»).
    /// - Input: `tabs` — [ChatTab], `id` — String, `selectedID` — String?
    /// - Output: (tabs: [ChatTab], nextSelectedID: String?)
    /// - What: То же с выбором следующей активной вкладки (меню «Закрыть слева»).
    /// - Dependencies: `ChatTab`
    package static func closeToLeft(_ tabs: [ChatTab], id: String,
                            selectedID: String?) -> (tabs: [ChatTab], nextSelectedID: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return (tabs, nil) }
        return closeKeeping(tabs, selectedID: selectedID) { i, tab in
            tab.isPinned || i >= index
        }
    }

    /// - Input: вкладки и id вкладки, которую оставляем.
    /// - Output: оставшаяся вкладка + все закреплённые (или пусто, если её нет
    ///   и нет закреплённых).
    /// - What: «закрыть остальные» в контекстном меню; закреплённые выживают.
    /// - Dependencies: нет (чистая функция).
    package static func closeAllExcept(_ tabs: [ChatTab], id: String) -> [ChatTab] {
        tabs.filter { $0.id == id || $0.isPinned }
    }

    /// «Закрыть остальные» с выбором следующей активной вкладки.
    /// - Input: `tabs` — [ChatTab], `keepID` — String, `selectedID` — String?
    /// - Output: (tabs: [ChatTab], nextSelectedID: String?)
    /// - What: «Закрыть остальные» с выбором следующей активной вкладки.
    /// - Dependencies: `ChatTab`
    package static func closeOthers(_ tabs: [ChatTab], keepID: String,
                            selectedID: String?) -> (tabs: [ChatTab], nextSelectedID: String?) {
        closeKeeping(tabs, selectedID: selectedID) { _, tab in
            tab.isPinned || tab.id == keepID
        }
    }

    /// «Закрыть все вкладки»: выживают только закреплённые.
    /// - Input: `tabs` — [ChatTab]
    /// - Output: [ChatTab]
    /// - What: «Закрыть все вкладки»: выживают только закреплённые.
    /// - Dependencies: `ChatTab`
    package static func closeUnpinned(_ tabs: [ChatTab]) -> [ChatTab] {
        tabs.filter(\.isPinned)
    }

    /// То же с выбором следующей активной вкладки.
    /// - Input: `tabs` — [ChatTab], `selectedID` — String?
    /// - Output: (tabs: [ChatTab], nextSelectedID: String?)
    /// - What: То же с выбором следующей активной вкладки.
    /// - Dependencies: `ChatTab`
    package static func closeUnpinned(_ tabs: [ChatTab], selectedID: String?)
        -> (tabs: [ChatTab], nextSelectedID: String?) {
        closeKeeping(tabs, selectedID: selectedID) { _, tab in tab.isPinned }
    }

    /// Верхний предел стека «недавно закрытых» — больше держать незачем.
    package static let maxRecentlyClosed = 10
    /// Ключ UserDefaults для стека «недавно закрытых» вкладок.
    package static let recentlyClosedDefaultsKey = "com.mycoder.recentlyClosedChatTabs"

    /// Кладёт закрытую вкладку в стек «недавно закрытых».
    ///
    /// - What: дубликаты по id вытесняются (свежая копия важнее), сверху —
    ///   последняя закрытая; стек не растёт бесконечно.
    /// - Input: `stack` — [ChatTab], `tab` — ChatTab, `limit` — Int
    /// - Output: [ChatTab]
    /// - What: Кладёт закрытую вкладку в стек «недавно закрытых».
    /// - Dependencies: `ChatTab`
    package static func pushRecentlyClosed(_ stack: [ChatTab], _ tab: ChatTab,
                                   limit: Int = maxRecentlyClosed) -> [ChatTab] {
        var next = stack.filter { $0.id != tab.id }
        next.append(tab)
        if next.count > limit { next.removeFirst(next.count - limit) }
        return next
    }

    /// - Input: вкладка и живой заголовок чата (если чат загружен).
    /// - Output: текст вкладки.
    /// - What: живой заголовок важнее сохранённого; пустой → «New chat».
    /// - Dependencies: нет.
    package static func displayTitle(_ tab: ChatTab, liveTitle: String?) -> String {
        let title = (liveTitle ?? tab.title).trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "New chat" : title
    }

    /// - Input: папка чата и проекты.
    /// - Output: проект чата или nil (чат без проекта).
    /// - Dependencies: `ChatSession.normalizedPath`.
    /// - What: находит проект чата по нормализованному пути; standalone и пустой каталог дают nil.
    package static func project(forDirectory directory: String, in workspaces: [Workspace]) -> Workspace? {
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
    package static func pruningDeleted(_ tabs: [ChatTab],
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
    package static func encode(_ tabs: [ChatTab]) -> Data? { try? JSONEncoder().encode(tabs) }

    /// Повреждённые или отсутствующие данные дают пустую полосу, а не падение.
    /// - Input: `data` — Data?
    /// - Output: [ChatTab]
    /// - What: Повреждённые или отсутствующие данные дают пустую полосу, а не падение.
    /// - Dependencies: `ChatTab`, `JSONDecoder`
    package static func decode(_ data: Data?) -> [ChatTab] {
        guard let data, let tabs = try? JSONDecoder().decode([ChatTab].self, from: data) else { return [] }
        var seen = Set<String>()
        return tabs.filter { seen.insert($0.id).inserted }
    }
}
