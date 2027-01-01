import Foundation

import MyCoderCore
import MyCoderStorage
/// Гранулярные task-инструменты чеклиста (Claude Code TaskCreate/List/Update
/// parity) и правка пункта плана исполнения.
///
/// Вынесено из `ProjectWebToolExecutor+Tools.swift`, чтобы файл не превышал
/// лимит строк; тип расширяется тем же extension.
extension ProjectWebToolExecutor {

    // MARK: - Granular task tools (Claude Code TaskCreate/List/Update parity)

    /// Valid task statuses. Common model spellings are normalized.
    /// - Input: сырой статус от модели (любой регистр, дефисы).
    /// - Output: pending/in_progress/completed или nil.
    /// - What: единый словарь статусов для all task-инструментов.
    /// - Dependencies: нет.
    package static func normalizedTaskStatus(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        switch raw {
        case "pending", "todo", "open", "new":
            return "pending"
        case "in_progress", "in-progress", "inprogress", "active", "doing", "started":
            return "in_progress"
        case "completed", "complete", "done", "finished", "closed":
            return "completed"
        default:
            return nil
        }
    }

    /// - Input: текст задачи и необязательный статус.
    /// - Output: ok-строка с id и фактическим статусом или ошибка.
    /// - What: создаёт пункт чеклиста; completed проходит через проверку
    ///   доказательств (п. 1.5).
    /// - Dependencies: `saveTodoItems`, `normalizedTaskStatus`.
    package func taskCreate(content: String, status: String?) -> String {
        let resolved: String
        if let s = status, !s.isEmpty {
            guard let normalized = Self.normalizedTaskStatus(s) else {
                return "error: unknown status '\(s)' (use pending, in_progress, or completed)"
            }
            resolved = normalized
        } else {
            resolved = "pending"
        }
        return services.evidence.withChecklistWrite {
            createTaskItem(content: content, resolved: resolved)
        }
    }

    /// - Input: название и нормализованный статус.
    /// - Output: фактический статус после проверки.
    /// - What: выполняет добавление одной атомарной операцией со списком.
    /// - Dependencies: saveTodoItems, loadTodoItems.
    private func createTaskItem(content: String, resolved: String) -> String {
        var todos = loadTodoItems()
        let id = UUID().uuidString.prefix(8).lowercased()
        todos.append(["id": String(id), "content": content, "status": resolved])
        let result = saveTodoItems(todos, operation: "task_create")
        guard result.hasPrefix("ok") else { return result }
        let savedStatus = loadTodoItems()
            .first { ($0["id"] as? String) == String(id) }?["status"] as? String ?? resolved
        let summary = "ok: created task \(id) [\(savedStatus)]: \(content)"
        return resolved == "completed" && savedStatus != resolved ? summary + "\n" + result : summary
    }

    /// - Input: id задачи, новый текст и/или статус.
    /// - Output: ok-строка с фактическим статусом после сохранения или ошибка.
    /// - What: обновляет пункт чеклиста или пункт плана исполнения; completed
    ///   без доказательств работы возвращается в in_progress (п. 1.5).
    /// - Dependencies: `loadTodoItems`, `saveTodoItems`, `updatePlanItem`.
    package func taskUpdate(id: String, content: String?, status: String?) -> String {
        services.evidence.withChecklistWrite {
            updateTaskItem(id: id, content: content, status: status)
        }
    }

