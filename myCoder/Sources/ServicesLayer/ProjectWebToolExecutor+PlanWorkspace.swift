import Foundation

import MyCoderCore
import MyCoderStorage
/// Маршрутизация виртуальной plan-папки (`plan://...`) внутри исполнителя
/// инструментов (owner 2026-12-08).
///
/// Виртуальные файлы живут в `PlanWorkspaceStore` у конкретного чата:
/// write/edit/read/list/grep/glob работают только с памятью процесса.
/// На диск ничего не пишется, undo/request_history не ведутся, а shell
/// такие пути не видит (run_command с `plan://` отклоняется раньше).
package enum PlanPathResolution {
    case ok(String)
    case failure(String)
}

extension ProjectWebToolExecutor {

    /// Ключ виртуального воркспейса. Для чатов с id это id чата; executor
    /// без сессии (тесты, служебные запуски) изолируется по корню проекта.
    package var planWorkspaceSessionID: String {
        sessionId ?? "root:\(projectRoot)"
    }

    /// Относительный путь внутри plan:// или текст ошибки для модели.
    /// - Input: plan:// path.
    /// - Output: PlanPathResolution.ok(relative) or .failure(model-facing error).
    /// - What: validates and normalizes the virtual path, rejecting root escapes.
    /// - Dependencies: PlanWorkspacePath.
    package func planRelativePath(_ path: String) -> PlanPathResolution {
        guard let rel = PlanWorkspacePath.relativePath(from: path) else {
            return .failure("error: invalid plan workspace path \(path): escapes the virtual plan folder root")
        }
        return .ok(rel)
    }

