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

    /// - Input: строка аргументов вызова (JSON из истории или `k=v` из живого
    ///   web-чата).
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
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !PlanWorkspacePath.isVirtual(trimmed),
                  seen.insert(trimmed).inserted else { continue }
            result.append(TurnArtifact(path: trimmed, tool: name))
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
