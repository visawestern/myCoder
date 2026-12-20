import Foundation
import ImageIO

import MyCoderCore
import MyCoderStorage
extension Notification.Name {
    /// Браузерная сессия AntiBrowser реально пошла в работу: миниокно
    /// браузера (CHROMECAST) должно появиться сразу.
    package static let antiBrowserSessionDidStart = Notification.Name("MyCoderAntiBrowserSessionDidStart")
}

extension ProjectWebToolExecutor {
    // MARK: - Todo persistence (plan Раздел 12 — real tool ops, not stubs)

    /// Namespace table holding this session's checklist.
    ///
    /// Директива владельца 2026-12-13: `<project>/.mycoder/todos.json` больше
    /// не существует; чеклист — строки в основной базе. Проектный чат делит
    /// namespace проекта, чат без проекта изолирован по id сессии.
    /// - Input: нет (состояние исполнителя).
    /// - Output: имя таблицы чеклиста в основной БД.
    /// - What: проецирует проект/сессию в namespace-таблицу.
    /// - Dependencies: `ProjectTodoStore.tableName`
    package func todoTableName() -> String {
        ProjectTodoStore.tableName(
            projectPath: projectRoot,
            sessionID: sessionId,
            isProjectless: isProjectless
        )
    }

    /// Read the current checklist AND the active execution plan.
    /// The plan (spec decomposition) is the authoritative checklist: the user
    /// asked for the plan to be aliased into `todo_read`, so the assistant
    /// always sees the atomic tasks, their dependencies and their criteria.
    /// - Input: нет
    /// - Output: String
    /// - What: Read the current checklist AND the active execution plan. The plan (spec decomposition) is the authoritative checklist: the user asked for the plan to be aliased into `todo_read`, so the assistant always sees the atomic tasks, their dependencies and their criteria.
    /// - Dependencies: `PlanTodoBridge.planItems`, `PlanTodoBridge.mergedText`
    package func todoRead() -> String {
        let todos = loadTodoItems()
        let plan = PlanTodoBridge.planItems(projectPath: projectRoot)
        return PlanTodoBridge.mergedText(sessionTodos: todos, planItems: plan)
    }

    /// Raw todo items (bare array), shared by todo_read/todo_write and the
    /// granular task_create/list/update tools (Claude Code Task* parity).
    /// Corrupt or missing files read as empty — never a crash.
    /// - Input: нет
    /// - Output: [[String: Any]]
    /// - What: Raw todo items (bare array), shared by todo_read/todo_write and the granular task_create/list/update tools (Claude Code Task* parity). Corrupt or missing files read as empty — never a crash.
    /// - Dependencies: `ProjectTodoStore.loadItems`
    package func loadTodoItems() -> [[String: Any]] {
        ProjectTodoStore.loadItems(
            projectPath: projectRoot,
            sessionID: sessionId,
            isProjectless: isProjectless
        )
    }

    /// Пример корректного JSON для `todo_write`. Подставляется в сообщения об
    /// ошибках (U6), чтобы модель могла сразу исправить запрос.
    /// Вход: нет. Выход: строка-пример без перевода строки. Зависимости: нет.
    private static let todoWriteExample =
        "[{\"id\": \"1\", \"content\": \"сделать X\", \"status\": \"pending\"}]"

    /// Replace the todo list with the provided JSON array and persist it.
    /// Вход: `todosJson` — строка JSON (массив или {"todos": [...]}).
    /// Выход: "ok" или сообщение об ошибке с примером форматирования.
    /// Зависимости: `ProjectTodoStore`, `JSONSerialization`, `saveTodoItems`.
    /// - Input: `todosJson` — String
    /// - Output: String
    /// - What: Replace the todo list with the provided JSON array and persist it.
    /// - Dependencies: `JSONSerialization.jsonObject`, `JSON`
    package func todoWrite(todosJson: String) -> String {
        todoWrite(todosJson: todosJson, baseline: loadTodoItems().map(Self.evidenceItem(from:)))
    }