    /// - Input: идентификатор, новое название и статус.
    /// - Output: фактический статус или отказ.
    /// - What: находит и обновляет задачу внутри блокировки всей операции.
    /// - Dependencies: saveTodoItems, updatePlanItem.
    private func updateTaskItem(id: String, content: String?, status: String?) -> String {
        var todos = loadTodoItems()
        guard let idx = todos.firstIndex(where: { ($0["id"] as? String) == id }) else {
            // The id may address a task of the execution plan (the plan is
            // aliased into the todo tools) — move that one instead.
            if let planResult = updatePlanItem(id: id, status: status) {
                return planResult
            }
            return "error: no task with id '\(id)' — use task_list or todo_read to see ids"
        }
        let original = todos[idx]
        if let content, !content.isEmpty {
            todos[idx]["content"] = content
        }
        if let s = status, !s.isEmpty {
            guard let normalized = Self.normalizedTaskStatus(s) else {
                return "error: unknown status '\(s)' (use pending, in_progress, or completed)"
            }
            todos[idx]["status"] = normalized
        }
        if original["status"] as? String == todos[idx]["status"] as? String,
           original["content"] as? String == todos[idx]["content"] as? String {
            return "error: task_update changed nothing. Do not repeat it. Perform the next concrete action or report the blocker."
        }
        let result = saveTodoItems(todos, operation: "task_update")
        guard result.hasPrefix("ok") else { return result }
        let saved = loadTodoItems().first { ($0["id"] as? String) == id } ?? todos[idx]
        let savedStatus = (saved["status"] as? String) ?? "pending"
        let savedContent = ((saved["content"] as? String) ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        var message = "ok: updated task \(id) [\(savedStatus)]: \(savedContent)"
        if result.contains("NOT completed") {
            // Честно: completed отклонён хостом (п. 1.5), а не сохранён.
            message = "error: task \(id) stays [\(savedStatus)]: no evidence of work since in_progress. "
                + "Do the work (read/write/search/run), then mark it completed.\n" + message
        }
        // Строка о принятом completed уходит в консоль (книга, п. 1.5).
        let notes = result.split(separator: "\n").filter { $0.hasPrefix(Self.completedEvidencePrefix) }
        return ([message] + notes.map(String.init)).joined(separator: "\n")
    }

    /// Move a task of the execution plan (status only — the plan's text is
    /// owned by the planner). Returns nil when the id is not a plan task.
    /// - Input: id пункта и новый статус (nil/пусто — нечего менять).
    /// - Output: ok/error-строка или nil, если id не из плана.
    /// - What: обновляет статус узла плана в БД проекта.
    /// - Dependencies: `ProjectDatabaseManager`, `planStatus(for:)`.
    package func updatePlanItem(id: String, status: String?) -> String? {
        guard let status, !status.isEmpty else { return nil }
        guard let database = try? ProjectDatabaseManager.manager(forProjectPath: projectRoot) else {
            return nil
        }
        let store = database.makeSpecStore()
        let projectID = ProjectIdentityLogic.projectID(for: projectRoot)
        guard let revision = try? store.latestRevision(projectID: projectID) else { return nil }
        let nodes = (try? store.nodes(revisionID: revision.id)) ?? []
        guard let node = nodes.first(where: { $0.externalKey == id }) else { return nil }
        let planStatus = Self.planStatus(for: status)
        guard node.status != planStatus else {
            return "error: task_update changed nothing. Read the current plan and proceed with the next action."
        }
        let ledger = services.evidence
        let item = PlanEvidenceItem(id: id, title: node.title, status: "in_progress")
        if planStatus == "done", node.status != "done" {
            let needsImage = PlanCompletionEvidenceLogic.requiresBrowserScreenshot(title: node.title)
            guard node.status == "running",
                  ledger.hasEvidence(sessionID: planEvidenceKey, todoID: id, title: node.title,
                                     screenshot: needsImage) else {
                if node.status == "running" {
                    ledger.synchronize(sessionID: planEvidenceKey, items: [item], checklistID: projectID + ":spec")
                }
                return "error: task \(id) NOT completed: no evidence of work. Start it and perform the matching action."
            }
        }
        // The plan runs one task at a time: only the next runnable task may
        // be started (same rule the spec wizard enforces).
        if planStatus == "running" {
            let edges = (try? store.edges(revisionID: revision.id)) ?? []
            let next = SpecNodeExecutionLogic.nextRunnableNode(nodes: nodes, edges: edges)
            guard next?.id == node.id else {
                let nextKey = next?.externalKey ?? "none"
                return "error: task \(id) is not the next runnable task (next: \(nextKey)) — finish or skip the current task first"
            }
        }
        // Строку о принятом «done» собираем до синхронизации: после неё
        // окно задачи и подтвердившие вызовы удаляются (книга, п. 1.5).
        let completed = planStatus == "done" && node.status != "done"
            ? completionNotes(key: planEvidenceKey, previous: [item],
                              accepted: [PlanEvidenceItem(id: id, title: node.title, status: "completed")])
            : []
        guard (try? store.updateNodeStatus(nodeID: node.id, status: planStatus, updatedAt: Int64(Date().timeIntervalSince1970))) == true else {
            return "error: could not update plan task \(id)"
        }
        ledger.synchronize(sessionID: planEvidenceKey, items: planStatus == "running" ? [item] : [],
                           checklistID: projectID + ":spec")
        let title = node.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        return (["ok: updated plan task \(id) [\(planStatus)]: \(title)"] + completed).joined(separator: "\n")
    }

    /// Todo status vocabulary → plan status vocabulary.
    /// - Input: статус чеклиста.
    /// - Output: статус плана (done/in_progress/waiting…).
    /// - What: переводит словарь todo в словарь шагов плана.
    /// - Dependencies: нет.
    package static func planStatus(for status: String) -> String {
        switch status.lowercased() {
        case "completed", "complete", "done":
            return "done"
        case "in_progress", "in-progress", "inprogress", "active":
            return "running"
        default:
            return "pending"
        }
    }
}
