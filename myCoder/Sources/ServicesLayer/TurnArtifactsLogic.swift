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
                                  projectRoot: String,
                                  homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
                                  fileExists: (String) -> Bool = TurnArtifactsLogic.isExistingFile) -> [TurnArtifact] {
        var seen = Set<String>()
        var result: [TurnArtifact] = []
        for part in parts {
            guard case .toolCall(let name, let args, let toolResult, _) = part,
                  let toolResult,
                  let origin = Self.source(forTool: name) else { continue }
            let raws = candidatePaths(source: origin, args: args, result: toolResult,
                                      homeDirectory: homeDirectory)
            for raw in raws {
                guard let path = normalizedPath(raw, projectRoot: projectRoot),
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
                               homeDirectory: String) -> [String] {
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
            return ShellCreatedFilesLogic.candidatePaths(in: command, homeDirectory: homeDirectory)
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
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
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
    /// - Output: существует ли файл (иначе кнопки неактивны).
    /// - What: одна проверка для всех кнопок блока результатов.
    /// - Dependencies: `url(for:projectRoot:)`.
    package static func exists(path: String,
                               projectRoot: String,
                               fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: url(for: path, projectRoot: projectRoot).path)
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
