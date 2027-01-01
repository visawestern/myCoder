import Foundation
import MyCoderCore
import MyCoderServicesLogging

extension ProjectWebToolExecutor {
    var evidenceKey: String {
        let project = todoTableName()
        guard let sessionId, !sessionId.isEmpty else { return project }
        return project + ":" + sessionId
    }

    var planEvidenceKey: String { evidenceKey + ":spec" }

    /// Префикс строки результата о принятом completed: её видит модель, и
    /// она же уходит в консоль чата (книга, п. 1.5).
    static let completedEvidencePrefix = "completed with evidence:"

    /// - Input: исходный список, текущее состояние хранилища и новая полная версия.
    /// - Output: объединённый список либо nil при конфликте в одном пункте.
    /// - What: сохраняет параллельные добавления, удаления и правки соседних
    ///   пунктов. Обычный последовательный todo_write заменяет список целиком.
    /// - Dependencies: PlanEvidenceItem, evidenceItem.
    static func mergeTodos(baseline: [PlanEvidenceItem], current: [[String: Any]],
                           proposed: [[String: Any]]) -> [[String: Any]]? {
        let initial = Dictionary(baseline.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let live = Dictionary(current.map { (evidenceItem(from: $0).id, $0) }, uniquingKeysWith: { first, _ in first })
        var merged: [[String: Any]] = []
        var seen = Set<String>()
        for row in proposed {
            let item = evidenceItem(from: row)
            let original = initial[item.id]
            let latest = live[item.id].map(evidenceItem(from:))
            seen.insert(item.id)
            if original == latest || latest == item {
                merged.append(row)
            } else if original == item {
                if let updated = live[item.id] { merged.append(updated) }
            } else {
                return nil
            }
        }
        for row in current {
            let item = evidenceItem(from: row)
            guard !seen.contains(item.id) else { continue }
            // Пропущен в полной замене, но был добавлен или обновлён после снимка.
            if initial[item.id] != item { merged.append(row) }
        }
        return merged
    }

    /// - Input: активные до начала вызова пункты, инструмент и его фактический результат.
    /// - Output: нет.
    /// - What: сохраняет подтверждение только после успешного действия и строки
    ///   в консоли. Для правок чек-листа в консоль идут и отказы, и каждое
    ///   принятое completed с инструментами, которые его подтвердили.
    ///   В журнал не попадают аргументы, содержимое файлов и команды.
    /// - Dependencies: PlanWorkMatch, PlanEvidenceLedger, ChatConsoleLog.
    func recordPlanEvidence(windows: [PlanEvidenceLedger.Window], tool: WebEmulatedTool,
                            call: WebToolCall, result: String, screenshot: Bool) async {
        if tool == .todoWrite || tool == .taskCreate || tool == .taskUpdate {
            let lines = result.split(separator: "\n")
            if result.contains("NOT completed") || result.contains("no evidence") {
                let refusal = lines.filter { !$0.hasPrefix(Self.completedEvidencePrefix) }
                await recordConsole(refusal.joined(separator: "\n"))
            }
            guard result.hasPrefix("ok:"), tool != .taskCreate else { return }
            for line in lines where line.hasPrefix(Self.completedEvidencePrefix) {
                await recordConsole(String(line))
            }
            return
        }
        guard !Task.isCancelled, !windows.isEmpty,
              let work = PlanWorkMatch(tool: tool, arguments: call.arguments, result: result, screenshot: screenshot),
              let window = work.uniqueTarget(in: windows) else { return }
        if tool == .browserFetch, await browserSubstepRefusal() != nil { return }
        await recordConsole("todo \(window.itemID) · \(tool.rawValue) · ok")
        if tool == .browserFetch, await browserSubstepRefusal() != nil { return }
        let ledger = services.evidence
        let key = ledger.windows(sessionID: planEvidenceKey).contains(window) ? planEvidenceKey : evidenceKey
        ledger.record(sessionID: key, window: window, tool: tool.rawValue, hasScreenshot: screenshot)
    }

    /// - Input: ключ доказательств, пункты до правки и принятые после неё.
    /// - Output: по строке на каждый пункт, который эта правка перевела в
    ///   completed, с инструментами, подтвердившими работу.
    /// - What: вызывается до синхронизации реестра — после неё окно
    ///   закрытого пункта и его вызовы удаляются.
    /// - Dependencies: PlanEvidenceLedger.evidenceTools.
    func completionNotes(key: String, previous: [PlanEvidenceItem], accepted: [PlanEvidenceItem]) -> [String] {
        let before = Dictionary(previous.map { ($0.id, $0.status) }, uniquingKeysWith: { first, _ in first })
        return accepted.filter { $0.status == "completed" && before[$0.id] != "completed" }.map { item in
            let tools = services.evidence.evidenceTools(sessionID: key, todoID: item.id, title: item.title)
            let title = item.title.split(whereSeparator: \.isNewline).joined(separator: " ")
            return "\(Self.completedEvidencePrefix) todo \(item.id) \"\(title)\" (\(tools.joined(separator: ", ")))"
        }
    }

    /// - Input: заголовки и статусы до и после команды.
    /// - Output: решение хоста по каждому запрошенному завершению.
    /// - What: сопоставляет идентификатор и название с активным окном.
    /// - Dependencies: PlanCompletionEvidenceLogic, PlanEvidenceLedger.
    func completionDecision(previous: [PlanEvidenceItem], proposed: [PlanEvidenceItem]) -> PlanCompletionDecision {
        let ledger = services.evidence
        let key = evidenceKey
        var evidence = Set<String>()
        var screenshots = Set<String>()
        for item in proposed where item.status == "completed" {
            let needsImage = PlanCompletionEvidenceLogic.requiresBrowserScreenshot(title: item.title)
            guard ledger.hasEvidence(sessionID: key, todoID: item.id, title: item.title,
                                     screenshot: needsImage) else { continue }
            evidence.insert(item.id)
            if needsImage { screenshots.insert(item.id) }
        }
        return PlanCompletionEvidenceLogic.decide(
            previous: previous, proposed: proposed, evidencedIDs: evidence, browserScreenshotIDs: screenshots)
    }
}

/// Не доверяет переданному моделью признаку «сделано». При равенстве
/// кандидатов не отдаёт общий результат произвольному пункту.
struct PlanWorkMatch {
    private enum Kind {
        case mutation, inspection, command, browser
    }

