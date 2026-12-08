import Foundation

/// Маршрутизация виртуальной plan-папки (`plan://...`) внутри исполнителя
/// инструментов (owner 2026-12-08).
///
/// Виртуальные файлы живут в `PlanWorkspaceStore` у конкретного чата:
/// write/edit/read/list/grep/glob работают только с памятью процесса.
/// На диск ничего не пишется, undo/request_history не ведутся, а shell
/// такие пути не видит (run_command с `plan://` отклоняется раньше).
enum PlanPathResolution {
    case ok(String)
    case failure(String)
}

extension ProjectWebToolExecutor {

    /// Ключ виртуального воркспейса. Для чатов с id это id чата; executor
    /// без сессии (тесты, служебные запуски) изолируется по корню проекта.
    var planWorkspaceSessionID: String {
        sessionId ?? "root:\(projectRoot)"
    }

    /// Относительный путь внутри plan:// или текст ошибки для модели.
    /// - Input: plan:// path.
    /// - Output: PlanPathResolution.ok(relative) or .failure(model-facing error).
    /// - What: validates and normalizes the virtual path, rejecting root escapes.
    /// - Dependencies: PlanWorkspacePath.
    func planRelativePath(_ path: String) -> PlanPathResolution {
        guard let rel = PlanWorkspacePath.relativePath(from: path) else {
            return .failure("error: invalid plan workspace path \(path): escapes the virtual plan folder root")
        }
        return .ok(rel)
    }

    /// - Input: plan:// path and tool arguments (offset/limit).
    /// - Output: file content (windowed when offset/limit given) or error text.
    /// - What: reads from the chat's in-memory plan workspace, never from disk.
    /// - Dependencies: PlanWorkspaceStore, windowedRead.
    func readVirtualPlanFile(_ path: String, arguments: [String: String]) async -> String {
        switch planRelativePath(path) {
        case .failure(let message):
            return message
        case .ok(let rel):
            guard !rel.isEmpty else {
                return "error: \(path) is the virtual plan folder itself; use list_dir to see its files"
            }
            do {
                let content = try await PlanWorkspaceStore.shared.read(
                    sessionID: planWorkspaceSessionID, relativePath: rel)
                let windowed = arguments["offset"] != nil || arguments["limit"] != nil
                guard windowed else { return content }
                let offset = arguments["offset"].flatMap { Int($0.filter(\.isNumber)) } ?? 1
                let limit = arguments["limit"].flatMap { Int($0.filter(\.isNumber)) }
                return Self.windowedRead(content, path: path, offset: offset, limit: limit)
            } catch let error as PlanWorkspaceError {
                return "error: \(error.message)"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        }
    }

    /// - Input: plan:// path and full content.
    /// - Output: ok text stating memory-only storage, or error text.
    /// - What: stores the virtual file in this chat's memory workspace with caps enforced.
    /// - Dependencies: PlanWorkspaceStore.
    func writeVirtualPlanFile(_ path: String, content: String) async -> String {
        switch planRelativePath(path) {
        case .failure(let message):
            return message
        case .ok(let rel):
            guard !rel.isEmpty else {
                return "error: \(path) is the virtual plan folder itself; name a file inside it"
            }
            do {
                let count = try await PlanWorkspaceStore.shared.write(
                    sessionID: planWorkspaceSessionID, relativePath: rel, content: content)
                return "ok: wrote \(path) (\(count) chars, memory only — virtual plan workspace, not on disk)"
            } catch let error as PlanWorkspaceError {
                return "error: \(error.message)"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        }
    }

    /// - Input: plan:// path, old and new text.
    /// - Output: ok text or specific edit error text.
    /// - What: exact-unique replacement inside the memory workspace.
    /// - Dependencies: PlanWorkspaceStore.
    func editVirtualPlanFile(_ path: String, old: String, new: String) async -> String {
        switch planRelativePath(path) {
        case .failure(let message):
            return message
        case .ok(let rel):
            guard !rel.isEmpty else {
                return "error: \(path) is the virtual plan folder itself; name a file inside it"
            }
            do {
                _ = try await PlanWorkspaceStore.shared.edit(
                    sessionID: planWorkspaceSessionID, relativePath: rel, old: old, new: new)
                return "ok: edited \(path) (memory only — virtual plan workspace, not on disk)"
            } catch let error as PlanWorkspaceError {
                return "error: \(error.message)"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        }
    }

    /// - Input: plan:// folder path.
    /// - Output: newline-joined child names or error text.
    /// - What: lists immediate children of the virtual folder for this chat.
    /// - Dependencies: PlanWorkspaceStore.children.
    func listVirtualPlan(_ path: String) async -> String {
        switch planRelativePath(path) {
        case .failure(let message):
            return message
        case .ok(let rel):
            let children = await PlanWorkspaceStore.shared.children(
                sessionID: planWorkspaceSessionID, prefix: rel)
            guard !children.isEmpty else {
                return "error: cannot list \(path): no virtual plan files there"
            }
            return children.joined(separator: "\n")
        }
    }

    /// - Input: plan:// folder path and regex pattern.
    /// - Output: hit lines or error text.
    /// - What: searches only this chat's virtual files.
    /// - Dependencies: PlanWorkspaceStore.grep.
    func grepVirtualPlan(_ path: String, pattern: String) async -> String {
        switch planRelativePath(path) {
        case .failure(let message):
            return message
        case .ok(let rel):
            do {
                return try await PlanWorkspaceStore.shared.grep(
                    sessionID: planWorkspaceSessionID, prefix: rel, pattern: pattern)
            } catch let error as PlanWorkspaceError {
                return "error: \(error.message)"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        }
    }

    /// - Input: plan:// folder path and glob pattern.
    /// - Output: matching relative paths or error text.
    /// - What: matches this chat's virtual file paths against the glob.
    /// - Dependencies: PlanWorkspaceStore.list, globToRegexPattern.
    func globVirtualPlan(_ path: String, pattern: String) async -> String {
        switch planRelativePath(path) {
        case .failure(let message):
            return message
        case .ok(let rel):
            guard let regexPattern = Self.globToRegexPattern(pattern),
                  let regex = try? NSRegularExpression(pattern: regexPattern) else {
                return "error: invalid glob pattern"
            }
            let files = await PlanWorkspaceStore.shared.list(
                sessionID: planWorkspaceSessionID, prefix: rel)
            let hits = files.filter {
                regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil
            }
            return hits.isEmpty ? "(no matches)" : hits.joined(separator: "\n")
        }
    }
}