    /// - Input: plan:// path and tool arguments (offset/limit).
    /// - Output: file content (windowed when offset/limit given) or error text.
    /// - What: reads from the chat's in-memory plan workspace, never from disk.
    /// - Dependencies: PlanWorkspaceStore, windowedRead.
    package func readVirtualPlanFile(_ path: String, arguments: [String: String]) async -> String {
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
    package func writeVirtualPlanFile(_ path: String, content: String) async -> String {
        switch planRelativePath(path) {
        case .failure(let message):
            return message
        case .ok(let rel):
            return await writeVirtualPlanRelative(rel, displayPath: path, content: content)
        }
    }

    /// - Input: normalized relative path, display path for the result, content.
    /// - Output: ok text stating memory-only storage, or error text.
    /// - What: shared store write behind both explicit plan:// and plan-mode redirected writes.
    /// - Dependencies: `PlanWorkspaceStore`.
    package func writeVirtualPlanRelative(_ rel: String, displayPath: String, content: String) async -> String {
        guard !rel.isEmpty else {
            return "error: \(displayPath) is the virtual plan folder itself; name a file inside it"
        }
        do {
            let count = try await PlanWorkspaceStore.shared.write(
                sessionID: planWorkspaceSessionID, relativePath: rel, content: content)
            return "ok: wrote \(displayPath) (\(count) chars, memory only — virtual plan workspace, not on disk)"
        } catch let error as PlanWorkspaceError {
            return "error: \(error.message)"
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    /// - Input: plan:// path, old and new text.
    /// - Output: ok text or specific edit error text.
    /// - What: exact-unique replacement inside the memory workspace.
    /// - Dependencies: PlanWorkspaceStore.
    package func editVirtualPlanFile(_ path: String, old: String, new: String) async -> String {
        switch planRelativePath(path) {
        case .failure(let message):
            return message
        case .ok(let rel):
            return await editVirtualPlanRelative(rel, displayPath: path, old: old, new: new)
        }
    }

    /// - Input: normalized relative path, display path, old and new text.
    /// - Output: ok text or a specific edit error.
    /// - What: shared exact-unique store edit behind explicit and redirected writes.
    /// - Dependencies: `PlanWorkspaceStore`.
    package func editVirtualPlanRelative(_ rel: String, displayPath: String, old: String, new: String) async -> String {
        guard !rel.isEmpty else {
            return "error: \(displayPath) is the virtual plan folder itself; name a file inside it"
        }
        do {
            _ = try await PlanWorkspaceStore.shared.edit(
                sessionID: planWorkspaceSessionID, relativePath: rel, old: old, new: new)
            return "ok: edited \(displayPath) (memory only — virtual plan workspace, not on disk)"
        } catch let error as PlanWorkspaceError {
            return "error: \(error.message)"
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    /// - Input: plan:// folder path.
    /// - Output: newline-joined child names or error text.
    /// - What: lists immediate children of the virtual folder for this chat.
    /// - Dependencies: PlanWorkspaceStore.children.
    package func listVirtualPlan(_ path: String) async -> String {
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
    package func grepVirtualPlan(_ path: String, pattern: String) async -> String {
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
    package func globVirtualPlan(_ path: String, pattern: String) async -> String {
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

    /// - Input: model path (relative, absolute-inside-project, or plan://).
    /// - Output: normalized virtual relative path, or nil when unmappable.
    /// - What: maps ordinary model paths onto the chat's virtual workspace for plan-mode redirection; absolute paths outside the project and root escapes are unmappable.
    /// - Dependencies: `PlanWorkspacePath`, `WebToolProtocolEmulator.resolvedPath`.
    package func redirectRelativePath(for path: String) -> String? {
        if PlanWorkspacePath.isVirtual(path) {
            return PlanWorkspacePath.relativePath(from: path)
        }
        if path.hasPrefix("/") {
            let root = WebToolProtocolEmulator.resolvedPath(projectRoot)
            let standardized = (path as NSString).standardizingPath
            guard standardized == root || standardized.hasPrefix(root + "/") else { return nil }
            let rel = standardized == root ? "" : String(standardized.dropFirst(root.count + 1))
            return PlanWorkspacePath.relativePath(from: PlanWorkspacePath.scheme + rel)
        }
        return PlanWorkspacePath.relativePath(from: PlanWorkspacePath.scheme + path)
    }

    /// - Input: model path and full content for a redirected plan-mode write.
    /// - Output: ok text naming the model path, or a blocked/invalid error.
    /// - What: stores content in this chat's memory workspace under the mapped relative path; never touches disk.
    /// - Dependencies: `PlanWorkspaceStore`.
    package func writePlanRedirect(path: String, content: String) async -> String {
        guard PlanFilePathLogic.isPlanFile(path) else {
            return PlanModeToolPolicy.stopAndAskToSwitchReason
        }
        guard let rel = redirectRelativePath(for: path) else {
            return "error: blocked in plan mode: \(path) is outside the project workspace and cannot be redirected to the plan memory workspace; use a project-relative path"
        }
        return await writeVirtualPlanRelative(rel, displayPath: path, content: content)
    }

    /// - Input: plan:// path and text to append.
    /// - Output: ok text stating memory-only storage, or error text.
    /// - What: appends to the virtual file in this chat's memory workspace.
    /// - Dependencies: `PlanWorkspaceStore`.
    package func appendVirtualPlanFile(_ path: String, content: String) async -> String {
        switch planRelativePath(path) {
        case .failure(let message):
            return message
        case .ok(let rel):
            guard !rel.isEmpty else {
                return "error: \(path) is the virtual plan folder itself; name a file inside it"
            }
            var existing = ""
            if await PlanWorkspaceStore.shared.exists(sessionID: planWorkspaceSessionID, relativePath: rel) {
                do {
                    existing = try await PlanWorkspaceStore.shared.read(
                        sessionID: planWorkspaceSessionID, relativePath: rel)
                } catch let error as PlanWorkspaceError {
                    return "error: \(error.message)"
                } catch {
                    return "error: \(error.localizedDescription)"
                }
            }
            return await writeVirtualPlanRelative(rel, displayPath: path, content: existing + content)
        }
    }

    /// - Input: model path and text to append for a redirected plan-mode append.
    /// - Output: ok text or blocked/invalid error.
    /// - What: appends to the virtual copy, seeding from the real file when no virtual copy exists.
    /// - Dependencies: `PlanWorkspaceStore`, executor `url(for:)`.
    package func appendPlanRedirect(path: String, content: String) async -> String {
        guard PlanFilePathLogic.isPlanFile(path) else {
            return PlanModeToolPolicy.stopAndAskToSwitchReason
        }
        guard let rel = redirectRelativePath(for: path) else {
            return "error: blocked in plan mode: \(path) is outside the project workspace and cannot be redirected to the plan memory workspace; use a project-relative path"
        }
        guard !rel.isEmpty else {
            return "error: \(path) is the project folder itself; name a file inside it"
        }
        let exists = await PlanWorkspaceStore.shared.exists(
            sessionID: planWorkspaceSessionID, relativePath: rel)
        var existing = ""
        if exists {
            existing = (try? await PlanWorkspaceStore.shared.read(
                sessionID: planWorkspaceSessionID, relativePath: rel)) ?? ""
        } else if let real = try? String(contentsOf: url(for: path), encoding: .utf8) {
            existing = real
        }
        return await writeVirtualPlanRelative(rel, displayPath: path, content: existing + content)
    }

    /// - Input: model path, old and new text for a redirected plan-mode edit.
    /// - Output: ok text or a specific edit/blocked error.
    /// - What: edits the virtual copy; when no virtual copy exists yet, seeds it from the real file (copy-on-write) so the project file itself stays untouched.
    /// - Dependencies: `PlanWorkspaceStore`, executor `url(for:)`.
    package func editPlanRedirect(path: String, old: String, new: String) async -> String {
        guard let rel = redirectRelativePath(for: path) else {
            return "error: blocked in plan mode: \(path) is outside the project workspace and cannot be redirected to the plan memory workspace; use a project-relative path"
        }
        guard !rel.isEmpty else {
            return "error: \(path) is the project folder itself; name a file inside it"
        }
        guard PlanFilePathLogic.isPlanFile(path) else {
            return PlanModeToolPolicy.stopAndAskToSwitchReason
        }
        let exists = await PlanWorkspaceStore.shared.exists(
            sessionID: planWorkspaceSessionID, relativePath: rel)
        if !exists {
            guard let content = try? String(contentsOf: url(for: path), encoding: .utf8) else {
                return "error: cannot read \(path)"
            }
            do {
                _ = try await PlanWorkspaceStore.shared.write(
                    sessionID: planWorkspaceSessionID, relativePath: rel, content: content)
            } catch let error as PlanWorkspaceError {
                return "error: \(error.message)"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        }
        return await editVirtualPlanRelative(rel, displayPath: path, old: old, new: new)
    }

    /// - Input: model read path.
    /// - Output: virtual relative path when this chat has that virtual file, else nil.
    /// - What: read overlay lookup for plan mode — virtual copy wins over the real file at the same path.
    /// - Dependencies: `PlanWorkspaceStore.exists`.
    package func virtualFileRelativeIfPresent(for path: String) async -> String? {
        guard planWorkspaceRedirect,
              let rel = redirectRelativePath(for: path), !rel.isEmpty else { return nil }
        let exists = await PlanWorkspaceStore.shared.exists(
            sessionID: planWorkspaceSessionID, relativePath: rel)
        return exists ? rel : nil
    }
}

extension ProjectWebToolExecutor {
    /// - Input: канонический вызов инструмента.
    /// - Output: причина отказа plan-режима или nil.
    /// - What: plan-политика enforced самим исполнителем, а не только UI-гейтом
    ///   (путь через TurnEngine не должен уметь писать мимо плана); плановые
    ///   файлы политика пропускает, их уводит redirect.
    /// - Dependencies: `PlanModeToolPolicy`.
    package func planModeDenial(for call: WebToolCall) -> String? {
        guard planWorkspaceRedirect,
              case .deny(let reason) = PlanModeToolPolicy.decision(for: call, mode: .plan) else {
            return nil
        }
        return reason
    }
}