    private let kind: Kind
    private let target: String
    private let screenshot: Bool

    /// - Input: канонический вызов и необёрнутый вывод инструмента.
    /// - Output: вид работы и объект или nil для неподтверждённого результата.
    /// - What: отвергает фоновые запуски, отказы, ошибки и служебные операции.
    /// - Dependencies: формат BackgroundCommandLogic.renderResult.
    init?(tool: WebEmulatedTool, arguments: [String: String], result: String, screenshot: Bool) {
        guard !result.prefix(6).lowercased().hasPrefix("error:") else { return nil }
        self.screenshot = screenshot
        switch tool {
        case .writeFile, .appendFile, .editFile:
            guard result.hasPrefix("ok:") else { return nil }
            kind = .mutation
            target = arguments["path"] ?? ""
        case .readFile, .listDir, .readSymbol, .lsp, .codeSearch, .grep, .glob, .webFetch, .webSearch:
            kind = .inspection
            target = ["path", "query", "pattern", "name", "url"].compactMap { arguments[$0] }.joined(separator: " ")
        case .runCommand:
            guard result.hasSuffix("\n(exit 0)") else { return nil }
            kind = .command
            target = arguments["command"] ?? ""
        case .browserFetch:
            kind = .browser
            target = arguments["url"] ?? ""
        default:
            return nil
        }
    }

