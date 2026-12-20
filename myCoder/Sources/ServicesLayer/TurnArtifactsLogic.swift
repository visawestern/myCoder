import Foundation

import MyCoderCore

/// Файл-результат хода: создан или изменён инструментом (книга, п. 7.4).
package struct TurnArtifact: Equatable, Sendable {
    package let path: String
    package let tool: String

    package init(path: String, tool: String) {
        self.path = path
        self.tool = tool
    }
}

/// Собирает результаты хода из частей сообщения: созданные/изменённые файлы
/// должны быть доступны из чата в один клик, а не искаться по папкам.
package enum TurnArtifactsLogic {
    /// Инструменты, чьи вызовы дают файл-результат.
    package static let fileTools: Set<String> = ["write_file", "append_file", "edit_file"]

    /// - Input: tool name, event arguments, captured project root and the executor's Plan redirect flag.
    /// - Output: minimal timeline file metadata, or the existing representation for other tools.
    /// - What: a Plan redirect records its virtual destination, not the unchanged disk file at the same name.
    ///   Content and edit text stay out of history; paths outside the captured project are not linked.
    /// - Dependencies: NativeToolCall.jsonArguments, PlanWorkspacePath, projectArtifactPath.
    package static func timelineArguments(tool: String, arguments: [String: String],
                                          projectRoot: String, planWorkspaceRedirect: Bool = false) -> String {
        guard fileTools.contains(tool) else {
            return arguments.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        }
        guard let path = arguments["path"], !path.utf8.contains(0),
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "{}" }
        if !PlanWorkspacePath.isVirtual(path) {
            if planWorkspaceRedirect {
                guard let relative = PlanWorkspacePath.redirectedRelativePath(from: path, projectRoot: projectRoot),
                      !relative.isEmpty else { return "{}" }
                return NativeToolCall.jsonArguments(["path": PlanWorkspacePath.scheme + relative])
            }
            guard projectArtifactPath(path, root: projectRoot) else { return "{}" }
        }
        return NativeToolCall.jsonArguments(["path": path])
    }

    /// - Input: candidate file path and the project root captured for the turn.
    /// - Output: whether the path names a descendant of the concrete project, not its root.
    /// - What: compares canonical paths, so traversal and symlinked sibling escapes do not become links.
    /// - Dependencies: url(for:projectRoot:), WebToolProtocolEmulator.resolvedPath.
    private static func projectArtifactPath(_ path: String, root: String) -> Bool {
        guard root.hasPrefix("/"), root != "/", !root.utf8.contains(0) else { return false }
        let project = WebToolProtocolEmulator.resolvedPath(root)
        guard project != "/" else { return false }
        let candidate = WebToolProtocolEmulator.resolvedPath(url(for: path, projectRoot: root).path)
        return candidate.hasPrefix(project + "/")
    }

    /// - Input: строка аргументов вызова (JSON или легаси `k=v` из истории).
    /// - Output: словарь аргументов (пустой, если разобрать нечего).
    /// - What: сначала JSON, затем формат «ключ=значение» через пробелы.
    /// - Dependencies: `JSONSerialization`.
    package static func arguments(_ raw: String) -> [String: String] {
        if let data = raw.data(using: .utf8),
           let object = jsonObject(data) {
            var result: [String: String] = [:]
            for (key, value) in object {
                result[key] = value as? String ?? String(describing: value)
            }
            return result
        }
        var result: [String: String] = [:]
        for pair in raw.split(separator: " ") {
            let pieces = pair.split(separator: "=", maxSplits: 1)
            guard pieces.count == 2 else { continue }
            result[String(pieces[0])] = String(pieces[1])
        }
        return result
    }

    /// - Input: части сообщения.
    /// - Output: уникальные файлы в порядке первого появления.
    /// - What: берёт path из аргументов УСПЕШНОГО вызова, пропускает пустые,
    ///   виртуальные plan:// файлы и незавершённые/проваленные вызовы.
    /// - Dependencies: `arguments(_:)`, `TurnToolEvidence.isFailed`,
    ///   `PlanWorkspacePath`.
    package static func artifacts(from parts: [MessagePartContent]) -> [TurnArtifact] {
        var seen = Set<String>()
        var result: [TurnArtifact] = []
        for part in parts {
            guard case .toolCall(let name, let args, let toolResult, _) = part,
                  fileTools.contains(name),
                  let toolResult,
                  !TurnToolEvidence.isFailed(toolResult),
                  let path = arguments(args)["path"] else { continue }
            guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !PlanWorkspacePath.isVirtual(path),
                  seen.insert(path).inserted else { continue }
            result.append(TurnArtifact(path: path, tool: name))
        }
        return result
    }

    /// - Input: данные JSON.
    /// - Output: словарь или nil.
    /// - What: разбор с явной обработкой ошибки (книга 5.1).
    /// - Dependencies: `JSONSerialization`.
    private static func jsonObject(_ data: Data) -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            return nil
        }
    }

    /// - Input: путь артефакта и корень проекта.
    /// - Output: абсолютный URL файла.
    /// - What: относительный путь считается от корня проекта.
    /// - Dependencies: нет.
    package static func url(for path: String, projectRoot: String) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: projectRoot).appendingPathComponent(path)
    }

    /// - Input: путь, корень проекта и файловый менеджер.
    /// - Output: указывает ли путь на обычный файл (иначе кнопки неактивны).
    /// - What: папка на месте файла не получает файловые действия; ссылка на обычный файл по-прежнему доступна.
    /// - Dependencies: `url(for:projectRoot:)`, `FileManager.attributesOfItem`.
    package static func exists(path: String,
                               projectRoot: String,
                               fileManager: FileManager = .default) -> Bool {
        let candidate = url(for: path, projectRoot: projectRoot)
        do {
            let attributes = try fileManager.attributesOfItem(atPath: candidate.path)
            guard let type = attributes[.type] as? FileAttributeType else { return false }
            guard type == .typeSymbolicLink else { return type == .typeRegular }
            let target = candidate.resolvingSymlinksInPath()
            let targetAttributes = try fileManager.attributesOfItem(atPath: target.path)
            return targetAttributes[.type] as? FileAttributeType == .typeRegular
        } catch {
            return false
        }
    }

    /// - Input: путь.
    /// - Output: true для HTML — его можно открыть в браузере.
    /// - What: расширение решает, показывать ли кнопку браузера.
    /// - Dependencies: нет.
    package static func opensInBrowser(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.hasSuffix(".html") || lower.hasSuffix(".htm")
    }
}
