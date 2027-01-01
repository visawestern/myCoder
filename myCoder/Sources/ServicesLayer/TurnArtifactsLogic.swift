import Foundation

import MyCoderCore

/// Файл-результат хода: создан или изменён инструментом (книга, п. 7.4).
package struct TurnArtifact: Equatable, Sendable {
    /// Путь от корня проекта (или абсолютный — вне проекта).
    package let path: String
    /// Имя инструмента, впервые давшего этот файл.
    package let tool: String

    /// - Input: путь и имя инструмента.
    /// - Output: артефакт.
    /// - What: хранит одну строку блока «Результаты хода».
    /// - Dependencies: нет.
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
            return OrdinaryToolTimelineArguments.display(arguments)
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

    /// Как инструмент сообщает о своём файле.
    package enum Source: Equatable, Sendable {
        /// Путь лежит в аргументах (write/append/edit и их синонимы).
        case fileArgument
        /// Пути внутри текста патча (`*** Add File:`, `+++ b/…`).
        case patch
        /// Shell-команда: путь явно указан в команде, файл должен существовать.
        case shell
    }

    /// Инструменты с путём в аргументах помимо канонических write/append/edit.
    package static let extraFileTools: Set<String> = [
        "multi_edit", "multiedit", "notebook_edit", "notebookedit",
    ]
    /// Инструменты, присылающие текст патча.
    package static let patchTools: Set<String> = ["apply_patch", "patch"]

    /// - Input: имя инструмента как в части сообщения.
    /// - Output: способ найти файл или nil, если инструмент файлов не создаёт.
    /// - What: имя приводится к канону эмулятора (`Write`, `create`,
    ///   `bash`, `shell` …); отчёт фоновой задачи — тоже shell.
    /// - Dependencies: `WebToolProtocolEmulator.canonicalToolName`,
    ///   `BackgroundCommandLogic.completionToolName`.
    package static func source(forTool name: String) -> Source? {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        if lower == BackgroundCommandLogic.completionToolName { return .shell }
        if patchTools.contains(lower) { return .patch }
        if extraFileTools.contains(lower) { return .fileArgument }
        guard let canonical = WebToolProtocolEmulator.canonicalToolName(lower),
              let tool = WebEmulatedTool(rawValue: canonical) else { return nil }
        switch tool {
        case .writeFile, .appendFile, .editFile:
            return .fileArgument
        case .runCommand:
            return .shell
        default:
            return nil
        }
    }

    /// - Input: части сообщения, корень проекта, домашняя папка и проверка
    ///   «по абсолютному пути лежит обычный файл».
    /// - Output: уникальные файлы в порядке первого появления.
    /// - What: берёт пути только из УСПЕШНЫХ вызовов; пропускает пустые,
    ///   виртуальные plan:// и незавершённые/проваленные вызовы. Путь
    ///   нормализуется (кавычки, `./`, `..`, `file://`, абсолютный путь внутри
    ///   проекта → относительный, NFC для кириллицы), дубли убираются. Пути
    ///   из shell попадают, только если файл действительно существует.
    /// - Dependencies: `source(forTool:)`, `candidatePaths`, `normalizedPath`,
    ///   `url(for:projectRoot:)`.
    package static func artifacts(from parts: [MessagePartContent],
                                  projectRoot: String = "",
                                  homeDirectory: @autoclosure () -> String = FileManager.default.homeDirectoryForCurrentUser.path,
                                  fileExists: (String) -> Bool = TurnArtifactsLogic.isExistingFile) -> [TurnArtifact] {
        // Direct write/edit/patch reports have no relationship to the user
        // account. Resolve shell home only when a successful shell report
        // actually needs parsing, and snapshot it once for this invocation.
        var resolvedHome: String?
        /// - Input: the lazy home resolver for this invocation.
        /// - Output: the captured shell home path.
        /// - What: resolve once, and only when a shell report needs it.
        /// - Dependencies: homeDirectory and the invocation-local snapshot.
        func shellHome() -> String {
            if let resolvedHome { return resolvedHome }
            let value = homeDirectory()
            resolvedHome = value
            return value
        }
        var seen = Set<String>()
        var result: [TurnArtifact] = []
        for part in parts {
            guard case .toolCall(let name, let args, let toolResult, _) = part,
                  let toolResult,
                  let origin = Self.source(forTool: name) else { continue }
            let raws = candidatePaths(source: origin, args: args, result: toolResult,
                                      homeDirectory: shellHome)
            for raw in raws {
                guard let path = normalizedPath(raw, projectRoot: projectRoot, stripLegacyQuotes: origin != .shell),
                      !seen.contains(path) else { continue }
                if origin == .shell,
                   !fileExists(url(for: path, projectRoot: projectRoot).path) { continue }
                seen.insert(path)
                result.append(TurnArtifact(path: path, tool: name))
            }
        }
        return result
    }

    /// - Input: способ, сырые аргументы, результат вызова и домашняя папка.
    /// - Output: сырые пути-кандидаты (пусто для проваленного вызова).
    /// - What: путь из аргументов, из текста патча или из shell-команды.
    /// - Dependencies: `TurnToolEvidence.isFailed`, `shellSucceeded`,
    ///   `arguments(_:)`, `firstValue`, `patchPaths`, `ShellCreatedFilesLogic`.
    static func candidatePaths(source: Source,
                               args: String,
                               result: String,
                               homeDirectory: () -> String) -> [String] {
        let values = arguments(args)
        switch source {
        case .fileArgument:
            guard !TurnToolEvidence.isFailed(result) else { return [] }
            return [firstValue(values, keys: pathKeys)].compactMap { $0 }
        case .patch:
            guard !TurnToolEvidence.isFailed(result) else { return [] }
            let fromPatch = patchPaths(firstValue(values, keys: patchKeys) ?? args)
            return fromPatch.isEmpty ? [firstValue(values, keys: pathKeys)].compactMap { $0 } : fromPatch
        case .shell:
            guard shellSucceeded(result),
                  let command = firstValue(values, keys: commandKeys) else { return [] }
            return ShellCreatedFilesLogic.candidatePaths(in: command, homeDirectory: homeDirectory())
        }
    }

    /// - Input: результат shell-вызова.
    /// - Output: true, если команда не провалилась.
    /// - What: кроме общих признаков ошибки смотрит код выхода `(exit N)`
    ///   из `BackgroundCommandLogic.renderResult`: ненулевой — провал.
    /// - Dependencies: `TurnToolEvidence.isFailed`.
    package static func shellSucceeded(_ result: String) -> Bool {
        guard !TurnToolEvidence.isFailed(result) else { return false }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"),
              let open = trimmed.range(of: "(exit ", options: .backwards) else { return true }
        let code = trimmed[open.upperBound..<trimmed.index(before: trimmed.endIndex)]
        guard let exitCode = Int(code) else { return true }
        return exitCode == 0
    }

    /// - Input: абсолютный путь.
    /// - Output: true, если по пути лежит обычный файл (не папка).
    /// - What: проверка по умолчанию для результатов shell.
    /// - Dependencies: `FileManager.default`.
    package static func isExistingFile(_ path: String) -> Bool {
        exists(path: path, projectRoot: "")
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