    /// - Input: JSON вызова и снимок чеклиста на момент начала обработки.
    /// - Output: результат проверки и записи либо описание конфликта.
    /// - What: разбирает JSON вне блокировки и сверяет снимок перед записью.
    /// - Dependencies: PlanEvidenceLedger, mergeTodos.
    func todoWrite(todosJson: String, baseline: [PlanEvidenceItem]) -> String {
        guard let data = todosJson.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return "error: invalid JSON — expected a JSON array of todo objects, например:\n"
                + Self.todoWriteExample
        }
        // Accept both a bare array and {"todos": [...]} wrapper.
        let todos: [[String: Any]]
        if let array = json as? [[String: Any]] {
            todos = array
        } else if let dict = json as? [String: Any],
                  let array = dict["todos"] as? [[String: Any]] {
            todos = array
        } else {
            return "error: expected a JSON array or {\"todos\": [...]} object, например:\n"
                + Self.todoWriteExample
        }
        // Validate + normalize each todo. Required: non-empty `id` and
        // `content`. `status` is normalized to pending/in_progress/completed
        // (model spellings accepted); a missing/unknown status becomes
        // `pending`. Model-sent status must not silently corrupt the list.
        var normalized: [[String: Any]] = []
        for item in todos {
            guard let id = item["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !id.contains(where: \.isNewline),
                  let content = item["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return "error: each todo must have non-empty 'id' and 'content' strings. "
                    + "status is optional (pending|in_progress|completed), e.g.\n" + Self.todoWriteExample
            }
            var entry = item
            entry["id"] = id
            entry["content"] = content
            entry["status"] = Self.normalizedTaskStatus(item["status"] as? String) ?? "pending"
            normalized.append(entry)
        }
        guard Set(normalized.compactMap { $0["id"] as? String }).count == normalized.count else {
            return "error: duplicate todo id"
        }
        return PlanEvidenceLedger.shared.withChecklistWrite {
            guard let merged = Self.mergeTodos(baseline: baseline, current: loadTodoItems(), proposed: normalized) else {
                return "error: concurrent changes to the same todo. Read the latest list via todo_read and retry."
            }
            return saveTodoItems(merged, operation: "todo_write")
        }
    }

    /// Persist validated todo items (bare array) through undo + history.
    /// Shared by todo_write and the granular task_* tools.
    /// - Input: пункты (id/content/status) и имя операции для истории.
    /// - Output: ok-строка (с объяснением отклонённых completed) или ошибка.
    /// - What: completed принимается только при доказанной работе с момента
    ///   in_progress; иначе статус возвращается в in_progress (книга, п. 1.5).
    /// - Dependencies: `PlanCompletionEvidenceLogic`, `PlanEvidenceLedger`,
    ///   `ProjectTodoStore`, `undoManager`.
    package func saveTodoItems(_ todos: [[String: Any]], operation: String) -> String {
        do {
            // Undo + история как у файловых правок (§4: чеклист живёт
            // таблицами БД, снимок — предыдущие элементы, не файл).
            let previous = loadTodoItems()
            let decision = completionDecision(
                previous: previous.map(Self.evidenceItem(from:)),
                proposed: todos.map(Self.evidenceItem(from:)))
            var finalTodos = todos
            for (index, item) in decision.accepted.enumerated() where index < finalTodos.count {
                finalTodos[index]["status"] = item.status
            }
            try ProjectTodoStore.saveItems(
                finalTodos,
                projectPath: projectRoot,
                sessionID: sessionId,
                isProjectless: isProjectless
            )
            let completed = completionNotes(key: evidenceKey, previous: previous.map(Self.evidenceItem(from:)),
                                            accepted: decision.accepted)
            PlanEvidenceLedger.shared.synchronize(sessionID: evidenceKey, items: decision.accepted,
                                                  checklistID: todoTableName())
            if let undoManager, let sessionId {
                let previousJSON = previous.isEmpty
                    ? nil
                    : try? JSONSerialization.data(withJSONObject: previous)
                try? undoManager.recordTodoChange(
                    sessionId: sessionId,
                    previousTodosJSON: previousJSON,
                    projectless: isProjectless
                )
                try? undoManager.db.recordRequestHistory(
                    sessionId: sessionId,
                    type: "file_edit",
                    payload: "{\"path\":\"todos:\(sessionId)\",\"operation\":\"\(operation)\"}"
                )
            }
            var message = "ok: saved \(finalTodos.count) todo\(finalTodos.count == 1 ? "" : "s")"
            if !decision.rejections.isEmpty {
                let rejections = decision.rejections.map {
                    PlanCompletionRejection(id: $0.id, title: $0.title.split(whereSeparator: \.isNewline).joined(separator: " "),
                                            reason: $0.reason)
                }
                message += "\n" + PlanCompletionEvidenceLogic.rejectionMessage(rejections)
            }
            for line in completed { message += "\n" + line }
            return message
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    /// - Input: один todo-словарь из модели (id/content/status).
    /// - Output: пункт для проверки доказательств.
    /// - What: недостающие поля получают безопасные значения по умолчанию.
    /// - Dependencies: `PlanEvidenceItem`.
    package static func evidenceItem(from raw: [String: Any]) -> PlanEvidenceItem {
        PlanEvidenceItem(
            id: raw["id"] as? String ?? "",
            title: raw["content"] as? String ?? "",
            status: raw["status"] as? String ?? "pending"
        )
    }

    // MARK: - Installed skill lookup (Claude Code Skill parity)

    /// List installed skill ids. Real filesystem read, never a stub.
    /// - Input: нет
    /// - Output: String
    /// - What: List installed skill ids. Real filesystem read, never a stub.
    /// - Dependencies: `MyCoderPaths.skillsDir`, `SKILL.md`
    package func skillList() -> String {
        let dir = MyCoderPaths.skillsDir(homeDirectory: homeDirectory)
        guard let entries = try? fileManager.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return "no installed skills (add them under ~/.mycoder/skills/<id>/SKILL.md)"
        }
        let ids = entries.filter { $0.hasDirectoryPath }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { $0 != "registry" }
            .sorted()
        guard !ids.isEmpty else {
            return "no installed skills (add them under ~/.mycoder/skills/<id>/SKILL.md)"
        }
        return "installed skills:\n" + ids.map { "- \($0)" }.joined(separator: "\n")
    }

    /// Return an installed skill's SKILL.md (bounded). Unknown names fail
    /// honestly with the installed list instead of hallucinating content.
    /// - Input: `name` — String
    /// - Output: String
    /// - What: Return an installed skill's SKILL.md (bounded). Unknown names fail honestly with the installed list instead of hallucinating content.
    /// - Dependencies: `MyCoderPaths.skillsDir`, `SKILL.md`
    package func skillRead(name: String) -> String {
        let dir = MyCoderPaths.skillsDir(homeDirectory: homeDirectory)
            .appendingPathComponent(name, isDirectory: true)
        let file = dir.appendingPathComponent("SKILL.md")
        guard let content = try? String(contentsOf: file, encoding: .utf8),
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "error: no installed skill named '\(name)'. \(skillList())"
        }
        return Self.boundedSkillText(content, name: name)
    }

