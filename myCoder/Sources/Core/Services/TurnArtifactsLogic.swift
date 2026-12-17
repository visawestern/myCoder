import Foundation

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

    /// - Input: части сообщения.
    /// - Output: уникальные файлы в порядке первого появления.
    /// - What: берёт path из JSON аргументов вызова, пропускает пустые и
    ///   виртуальные plan:// файлы (они живут в памяти чата, не на диске).
    /// - Dependencies: `JSONSerialization`, `PlanWorkspacePath`.
    package static func artifacts(from parts: [MessagePartContent]) -> [TurnArtifact] {
        var seen = Set<String>()
        var result: [TurnArtifact] = []
        for part in parts {
            guard case .toolCall(let name, let args, _, _) = part,
                  fileTools.contains(name),
                  let data = args.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let path = object["path"] as? String else { continue }
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !PlanWorkspacePath.isVirtual(trimmed),
                  seen.insert(trimmed).inserted else { continue }
            result.append(TurnArtifact(path: trimmed, tool: name))
        }
        return result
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
