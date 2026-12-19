import Foundation

/// Признаки задачи в тексте запроса — то, по чему хост решает, какие модули
/// harness нужны ходу. Чистая функция от текста: без диска, без модели.
package struct TaskHarnessCues: Equatable, Sendable {
    /// Запрос называет части интерфейса (экран, кнопка, панель, тип `-View`).
    package let interface: Bool
    /// Просят 2D/3D-объект или игру.
    package let media: Bool
    /// Нужны веб-страницы, браузер или поиск.
    package let web: Bool
    /// Явно названы действия, меняющие историю git (коммит, пуш, ветка).
    package let gitMutation: Bool
    /// Запрос крупнее точечной правки (несколько шагов или широкий охват).
    package let nonTrivial: Bool
    /// В запросе есть императив что-то сделать — для смешанных запросов вроде
    /// «объясни и почини». Конкретный глагол правки («почини», «добавь»)
    /// считается всегда; общее «сделай»/«напиши» — только вместе с
    /// артефактом («сделай такую же функцию»), иначе «сделай ревью» стало бы
    /// правкой кода.
    package let implementation: Bool
    /// Просят делегировать работу субагенту или независимому ревьюеру
    /// (книга, п. 1.4): тогда инструмент `task` обязателен в контракте хода.
    package let delegation: Bool

    /// - Input: текст запроса.
    /// - Output: набор признаков.
    /// - What: корни слов ищутся подстрокой; короткие слова (`ui`, `view`,
    ///   `web`, `3d`) — только целиком, иначе «build» выглядит как «ui», а
    ///   «review» как «view». Имена интерфейсных типов ловятся по суффиксу
    ///   CamelCase (`ChatPanelView`, `TitlebarChatTabChip`).
    /// - Dependencies: нет (чистая функция).
    package init(message: String) {
        let text = message.lowercased()
        /// - Input: `roots` — подстроки-триггеры.
        /// - Output: true, если хоть одна встречается в тексте.
        /// - What: быстрый поиск по фразам.
        /// - Dependencies: `text`.
        func has(_ roots: [String]) -> Bool { roots.contains { text.contains($0) } }
        /// - Input: `words` — слова-триггеры.
        /// - Output: true, если хоть одно встречается как слово.
        /// - What: границы слова проверяет `TaskHarnessCues.containsWord`.
        /// - Dependencies: `TaskHarnessCues.containsWord`, `text`.
        func hasWord(_ words: [String]) -> Bool {
            words.contains { TaskHarnessCues.containsWord($0, in: text) }
        }

        interface = has([
            "интерфейс", "экран", "кнопк", "панел", "сайдбар", "sidebar", "меню",
            "окно", "окна", "диалог", "dialog", "форма", "форме", "форму",
            "макет", "layout", "верстк", "вёрстк", "иконк", "frontend",
            "фронтенд", "страниц", "компонент"
        ]) || hasWord([
            "ui", "view", "views", "screen", "button", "menu", "window", "card",
            "sheet", "label", "field"
        ]) || TaskHarnessCues.namesInterfaceType(message)

        media = has([
            "game", "аквариум", "aquarium", "спрайт", "sprite", "модель для печати",
            "текстур", "low-poly", "lowpoly", "полигон"
        ]) || hasWord(["3d", "2d"])
            || TaskHarnessCues.matches(#"\bигр"#, in: text)

        web = has([
            "браузер", "browser", "сайт", "страниц", "скриншот", "screenshot",
            "http", "css", "html", "домен"
        ]) || hasWord(["web", "url"])

        gitMutation = has([
            "коммит", "commit", "пуш", "запуш", "ветк", "ветке", "branch",
            "pull request", "пул-реквест", "merge", "rebase", "checkout", "cherry-pick"
        ])

        nonTrivial = message.count >= TaskHarnessCues.nonTrivialLength || has([
            "затем", "потом", "после этого", "также", "и ещё", "ещё ", "сначала",
            " then ", "after that", "also ", "архитектур", "architect", "миграц",
            "migrat", "harness", "системн", "system prompt", "перепис", "rewrite",
            "pipeline", "конвейер", "всех", "кажд", "полност", "нескольк", "модул",
            "базу данных", "database", "схем", "security", "безопасност",
            "performance", "производител", "thread", "гонк", "async", "state",
            "рефактор", "refactor", "передела"
        ])

        // Общее «сделай ревью» — не правка кода: императив означает правку
        // только вместе с названием артефакта, который делают.
        let namesArtifact = interface || has(Self.artifactNouns)
        implementation = has(Self.editVerbs)
            || (has(Self.genericImperatives) && namesArtifact)

        // Явная просьба о субагенте/ревьюере: без инструмента task модель
        // вынуждена имитировать делегирование (книга, п. 1.4).
        delegation = Self.mentionsDelegate(in: text)
    }

    /// - Input: текст запроса или правил в нижнем регистре.
    /// - Output: есть ли упоминание исполнителя, которому нужен task.
    /// - What: распознаёт одинаковые формы в запросе и в правилах, в том числе
    ///   «поручи независимому агенту», но не «обратись в независимое агентство».
    /// - Dependencies: matches.
    static func mentionsDelegate(in text: String) -> Bool {
        let markers = ["субагент", "сабагент", "подагент", "subagent", "sub-agent",
                       "делегир", "delegat", "ревьюер", "reviewer", "independent agent", "another agent"]
        if markers.contains(where: { text.contains($0) }) { return true }
        guard text.contains("агент") else { return false }
        return matches(#"\b(?:независим|отдельн)(?:ый|ые|ого|ому|ым|ом|ых|ыми)\s+агент(?:а|у|ом|е|ы|ов|ам|ами|ах)?\b"#,
                       in: text)
    }

    /// Императивы, которые сами по себе означают правку кода.
    package static let editVerbs = [
        "исправь", "почини", "реализуй", "добавь", "создай",
        "перепиши", "замени", "переделай", "измени", "отрефактор", "рефактори",
        "улучши", "внедри", "implement", "and fix", "and add ", "then build"
    ]

    /// Императивы общего смысла («сделай», «напиши») — правка только вместе с
    /// артефактом из `artifactNouns` или признаком интерфейса.
    package static let genericImperatives = ["сделай", "напиши", "then write", "then make"]

    /// Артефакты кода, которые можно сделать: файл, функцию, тест.
    package static let artifactNouns = [
        "функци", "метод", "класс", "тест", "файл", "модул", "struct", "class",
        "enum", "сервис", "парсер", "валидатор", "хранилищ", "перечисл", "протокол"
    ]

    /// Запрос короче этой длины без признаков охвата считается точечной правкой.
    package static let nonTrivialLength = 140

    /// Это чистое продолжение работы («продолжай», «дальше», «continue»), а не
    /// новая задача.
    ///
    /// - Input: текст запроса.
    /// - Output: true, когда короткое сообщение состоит из слова продолжения.
    /// - What: длинное сообщение продолжением не считается: в нём обычно
    ///   описана новая задача. Вариант `ghjljk` — то же «продолжай» в
    ///   неправильной раскладке.
    /// - Dependencies: нет (чистая функция).
    package static func isContinuation(_ message: String) -> Bool {
        let text = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 40 else { return false }
        let cues = [
            "продолж", "дальше", "далее", "доделай", "додел", "доведи",
            "continue", "go on", "proceed", "ghjljk"
        ]
        return cues.contains { text.contains($0) }
    }

    /// - Input: слово и текст (оба в нижнем регистре).
    /// - Output: true, когда слово входит в текст целиком — соседние символы
    ///   не буквы.
    /// - What: `range(of:)` без опций ищет точную подстроку; границы
    ///   проверяются вручную, чтобы не зависеть от `\b` и юникодных букв.
    /// - Dependencies: нет (чистая функция).
    package static func containsWord(_ word: String, in text: String) -> Bool {
        var start = text.startIndex
        while let range = text.range(of: word, range: start..<text.endIndex) {
            let before = range.lowerBound == text.startIndex
                || !text[text.index(before: range.lowerBound)].isLetter
            let after = range.upperBound == text.endIndex
                || !text[range.upperBound].isLetter
            if before && after { return true }
            start = range.upperBound
        }
        return false
    }

    /// - Input: исходный текст запроса (регистр важен).
    /// - Output: true, когда в нём есть имя типа с интерфейсным суффиксом.
    /// - What: шаблон `[A-Z][a-z]+(View|Panel|…)` без учёта флагов.
    /// - Dependencies: `NSRegularExpression`.
    private static func namesInterfaceType(_ message: String) -> Bool {
        matches("[A-Z][a-z]+(View|Panel|Screen|Button|Menu|Window|Row|Label|Field|Bar|Chip|Card|Sheet|Dialog|Control|Page)s?\\b",
                in: message)
    }

    /// - Input: регулярное выражение и текст.
    /// - Output: true, когда есть хотя бы одно совпадение.
    /// - What: битый шаблон считается «нет совпадений» — детектор признаков
    ///   не имеет права уронить сборку промпта.
    /// - Dependencies: `NSRegularExpression`.
    private static func matches(_ pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