    // MARK: - Web fetch (Claude Code WebFetch parity)

    /// Fetch a page as bounded plain text. http/https only; localhost allowed
    /// (the tool runs on the user's own machine under their approval policy).
    /// - Input: `urlString` — String, `limit` — Int?, `session` — URLSession
    /// - Output: String
    /// - What: Fetch a page as bounded plain text. http/https only; localhost allowed (the tool runs on the user's own machine under their approval policy).
    /// - Dependencies: `URLSession`, `URLRequest`, `User`, `Agent`, `Accept`, `HTTPURLResponse`
    package func fetchWebPage(urlString: String, limit: Int? = nil,
                      session: URLSession = .shared) async -> String {
        guard let url = Self.validatedFetchURL(urlString) else {
            return "error: invalid URL '\(urlString)' (http/https only)"
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("myCoder/1.0 (tool web_fetch)", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,text/plain,*/*", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return "error: no HTTP response from \(urlString)"
            }
            guard (200..<300).contains(http.statusCode) else {
                return "error: HTTP \(http.statusCode) from \(urlString)"
            }
            guard let html = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1) else {
                return "error: undecodable response body from \(urlString)"
            }
            let text = Self.stripHTMLToText(html)
            guard !text.isEmpty else {
                return "error: no readable text at \(urlString)"
            }
            return Self.truncateFetch(text, limit: limit)
        } catch {
            return "error: fetch failed for \(urlString): \(error.localizedDescription)"
        }
    }

    /// Advanced browser fetch through the AntiBrowser REST engine: navigate,
    /// optionally click a selector, then read (page text | selector text |
    /// JS expression) and optionally return a screenshot. Pure parts
    /// (planning/rendering) live in BrowserFetchTool.swift and are tested
    /// by BrowserFetchToolTests.
    /// - Input: `arguments` — [String: String]
    /// - Output: String
    /// - What: Advanced browser fetch through the AntiBrowser REST engine: navigate, optionally click a selector, then read (page text | selector text | JS expression) and optionally return a screenshot. Pure parts (planning/rendering) live in BrowserFetchTool.swift and are tested by BrowserFetchToolTests.
    /// - Dependencies: `BrowserFetchPlanner.parse`, `NotificationCenter.default`, `BrowserFetchRendering.render`
    package func fetchBrowserPage(arguments: [String: String], didCaptureImage: () -> Void = {}) async -> String {
        switch BrowserFetchPlanner.parse(arguments) {
        case .failure(let err):
            return err.message
        case .success(let plan):
            guard let bridge else {
                return "error: browser_fetch requires an active browser session (bridge not available)"
            }
            // Миниокно браузера появляется сразу, как только сессия реально
            // работает: картинка идёт через CHROMECAST, а ждать её показа до
            // конца вызова значит показывать пустоту (owner directive
            // 2026-12-03).
            NotificationCenter.default.post(name: .antiBrowserSessionDidStart, object: nil)
            do {
                try await bridge.navigate(to: plan.url)
                if let selector = plan.clickSelector {
                    try await bridge.click(selector: selector)
                }
                var mainText = ""
                var scriptResult: Any? = nil
                var didEvaluateScript = false
                if let script = plan.script {
                    scriptResult = try await bridge.evaluateJS(script)
                    didEvaluateScript = true
                } else if let selector = plan.readSelector {
                    mainText = try await bridge.readText(selector: selector)
                } else {
                    mainText = try await bridge.pageText()
                }
                var png: Data? = nil
                if plan.screenshot {
                    if let data = try? await bridge.screenshot(selector: nil),
                       let source = CGImageSourceCreateWithData(data as CFData, nil),
                       CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                       CGImageSourceCreateImageAtIndex(source, 0, nil) != nil {
                        png = data
                        didCaptureImage()
                    }
                }
                return BrowserFetchRendering.render(
                    text: mainText,
                    scriptResult: scriptResult,
                    includeScript: didEvaluateScript,
                    screenshotPNG: png,
                    limit: plan.limit
                )
            } catch {
                return "error: browser_fetch failed for \(plan.url): \(error.localizedDescription)"
            }
        }
    }

    /// http/https URLs only — no file:, ftp:, data:, javascript: schemes.
    /// - Input: `raw` — String
    /// - Output: URL?
    /// - What: http/https URLs only — no file:, ftp:, data:, javascript: schemes.
    /// - Dependencies: нет
    package static func validatedFetchURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            return nil
        }
        return url
    }

    /// Strip scripts/styles/tags to readable text. Pure and unit-tested;
    /// intentionally simple (block tags → newlines, entities decoded).
    /// - Input: `html` — String
    /// - Output: String
    /// - What: Strip scripts/styles/tags to readable text. Pure and unit-tested; intentionally simple (block tags → newlines, entities decoded).
    /// - Dependencies: `NSRegularExpression`
    package static func stripHTMLToText(_ html: String) -> String {
        var text = html
        for pattern in ["(?s)<script.*?</script>",
                        "(?s)<style.*?</style>",
                        "(?s)<!--.*?-->",
                        "(?s)<noscript.*?</noscript>"] {
            if let regex = try? NSRegularExpression(pattern: pattern,
                                                    options: [.caseInsensitive]) {
                text = regex.stringByReplacingMatches(
                    in: text,
                    range: NSRange(text.startIndex..., in: text),
                    withTemplate: " ")
            }
        }
        text = text.replacingOccurrences(of: "(?i)<\\s*br\\s*/?\\s*>",
                                         with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</\\s*(p|div|h[1-6]|li|tr|section|article|header|footer|blockquote)\\s*>",
                                         with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
            ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "),
        ]
        for (entity, char) in entities {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    /// Grep a single file (path pointed at a file, not a directory).
    /// Same `path:line: text` hit format as the directory scan.
    /// - Input: `pattern` — String, `displayPath` — String, `fileURL` — URL
    /// - Output: String
    /// - What: Grep a single file (path pointed at a file, not a directory). Same `path:line: text` hit format as the directory scan.
    /// - Dependencies: `NSRegularExpression`, `Truncated`
    package func grepFile(pattern: String, displayPath: String, fileURL: URL) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "error: bad regex" }
        guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return "error: cannot read \(displayPath)"
        }
        let hitLimit = 100
        var hits: [String] = []
        for (i, line) in content.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let s = String(line)
            if regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil {
                if hits.count >= hitLimit {
                    hits.append("⚠️ Truncated: showing first \(hitLimit) matches")
                    break
                }
                hits.append("\(displayPath):\(i + 1): \(s.trimmingCharacters(in: .whitespaces))")
            }
        }
        return hits.isEmpty ? "(no matches)" : hits.joined(separator: "\n")
    }

    /// - Input: regex-паттерн и каталог.
    /// - Output: строки совпадений `path:line: text` или текст ошибки.
    /// - What: сканирует файлы с лимитами, помечая усечение.
    /// - Dependencies: `ProjectFileScanner`, `NSRegularExpression`.
    package func grep(pattern: String, in dir: URL) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return "error: bad regex" }
        var hits: [String] = []
        let scanned = ProjectFileScanner.scan(root: dir.path)
        let fileLimit = 500
        let hitLimit = 100
        var filesScanned = 0
        var truncatedFiles = false
        var truncatedHits = false

        scanLoop: for rec in scanned {
            if filesScanned >= fileLimit { truncatedFiles = true; break }
            filesScanned += 1
            let fileURL = dir.appendingPathComponent(rec.path)
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            for (i, line) in content.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let s = String(line)
                if regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil {
                    // Round 29 R2: stop BEFORE exceeding the hit limit and warn,
                    // instead of silently returning a bare 100-line prefix.
                    if hits.count >= hitLimit { truncatedHits = true; break scanLoop }
                    hits.append("\(rec.path):\(i + 1): \(s.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        if hits.isEmpty {
            // Quality pass R29b: a bare "(no matches)" over a truncated scan
            // would hide the fact that files beyond the cap were never read.
            if truncatedFiles {
                return "(no matches)\n⚠️ Truncated: scanned \(fileLimit) of \(scanned.count) files"
            }
            return "(no matches)"
        }
        var result = hits.joined(separator: "\n")
        if truncatedFiles {
            result += "\n⚠️ Truncated: scanned \(fileLimit) of \(scanned.count) files"
        }
        if truncatedHits {
            result += "\n⚠️ Truncated: showing first \(hitLimit) matches"
        }
        return result
    }

    /// - Input: glob-паттерн и каталог.
    /// - Output: список путей или текст ошибки.
    /// - What: переводит glob в regex и обходит каталог.
    /// - Dependencies: `globToRegexPattern`, `fileManager`.
    package func glob(pattern: String, in dir: URL) -> String {
        guard let regexPattern = Self.globToRegexPattern(pattern),
              let regex = try? NSRegularExpression(pattern: regexPattern) else {
            return "error: invalid glob pattern"
        }
        // Standardize first: a scan root of "." produces a "/./"-suffixed
        // path, and on macOS the enumerator yields entries under the resolved
        // symlink target (/var → /private/var). Resolve BOTH sides so the
        // prefix comparison below cannot silently drop every entry.
        let stdDir = dir.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = stdDir.path
        let enumerator = fileManager.enumerator(at: stdDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        var matches: [String] = []
        var truncated = false
        let matchLimit = 500
        while let fileURL = enumerator?.nextObject() as? URL {
            // Round 29 R3: patterns are matched against the path relative to the
            // scan root (glob semantics), so `src/*.swift` and `**/*.swift`
            // work; previously only lastPathComponent was tested and every
            // pattern containing "/" answered "(no matches)".
            let fullPath = fileURL.resolvingSymlinksInPath().path
            guard fullPath.hasPrefix(rootPath + "/") else { continue }
            let relPath = String(fullPath.dropFirst(rootPath.count + 1))
            let range = NSRange(relPath.startIndex..., in: relPath)
            if regex.firstMatch(in: relPath, range: range) != nil {
                if matches.count >= matchLimit { truncated = true; break }
                matches.append(relPath)
            }
        }
        if matches.isEmpty { return "(no matches)" }
        var result = matches.sorted().joined(separator: "\n")
        if truncated {
            result += "\n⚠️ Truncated: showing first \(matchLimit) entries"
        }
        return result
    }

    /// Converts a glob pattern into an anchored regular expression string.
    /// `*` matches within one path segment (`[^/]*`), `**` spans segments
    /// (`.*/?`-style, consuming an adjacent `/`), `?` is `[^/]`, `[...]`
    /// classes pass through with glob's `!` negation translated to `^`, and
    /// everything else — including `/` and regex metacharacters — is escaped
    /// literally. Returns nil for invalid patterns (unterminated class).
    /// - Input: `pattern` — String
    /// - Output: String?
    /// - What: Converts a glob pattern into an anchored regular expression string. `*` matches within one path segment (`[^/]*`), `**` spans segments (`.*/?`-style, consuming an adjacent `/`), `?` is `[^/]`, `[...]` classes pass through with glob's `!` negation translated to `^`, and everything else — including `/` and regex metacharacters — is escaped literally. Returns nil for invalid patterns (unterminated class).
    /// - Dependencies: нет
    package static func globToRegexPattern(_ pattern: String) -> String? {
        guard !pattern.isEmpty else { return nil }
        var out = "^"
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "*":
                if i + 1 < chars.count && chars[i + 1] == "*" {
                    out += ".*"
                    i += 2
                    if i < chars.count && chars[i] == "/" { i += 1 }
                } else {
                    out += "[^/]*"
                    i += 1
                }
            case "?":
                out += "[^/]"
                i += 1
            case "[":
                var j = i + 1
                if j < chars.count && chars[j] == "!" { j += 1 }
                if j < chars.count && chars[j] == "]" { j += 1 }
                while j < chars.count && chars[j] != "]" { j += 1 }
                guard j < chars.count else { return nil }
                var cls = String(chars[(i + 1)..<j])
                if cls.hasPrefix("!") { cls = "^" + cls.dropFirst() }
                out += "[" + cls + "]"
                i = j + 1
            case "]":
                return nil
            default:
                if ".()+^$|{}\\".contains(c) { out += "\\" }
                out.append(c)
                i += 1
            }
        }
        return out + "$"
    }

    /// Message fed back to the model when the access gate blocks a tool.
    /// Includes the tool name and the level that is required, so the model can
    /// report the limitation honestly instead of silently skipping work.
    /// Live 2026-09-12 (last chat): a blocked `run_command` ended the task in
    /// a dead-end — the model had no read-only alternative to fall back on.
    /// The message now names the concrete fallback so the model can continue
    /// instead of stalling.
    ///
    /// Input: the blocked call. Output: model-facing refusal text.
    /// Dependencies: `WebToolAccessGate` (project boundary) and `accessLevel`.
    /// - Input: `call` — WebToolCall
    /// - Output: String
    /// - What: Message fed back to the model when the access gate blocks a tool. Includes the tool name and the level that is required, so the model can report the limitation honestly instead of silently skipping work. Live 2026-09-12 (last chat): a blocked `run_command` ended the task in a dead-end — the model had no read-only alternative to fall back on. The message now names the concrete fallback so the model can continue instead of stalling.
    /// - Dependencies: `WebToolCall`, `WebToolAccessGate.outOfProjectPath`, `Ask`, `WebToolAccessGate.isMutating`, `Tell`, `AccessLevel`
    package func approvalMessage(for call: WebToolCall) -> String {
        if let path = WebToolAccessGate.outOfProjectPath(for: call, projectRoot: projectRoot) {
            return "\(call.name) requires approval to access \(path), which is outside the project folder \(projectRoot); not executed. Ask the user to allow that folder, or work inside \(projectRoot)."
        }
        // П. 8.2: после внешнего чтения мутация ждёт пользователя на любом уровне.
        if let source = untrustedSources.firstSource, WebToolAccessGate.isMutating(call) {
            return "\(call.name) requires the user's approval: this turn read an external source (\(source)), so changes are not applied automatically; not executed. Tell the user what you intend to change and why."
        }
        let base = "\(call.name) requires approval (AccessLevel: \(accessLevel.rawValue)); not executed"
        guard WebEmulatedTool(rawValue: call.name) == .runCommand else { return base }
        return base + ". Read-only commands (cat, grep, head, tail, sed print, git log/diff/status, ls, wc) run WITHOUT approval — re-issue one of those instead, or page files with read_file offset/limit."
    }

    /// Digits-only sanitizer for numeric CLI options; falls back when the
    /// value contains no usable positive number. Bounded so a huge number
    /// cannot turn into an unbounded git query.
    /// - Input: `raw` — String, `fallback` — Int, `maxValue` — Int
    /// - Output: Int
    /// - What: Digits-only sanitizer for numeric CLI options; falls back when the value contains no usable positive number. Bounded so a huge number cannot turn into an unbounded git query.
    /// - Dependencies: нет
    package static func sanitizedNumber(_ raw: String, fallback: Int, maxValue: Int = 10_000) -> Int {
        let digits = raw.filter(\.isNumber)
        guard !digits.isEmpty, let n = Int(digits), n > 0 else { return fallback }
        return min(n, maxValue)
    }
}
