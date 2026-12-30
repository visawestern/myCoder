import Foundation

import MyCoderCore
import MyCoderStorage
/// Дедупликация собранного контекста перед отправкой модели.
///
/// Живой дефект 2026-11-09: в пакете оказывались два блока одного и того же
/// файла (кандидат + «зависимость» с другим символом), а фрагменты из истории
/// чата повторяли уже включённый код. Модель получала раздутый пакет, где
/// один и тот же смысл оплачивался дважды.
package enum ContextDeduplication {

    package struct Result: Equatable {
        package let sections: [ContextSection]
        package let dropped: [DroppedSource]

        package init(sections: [ContextSection], dropped: [DroppedSource]) {
            self.sections = sections
            self.dropped = dropped
        }
    }

    /// Секция запроса неприкосновенна: слова пользователя не выкидываются
    /// даже если совпали с чем-то ещё.
    /// Stable compiler section identity; not a UI localization or wire heading.
    package static let requestTitle = "Запрос"
    package static let protectedTitles: Set<String> = [requestTitle]

    /// Короче такой строка не считается правилом: короткие обрывки
    /// («1.», «— Да») совпадают случайно и из пакета не удаляются.
    package static let systemLineMinimum = 30

    /// - Input: секции пакета; `systemPrompt` — системная инструкция этого
    ///   хода, если она уже собрана.
    /// - Output: секции без повторов и список выброшенного с причинами.
    /// - What: (0) повтор системной инструкции — секция целиком или построчно
    ///   удаляется, если тот же текст уже ушёл в system prompt (инструкции
    ///   задачи, правила проекта, скиллы); дальше — прежние правила: строки из
    ///   файловых блоков не повторяются в истории, точные и смысловые дубли
    ///   сходятся, один блок на файл. Секция «Запрос» неприкосновенна.
    /// - Dependencies: нет (чистая функция).
    package static func deduplicate(_ sections: [ContextSection], systemPrompt: String? = nil) -> Result {
        var kept: [ContextSection] = []
        var keptBodies: [String] = []
        var keptPaths: Set<String> = []
        var dropped: [DroppedSource] = []
        let system = SystemPromptIndex(systemPrompt)

        // Строки кода, уже вошедшие в файловые блоки: повествовательные
        // секции (история, память) не должны повторять их ещё раз.
        var fileLines: Set<String> = []
        for section in sections where filePath(in: section) != nil {
            for line in section.body.components(separatedBy: "\n") {
                let normalized = normalize(line)
                guard normalized.count >= 60 else { continue }
                fileLines.insert(normalized)
                // Материализатор нумерует строки кода («42 | let x = …»), а
                // диалог цитирует ту же строку без номера. Запоминаем и
                // форму без номера, иначе дубль «из диалога и из файлов»
                // не находится.
                if let stripped = stripLineNumberPrefix(from: normalized) {
                    fileLines.insert(stripped)
                }
            }
        }

        for section in sections {
            if protectedTitles.contains(section.title) {
                kept.append(section)
                keptBodies.append(normalize(section.body))
                continue
            }

            var body = section.body
            let title = section.title

            // 0. Повтор системной инструкции: правило, уже отправленное в
            //    system prompt, не должно ехать ещё раз секцией пакета.
            if filePath(in: section) == nil, !system.isEmpty {
                let normalizedBody = normalize(body)
                let reason = "дубликат system prompt: уже есть в системной инструкции"
                if !normalizedBody.isEmpty, system.contains(normalizedBody) {
                    dropped.append(DroppedSource(path: title, reason: reason))
                    continue
                }
                let uniqueLines = body.components(separatedBy: "\n").filter { line in
                    let normalized = normalize(line)
                    guard normalized.count >= systemLineMinimum else { return true }
                    return !system.containsLine(normalized)
                }
                let cleaned = uniqueLines.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.isEmpty, !normalizedBody.isEmpty {
                    dropped.append(DroppedSource(path: title, reason: reason))
                    continue
                }
                body = cleaned
            }

            if filePath(in: section) == nil, !fileLines.isEmpty {
                // Убираем из повествования строки, которые дословно уже есть
                // в файловых блоках: это тот самый дубль «из диалога и из файлов».
                let filtered = body.components(separatedBy: "\n").filter { line in
                    let normalized = normalize(line)
                    guard normalized.count >= 60 else { return true }
                    // Строка может быть в истории с префиксом («- [done] …»),
                    // поэтому проверяем вхождение, а не точное равенство.
                    return !fileLines.contains { normalized.contains($0) }
                }
                let cleaned = filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.isEmpty, !normalize(body).isEmpty {
                    dropped.append(DroppedSource(path: title, reason: "дубликат содержимого из файлов"))
                    continue
                }
                body = cleaned
            }

            let normalized = normalize(body)
            // 1. Точный дубль содержимого.
            if !normalized.isEmpty, keptBodies.contains(normalized) {
                dropped.append(DroppedSource(path: title, reason: "дубликат содержимого"))
                continue
            }

            // 2. Один блок на файл: кандидат и «зависимость» одного пути
            //    больше не дублируют друг друга.
            if let path = filePath(in: section) {
                if keptPaths.contains(path) {
                    dropped.append(DroppedSource(path: path, reason: "дубликат файла: уже включён"))
                    continue
                }
                keptPaths.insert(path)
            }

            // 3. Смысловой дубль в повествовательных секциях (память/история/
            //    скиллы). Файловые блоки сюда не попадают — у них своё правило.
            if filePath(in: section) == nil, normalized.count >= 240 {
                // Полное вхождение — самый частый случай: одна секция целиком
                // повторяет текст другой (память vs история, скилл vs инструкции).
                let contained = keptBodies.contains { other in
                    other.count >= 240 && (other.contains(normalized) || normalized.contains(other))
                }
                if contained || keptBodies.contains(where: { similarity($0, normalized) >= 0.85 }) {
                    dropped.append(DroppedSource(path: title, reason: "смысловой дубликат"))
                    continue
                }
            }

            kept.append(ContextSection(title: title, body: body))
            keptBodies.append(normalized)
        }
        return Result(sections: kept, dropped: dropped)
    }

    /// Путь файлового блока (`path` или `path — зависимость`); nil для
    /// повествовательных секций.
    /// - Input: `section` — ContextSection
    /// - Output: String?
    /// - What: Путь файлового блока (`path` или `path — зависимость`); nil для повествовательных секций.
    /// - Dependencies: `ContextSection`
    package static func filePath(in section: ContextSection) -> String? {
        guard section.body.hasPrefix("````") else { return nil }
        let suffix = " — зависимость"
        var title = section.title
        if title.hasSuffix(suffix) { title = String(title.dropLast(suffix.count)) }
        guard title.contains("/") || title.contains(".") else { return nil }
        return title
    }

    /// - Input: `text`.
    /// - Output: lowercase-текст с одиночными пробелами без краёв.
    /// - What: нормализация для сравнения на дубликаты.
    /// - Dependencies: Foundation.
    package static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Снимает маркер списка («12. », «4) », «- », «* », «• ») с
    /// нормализованной строки.
    ///
    /// - Input: нормализованная строка.
    /// - Output: строка без маркера; nil — маркера нет или после него пусто.
    /// - What: одна и та же инструкция в system prompt идёт с номером, а в
    ///   секции пакета могла бы идти буллетом (или наоборот).
    /// - Dependencies: нет (чистая функция).
    package static func stripListMarker(_ normalized: String) -> String? {
        let stripped: Substring
        if normalized.hasPrefix("- ") || normalized.hasPrefix("* ") || normalized.hasPrefix("• ") {
            stripped = normalized.dropFirst(2)
        } else {
            let digits = normalized.prefix { $0.isNumber }
            let rest = normalized.dropFirst(digits.count)
            guard !digits.isEmpty, rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
            stripped = rest.dropFirst(2)
        }
        let trimmed = stripped.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Индекс системной инструкции: нормализованный текст целиком и все
    /// достаточно длинные строки — с маркером списка и без.
    package struct SystemPromptIndex {
        private let whole: String
        private let lines: Set<String>

        /// - Input: системная инструкция хода (nil — индекс пуст).
        /// - Output: индекс для сверки секций пакета с system prompt.
        /// - What: строки короче `systemLineMinimum` не индексируются —
        ///   короткие обрывки совпадают случайно.
        /// - Dependencies: `normalize`, `stripListMarker`.
        package init(_ systemPrompt: String?) {
            let text = systemPrompt ?? ""
            whole = ContextDeduplication.normalize(text)
            var index = Set<String>()
            for raw in text.components(separatedBy: "\n") {
                let normalized = ContextDeduplication.normalize(raw)
                guard normalized.count >= ContextDeduplication.systemLineMinimum else { continue }
                index.insert(normalized)
                if let unlisted = ContextDeduplication.stripListMarker(normalized) {
                    index.insert(unlisted)
                }
            }
            lines = index
        }

        /// - Input: нет.
        /// - Output: true, когда системной инструкции нет.
        /// - Dependencies: нет.
        package var isEmpty: Bool { whole.isEmpty }

        /// - Input: нормализованный текст.
        /// - Output: входит ли он целиком в системную инструкцию.
        /// - Dependencies: нет.
        /// - What: true, если нормализованный текст целиком входит в системную инструкцию.
        package func contains(_ normalized: String) -> Bool {
            !normalized.isEmpty && whole.contains(normalized)
        }

        /// - Input: нормализованная строка секции.
        /// - Output: есть ли она в системной инструкции — с маркером списка
        ///   или без.
        /// - Dependencies: `stripListMarker`.
        /// - Input: `normalized` — String
        /// - Output: Bool
        /// - What: или без.
        /// - Dependencies: нет
        package func containsLine(_ normalized: String) -> Bool {
            lines.contains(normalized)
                || stripListMarker(normalized).map { lines.contains($0) } ?? false
        }
    }

    /// Целиком ли текст секции уже есть в системной инструкции.
    ///
    /// - Input: тело секции, системная инструкция хода.
    /// - Output: true — секция была бы выброшена как повтор system prompt.
    /// - What: то же правило, что шаг (0) `deduplicate`: весь текст входит в
    ///   инструкцию или каждая его длинная строка уже в ней. Компилятор
    ///   пакета спрашивает это ДО добавления секции, чтобы не класть повтор
    ///   и не показывать «Отброшено» с предупреждением (owner 2026-12-12).
    /// - Dependencies: `SystemPromptIndex`, `normalize`.
    package static func isCoveredBySystemPrompt(_ body: String, systemPrompt: String?) -> Bool {
        let system = SystemPromptIndex(systemPrompt)
        let normalizedBody = normalize(body)
        guard !system.isEmpty, !normalizedBody.isEmpty else { return false }
        if system.contains(normalizedBody) { return true }
        return body.components(separatedBy: "\n").allSatisfy { line in
            let normalized = normalize(line)
            return normalized.count < systemLineMinimum || system.containsLine(normalized)
        } && body.components(separatedBy: "\n").contains { normalize($0).count >= systemLineMinimum }
    }

    /// Выброшено ли как повтор — безвредно: содержимое в пакете уже есть.
    ///
    /// - Input: выброшенный источник.
    /// - Output: true для любой причины-дубликата этого файла.
    /// - What: такие строки показываются в «Отброшено», но шаг сборки не
    ///   помечается предупреждением.
    /// - Dependencies: нет.
    package static func isDuplicateDrop(_ source: DroppedSource) -> Bool {
        source.reason.hasPrefix("дубликат") || source.reason.hasPrefix("смысловой дубликат")
    }

    /// Снимает префикс «123 | » с нормализованной строки кода. Возвращает nil,
    /// если строка не похожа на нумерованный блок материализатора — тогда
    /// строка используется как есть.
    /// - Input: `normalized` — String
    /// - Output: String?
    /// - What: Снимает префикс «123 | » с нормализованной строки кода. Возвращает nil, если строка не похожа на нумерованный блок материализатора — тогда строка используется как есть.
    /// - Dependencies: нет
    package static func stripLineNumberPrefix(from normalized: String) -> String? {
        guard let space = normalized.firstIndex(of: " ") else { return nil }
        let prefix = normalized[..<space]
        guard !prefix.isEmpty, prefix.allSatisfy({ $0.isNumber }) else { return nil }
        let rest = normalized[normalized.index(after: space)...]
        guard rest.hasPrefix("| ") else { return nil }
        let stripped = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }

    /// Jaccard по 4-словным шинглам. Набор ограничен, чтобы не гонять десятки
    /// тысяч пересечений на каждый ход.
    /// - Input: `a` — String, `b` — String, `maxShingles` — Int
    /// - Output: Double
    /// - What: Jaccard по 4-словным шинглам. Набор ограничен, чтобы не гонять десятки тысяч пересечений на каждый ход.
    /// - Dependencies: нет
    package static func similarity(_ a: String, _ b: String, maxShingles: Int = 400) -> Double {
        let left = shingles(a, max: maxShingles)
        let right = shingles(b, max: maxShingles)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        let intersection = left.intersection(right).count
        let union = left.union(right).count
        return union == 0 ? 0 : Double(intersection) / Double(union)
    }

    /// - Input: `text`; `max` — ограничение набора.
    /// - Output: множество 4-словных (или коротких) шинглов.
    /// - What: строит шинглы для оценки пересечения текстов.
    /// - Dependencies: нет.
    private static func shingles(_ text: String, max: Int) -> Set<String> {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 4 else { return Set(words.map(String.init)) }
        var result = Set<String>()
        for index in 0...(words.count - 4) {
            result.insert(words[index..<(index + 4)].joined(separator: " "))
            if result.count >= max { break }
        }
        return result
    }
}
