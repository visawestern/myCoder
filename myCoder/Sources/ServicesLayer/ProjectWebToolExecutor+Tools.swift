import Foundation

import MyCoderCore
import MyCoderStorage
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
        return services.evidence.withChecklistWrite {
            let current = loadTodoItems()
            guard let merged = Self.mergeTodos(baseline: baseline, current: current, proposed: normalized) else {
                return "error: concurrent changes to the same todo. Read the latest list via todo_read and retry."
            }
            if !current.isEmpty, (current as NSArray).isEqual(to: merged) {
                return "error: todo_write changed nothing. Do the next task instead of resubmitting this plan."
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
            services.evidence.synchronize(sessionID: evidenceKey, items: decision.accepted,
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
    package func approvalMessage(for call: WebToolCall, accessLevel current: AccessLevel? = nil) -> String {
        if let path = WebToolAccessGate.outOfProjectPath(for: call, projectRoot: projectRoot) {
            return "\(call.name) requires approval to access \(path), which is outside the project folder \(projectRoot); not executed. Ask the user to allow that folder, or work inside \(projectRoot)."
        }
        // П. 8.2: после внешнего чтения мутация ждёт пользователя на любом уровне.
        if let source = untrustedSources.firstSource, WebToolAccessGate.isMutating(call) {
            return "\(call.name) requires the user's approval: this turn read an external source (\(source)), so changes are not applied automatically; not executed. Tell the user what you intend to change and why."
        }
        let base = "\(call.name) requires approval (AccessLevel: \((current ?? accessLevel).rawValue)); not executed"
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
