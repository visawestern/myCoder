import Foundation

import MyCoderCore
import MyCoderStorage
/// Фокусный поисковый запрос для стадий точечного контекста (граф, файлы,
/// скиллы, impact, LSP).
///
/// Live-баг 2026-12-08: запрос к графу собирался склейкой ВСЕГО текста хода.
/// На goal-ходе это синтезированный промпт целиком — цель, весь план,
/// инструкция «продолжай по плану» и последний ответ модели с хвостом
/// случайных токенов. Граф искал `LIKE %term%` по 200+ мусорным терминам:
/// точность падала, а запрос в логе читался как простыня.
///
/// Правило (Elasticsearch query rewriting / RAG retrieval practice):
/// длинный вход → только центральные сущности, стоп-слова и boilerplate
/// вырезаются, длина запроса ограничена. Для goal-промпта активен только
/// заголовок цели и текущий шаг плана; последний ответ — история, её место
/// в ledger/памяти, а не в поисковом запросе.
package enum PointContextQueryLogic {

    /// Ограниченный запрос: сущности, файлы и термины в пределах капов.
    package struct BoundedQuery: Equatable, Sendable {
        package let symbols: [String]
        package let files: [String]
        package let terms: [String]

        /// Одна строка для лексических потребителей (граф, ранкер файлов):
        /// символы + файлы + термины, все уже ограничены по числу.
        package var searchText: String {
            (symbols + files + terms).joined(separator: " ")
        }
    }

    package static let defaultTermLimit = 24
    package static let defaultSymbolLimit = 16
    package static let defaultFileLimit = 8

    /// Служебные слова обвязки (RU/EN), не несущие поискового сигнала.
    /// Расширяет минимальный стоп-лист CandidateRanker именно словами
    /// синтезированных ходов: продолжений, планов и статусов.
    private static let boilerplateStopWords: Set<String> = [
        "продолжай", "продолжить", "продолжение", "плану", "плана", "план",
        "обнови", "обновить", "прогресс", "ещё", "еще", "полностью",
        "готов", "готова", "готово", "пункт", "пункта", "пунктов",
        "выполнен", "выполнена", "выполнено", "последний", "последняя",
        "последнее", "ответ", "ответа", "модели", "модель", "содержит",
        "только", "намерения", "намерение", "составлю", "составь",
        "через", "затем", "начну", "сначала", "потом", "каждый", "каждая",
        "шаг", "шага", "шаги", "задача", "задачи", "задачу", "цель",
        "continue", "continuation", "update", "progress", "plan", "plans",
        "step", "steps", "last", "model", "answer", "only", "first",
        "then", "through", "starting", "start", "make", "sure", "each",
        "please", "goal", "status", "todo", "done", "empty"
    ]

    /// Расширения файлов, которые имеют смысл как явный путь в запросе.
    /// Отсекает хвосты вида `.../progress.json` из чужого текста и
    /// случайные `word.ext` пары прозы.
    private static let meaningfulExtensions: Set<String> = [
        "swift", "rs", "py", "md", "html", "htm", "json", "toml",
        "yaml", "yml", "js", "ts", "tsx", "jsx", "css", "rb", "go",
        "java", "kt", "c", "h", "cpp", "hpp", "sh"
    ]

    // MARK: - Активный текст

    /// Текст, по которому строятся поисковые термины: текущий шаг цели
    /// (вместе с заголовком цели) или исходное сообщение с капом длины.
    ///
    /// - Input: `message` — полный текст хода (может быть goal-промптом).
    /// - Output: заголовок цели + текущий шаг плана с подзадачами; для
    ///   обычного сообщения — само сообщение (с капом ~5k символов).
    /// - What: парсит секции «Цель/План/Продолжение/Последний ответ»
    ///   формата GoalPromptBuilder и оставляет первый in_progress шаг
    ///   (или первый незавершённый), отрезая последний ответ модели.
    /// - Dependencies: нет (чистая функция).
    package static func activeText(from message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let goalText = goalActiveText(in: trimmed) else {
            return capped(trimmed)
        }
        return goalText
    }

    /// Активная часть goal-промпта или nil, если это не goal-промпт.
    /// - Input: текст хода
    /// - Output: заголовок цели + текущий шаг или nil
    /// - What: парсит секции плана и берёт in_progress шаг с подзадачами
    /// - Dependencies: `stepMatch`
    private static func goalActiveText(in message: String) -> String? {
        let lines = message.components(separatedBy: "\n")
        let goalLine = lines.first { line in
            line.hasPrefix("Цель:") || line.hasPrefix("Goal:")
        }
        let planHeaderIndex = lines.firstIndex { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed == "План:" || trimmed == "Plan:"
        }
        guard let goalLine, let planHeaderIndex else { return nil }

        // Секция плана заканчивается на «Продолжение»/«Последний ответ».
        var planLines: [String] = []
        for line in lines[(planHeaderIndex + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "Продолжение:" || trimmed == "Continuation:"
                || trimmed == "Последний ответ модели:" || trimmed == "Model's last answer:" {
                break
            }
            planLines.append(line)
        }

        struct StepLine {
            package let index: Int
            package let indent: Int
            package let status: String
            package let isSubtask: Bool
        }
        var steps: [StepLine] = []
        for (offset, line) in planLines.enumerated() {
            guard let match = stepMatch(in: line),
                  match.numberOfRanges >= 4 else { continue }
            let ns = line as NSString
            let indent = line.prefix(while: { $0 == " " }).count
            steps.append(StepLine(
                index: offset,
                indent: indent,
                status: ns.substring(with: match.range(at: 3)).lowercased(),
                isSubtask: match.range(at: 2).location != NSNotFound
            ))
        }
        guard !steps.isEmpty else { return goalLine }

        let current = steps.first { $0.status.contains("progress") }
            ?? steps.first { !$0.status.contains("done") && !$0.status.contains("completed") }
            ?? steps.first
        guard let current else { return nil }

        var collected = [goalLine, planLines[current.index]]
        for line in planLines[(current.index + 1)...] {
            let indent = line.prefix(while: { $0 == " " }).count
            if let match = stepMatch(in: line) {
                let matchIsSubtask = match.range(at: 2).location != NSNotFound
                let isParentStep = indent < current.indent
                let isSiblingTopLevel = indent == current.indent && !(current.isSubtask && matchIsSubtask)
                if isParentStep || isSiblingTopLevel {
                    break
                }
            }
            collected.append(line)
        }
        return collected.joined(separator: "\n")
    }

    /// Матч строки шага плана: `12. [status] …` (и подзадача `12.3. [status] …`).
    /// - Input: строка плана
    /// - Output: матч регулярки или nil
    /// - What: номер и статус шага одной регуляркой
    /// - Dependencies: нет
    private static func stepMatch(in line: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: #"^\s*(\d+)(?:\.(\d+))?\.\s*\[([^\]]+)\]"#) else { return nil }
        return regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
    }

    /// Кап длинного не-goal сообщения: голова + хвост, середина — шум.
    /// - Input: текст сообщения
    /// - Output: текст не длиннее ~5k символов
    /// - What: голова 3000 + хвост 2000
    /// - Dependencies: нет
    private static func capped(_ text: String) -> String {
        guard text.count > 6_000 else { return text }
        let head = String(text.prefix(3_000))
        let tail = String(text.suffix(2_000))
        return head + "\n" + tail
    }

    // MARK: - Bounded query

    /// Построить ограниченный запрос из (возможно гигантского) сообщения
    /// и уже посчитанного плана.
    ///
    /// - Input: `message` — полный текст хода; `plan` — смердженный план
    ///   (детерминированный + локальная модель); лимиты по умолчанию
    ///   24 термина / 16 символов / 8 файлов.
    /// - Output: `BoundedQuery` с сущностями только из активного текста.
    /// - What: символы и файлы берутся из активного текста (план — лишь
    ///   дополнительный источник тех же сущностей), термины ранжируются
    ///   по частоте в активном тексте после фильтра boilerplate.
    /// - Dependencies: `ContextQueryPlanner`, `CandidateRanker.queryTerms`.
    package static func bounded(message: String,
                        plan: ContextQueryPlan,
                        termLimit: Int = defaultTermLimit,
                        symbolLimit: Int = defaultSymbolLimit,
                        fileLimit: Int = defaultFileLimit) -> BoundedQuery {
        let active = activeText(from: message)
        let activePlan = ContextQueryPlanner.plan(for: active)

        var symbols: [String] = []
        var seenSymbols = Set<String>()
        for symbol in activePlan.symbols + plan.symbols.filter({ active.contains($0) }) {
            // Обычное слово с заглавной буквы («Цель», «План») — не символ
            // кода: настоящий идентификатор либо с подчёркиванием, либо с
            // заглавной не на первой позиции, либо акроним целиком.
            guard symbol.count <= 48, isMeaningfulSymbol(symbol),
                  seenSymbols.insert(symbol).inserted else { continue }
            symbols.append(symbol)
            if symbols.count >= symbolLimit { break }
        }

        var files: [String] = []
        var seenFiles = Set<String>()
        for raw in activePlan.files + plan.files.filter({ active.contains($0) }) {
            let file = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            guard isMeaningfulFile(file), seenFiles.insert(file).inserted else { continue }
            files.append(file)
            if files.count >= fileLimit { break }
        }

        let terms = rankedTerms(activeText: active, symbols: symbols, limit: termLimit)
        return BoundedQuery(symbols: symbols, files: files, terms: terms)
    }

    /// Термины активного текста: без boilerplate и цифр, символы — первыми,
    /// дальше по частоте, затем по порядку появления.
    /// - Input: активный текст, символы, лимит
    /// - Output: упорядоченные термины до лимита
    /// - What: частотное ранжирование после фильтра служебных слов
    /// - Dependencies: `CandidateRanker.queryTerms`
    private static func rankedTerms(activeText: String, symbols: [String], limit: Int) -> [String] {
        let tokens = CandidateRanker.queryTerms(activeText)
        var frequency: [String: Int] = [:]
        var current = ""
        /// - Input: нет (читает `current`)
        /// - Output: нет (мутирует `frequency`)
        /// - What: закрывает текущий токен и учитывает его частоту
        /// - Dependencies: нет
        func flush() {
            let token = current.lowercased()
            if token.count >= 3 {
                frequency[token, default: 0] += 1
            }
            current = ""
        }
        for character in activeText.lowercased() {
            if character.isLetter || character.isNumber || character == "_" {
                current.append(character)
            } else {
                flush()
            }
        }
        flush()

        let symbolLowers = Set(symbols.map { $0.lowercased() })
        let filtered = tokens.filter { token in
            !boilerplateStopWords.contains(token)
                && !token.allSatisfy({ $0.isNumber })
        }
        let ordered = filtered.enumerated().sorted { lhs, rhs in
            let leftSymbol = symbolLowers.contains(lhs.element)
            let rightSymbol = symbolLowers.contains(rhs.element)
            if leftSymbol != rightSymbol { return leftSymbol }
            let leftFreq = frequency[lhs.element] ?? 0
            let rightFreq = frequency[rhs.element] ?? 0
            if leftFreq != rightFreq { return leftFreq > rightFreq }
            return lhs.offset < rhs.offset
        }
        return ordered.prefix(max(0, limit)).map(\.element)
    }

    /// Идентификатор кода, а не обычное слово с заглавной буквы.
    /// - Input: токен-кандидат
    /// - Output: true для идентификаторов кода
    /// - What: подчёркивание, заглавная не первая или акроним
    /// - Dependencies: нет
    private static func isMeaningfulSymbol(_ symbol: String) -> Bool {
        if symbol.contains("_") { return true }
        if symbol.dropFirst().contains(where: { $0.isUppercase }) { return true }
        return symbol.count >= 2 && symbol.allSatisfy { $0.isUppercase }
    }

    /// - Input: путь-кандидат
    /// - Output: true для значимых расширений
    /// - What: расширение последнего компонента в белом списке
    /// - Dependencies: нет
    private static func isMeaningfulFile(_ path: String) -> Bool {
        let last = (path as NSString).lastPathComponent
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return false }
        let ext = String(last[last.index(after: dot)...]).lowercased()
        return meaningfulExtensions.contains(ext)
    }

    // MARK: - Сводки для лога стадий

    /// Короткая сводка запроса к графу для строки стадии в логе сборки.
    ///
    /// - Input: `bounded` и число файлов в индексе.
    /// - Output: одна строка со счётчиками и первыми сущностями.
    /// - What: показывает, что реально ищется, без дампа всего запроса.
    /// - Dependencies: нет.
    package static func graphRequestSummary(_ bounded: BoundedQuery, indexedFileCount: Int) -> String {
        "Запрос к графу: символы — \(sample(bounded.symbols, maxItems: 5)); "
            + "файлы — \(sample(bounded.files, maxItems: 5)); термины — \(bounded.terms.count); "
            + "в индексе файлов: \(indexedFileCount)"
    }

    /// Короткая сводка evidence-запроса (скиллы, файлы, планировщик, impact).
    ///
    /// - Input: `bounded`.
    /// - Output: одна строка со счётчиками и первыми сущностями.
    /// - What: общий формат для стадий, которым запрос нужен целиком.
    /// - Dependencies: нет.
    package static func evidenceRequestSummary(_ bounded: BoundedQuery) -> String {
        "Символы: \(sample(bounded.symbols)) · Файлы: \(sample(bounded.files)) · Термины: \(bounded.terms.count)"
    }

    /// Сводка запроса по сырому тексту хода (стадии без готового плана).
    ///
    /// - Input: `message` — полный текст хода.
    /// - Output: та же сводка, что у `evidenceRequestSummary`.
    /// - What: считает детерминированный план и ограничивает запрос.
    /// - Dependencies: `ContextQueryPlanner`, `bounded(message:plan:)`.
    package static func requestSummary(for message: String) -> String {
        evidenceRequestSummary(bounded(message: message, plan: ContextQueryPlanner.plan(for: message)))
    }

    /// - Input: список, максимум элементов
    /// - Output: строка-сэмпл со счётчиком хвоста
    /// - What: первые N через запятую плюс «(+N)»
    /// - Dependencies: нет
    private static func sample(_ values: [String], maxItems: Int = 8) -> String {
        guard !values.isEmpty else { return "нет" }
        var text = values.prefix(maxItems).joined(separator: ", ")
        if values.count > maxItems {
            text += " (+\(values.count - maxItems))"
        }
        return text
    }
}