    /// - Input: открытые до начала вызова пункты.
    /// - Output: единственный наиболее конкретный адресат.
    /// - What: точный путь важнее совпадения темы, тема важнее общего вида работы.
    /// - Dependencies: score.
    func uniqueTarget(in windows: [PlanEvidenceLedger.Window]) -> PlanEvidenceLedger.Window? {
        var best = 0
        var chosen: PlanEvidenceLedger.Window?
        for window in windows {
            let value = score(title: window.title)
            if value > best {
                best = value
                chosen = window
            } else if value == best {
                chosen = nil
            }
        }
        return chosen
    }

    /// - Input: текст пользователя или модели, нужен ли исходный регистр.
    /// - Output: предметные слова без разделителей.
    /// - What: сохраняет имена файлов и компоненты относительного пути.
    /// - Dependencies: String.
    private func terms(_ text: String, caseSensitive: Bool = false) -> [String] {
        let value = caseSensitive ? text : text.lowercased()
        return value.split { !$0.isLetter && !$0.isNumber && !"./_-".contains($0) }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
    }

    /// - Input: заголовок открытого пункта.
    /// - Output: 0 для нерелевантного вызова, иначе степень конкретности.
    /// - What: проверяет тип операции, затем явный путь или тему. Для действий
    ///   без явной цели разрешает только однозначные общие пункты.
    /// - Dependencies: PlanCompletionEvidenceLogic, terms.
    private func score(title: String) -> Int {
        let words = terms(title)
        let destination = terms(target)
        let mutations = ["write", "create", "fix", "edit", "add", "update", "implement", "append",
                         "исправ", "созда", "напис", "запис", "добав", "измен", "обнов", "реализ"]
        let inspections = ["read", "search", "research", "inspect", "review", "find", "list",
                           "прочит", "найти", "изуч", "исслед", "поиск", "список", "посмотр"]
        let commands = ["run", "execute", "запуст", "выполн", "прогна"]
        let verbs = mutations + inspections + commands
        let skip: Set<String> = ["the", "and", "file", "files", "for", "файл", "файла", "файлы", "для"]
        let browserCheck = PlanCompletionEvidenceLogic.requiresBrowserScreenshot(title: title)
        if browserCheck {
            guard kind == .browser, screenshot else { return 0 }
        } else if words.contains(where: { word in mutations.contains { word.hasPrefix($0) } }) {
            guard kind == .mutation else { return 0 }
        } else if words.contains(where: { word in inspections.contains { word.hasPrefix($0) } }) {
            guard kind == .inspection || kind == .browser else { return 0 }
        } else if words.contains(where: { word in commands.contains { word.hasPrefix($0) } }) {
            guard kind == .command else { return 0 }
        }
        // A case-sensitive checkout can legitimately contain both paths.
        // Match mutation targets literally; keep the natural-language verbs
        // and other evidence heuristics case-insensitive.
        let pathWords = kind == .mutation ? terms(title, caseSensitive: true) : words
        let paths = pathWords.filter { $0.contains(".") || $0.contains("/") }
        if !paths.isEmpty {
            let pathDestination = kind == .mutation ? terms(target, caseSensitive: true) : destination
            let match = paths.contains { path in
                pathDestination.contains { $0 == path || $0.hasSuffix("/" + path) }
            }
            return match ? 3 : 0
        }
        if browserCheck { return 2 }
        let subjects = words.filter { word in
            word.count >= 3 && !skip.contains(word) && !verbs.contains { word.hasPrefix($0) }
        }
        if subjects.isEmpty {
            return words.contains { word in verbs.contains { word.hasPrefix($0) } } ? 1 : 0
        }
        let match = subjects.contains { word in
            let stem = word == "tests" || word.hasPrefix("тест") ? "test" : word
            return destination.contains { $0.contains(stem) || $0.contains(word) }
        }
        return match ? 2 : 0
    }
}
