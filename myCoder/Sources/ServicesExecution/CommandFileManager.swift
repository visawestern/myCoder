import Foundation

import MyCoderCore
import MyCoderStorage
/// User-defined slash-command template (plan Раздел 5 Блок 1 / SET-07). A
/// command is a `.md` template in `~/.mycoder/commands/<name>.md` with an
/// optional frontmatter block (name, description) and a body that is injected
/// into the outgoing message when the command runs. Disabled state is a
/// per-name flag in UserDefaults, mirroring the plugin disable pattern.
package struct CommandEntry: Identifiable, Equatable {
    package let id: String
    package let name: String
    package let description: String
    package let path: String
    package var isEnabled: Bool

    package init(id: String, name: String, description: String = "", path: String, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.description = description
        self.path = path
        self.isEnabled = isEnabled
    }

}

/// CRUD + template-resolution store for user slash commands (SET-07).
/// Foundation-only and injectable so the whole surface is unit-testable.
package enum CommandFileManager {

    package static let directoryName = "commands"
    private static let disabledKey = "disabledCommands"

    // MARK: - Paths

    /// - Input: `homeDirectory`.
    /// - Output: каталог команд.
    /// - What: делегирует `MyCoderPaths.commandsDir`.
    /// - Dependencies: `MyCoderPaths.commandsDir`.
    package static func commandsDirectory(homeDirectory: URL) -> URL {
        MyCoderPaths.commandsDir(homeDirectory: homeDirectory)
    }

    /// - Input: имя и домашний каталог.
    /// - Output: URL файла `<name>.md`.
    /// - What: добавляет имя к каталогу команд.
    /// - Dependencies: `commandsDirectory`.
    package static func fileURL(name: String, homeDirectory: URL) -> URL {
        commandsDirectory(homeDirectory: homeDirectory)
            .appendingPathComponent("\(name).md")
    }

    // MARK: - Read

    /// Load commands from `~/.mycoder/commands`, parsing frontmatter for a
    /// display name and description. Files without frontmatter use the
    /// filename as the name.
    /// - Input: `homeDirectory` — URL, `fileManager` — FileManager, `defaults` — настройки команд.
    /// - Output: [CommandEntry]
    /// - What: Load commands from `~/.mycoder/commands`, parsing frontmatter for a display name and description. Files without frontmatter use the filename as the name.
    /// - Dependencies: `FileManager.default`, `FileManager`, `CommandEntry`, `isDisabled`.
    package static func load(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                     fileManager: FileManager = .default,
                     defaults: UserDefaults = .standard) -> [CommandEntry] {
        let dir = commandsDirectory(homeDirectory: homeDirectory)
        guard let files = try? fileManager.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var results: [CommandEntry] = []
        for file in files where file.pathExtension.lowercased() == "md" {
            let filename = file.deletingPathExtension().lastPathComponent
            let (name, description) = frontmatter(of: file)
            results.append(CommandEntry(
                id: file.path,
                name: name ?? filename,
                description: description ?? "",
                path: file.path,
                isEnabled: !isDisabled(filename, defaults: defaults)
            ))
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Frontmatter `description:` and `name:` from a command file's leading
    /// `---` block (mirrors the skill frontmatter convention).
    /// - Input: `url` — URL
    /// - Output: (name: String?, description: String?)
    /// - What: Frontmatter `description:` and `name:` from a command file's leading `---` block (mirrors the skill frontmatter convention).
    /// - Dependencies: нет
    package static func frontmatter(of url: URL) -> (name: String?, description: String?) {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return (nil, nil)
        }
        return frontmatter(in: content)
    }

    /// - Input: содержимое файла команды.
    /// - Output: name и description из YAML-заголовка.
    /// - What: разбирает блок между `---`, возвращая nil-ы без заголовка.
    /// - Dependencies: нет.
    package static func frontmatter(in content: String) -> (name: String?, description: String?) {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return (nil, nil) }
        var name: String?
        var description: String?
        var found = false
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" {
                found = true
                break
            }
            if let colon = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(trimmed[trimmed.index(after: colon)...])
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"\"''"))
                switch key.lowercased() {
                case "name": name = value
                case "description": description = value
                default: break
                }
            }
        }
        return found ? (name, description) : (nil, nil)
    }

    /// Body of a command template (frontmatter stripped, trimmed).
    /// - Input: `url` — URL
    /// - Output: String
    /// - What: Body of a command template (frontmatter stripped, trimmed).
    /// - Dependencies: нет
    package static func body(of url: URL) -> String {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return body(in: content)
    }

    /// - Input: содержимое файла команды.
    /// - Output: тело без frontmatter, trimmed.
    /// - What: отрезает YAML-заголовок, иначе тримит весь текст.
    /// - Dependencies: нет.
    package static func body(in content: String) -> String {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var rest: [Substring] = []
        var found = false
        for line in lines.dropFirst() {
            if !found && line.trimmingCharacters(in: .whitespaces) == "---" {
                found = true
                continue
            }
            if found { rest.append(line) }
        }
        guard found else { return content.trimmingCharacters(in: .whitespacesAndNewlines) }
        return rest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The full template that gets injected when a custom command runs
    /// (SET-07): the frontmatter-less body with `{{input}}` / `{{argument}}`
    /// placeholders replaced by the user's argument.
    /// - Input: `commandName` — String, `argument` — String, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: String?
    /// - What: The full template that gets injected when a custom command runs (SET-07): the frontmatter-less body with `{{input}}` / `{{argument}}` placeholders replaced by the user's argument.
    /// - Dependencies: `FileManager.default`, `FileManager`
    package static func templateBody(named commandName: String,
                             argument: String,
                             homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                             fileManager: FileManager = .default) -> String? {
        let url = fileURL(name: commandName, homeDirectory: homeDirectory)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let body = body(of: url)
        guard !body.isEmpty else { return nil }
        let placeholder = #/\{\{(?:input|argument)\}\}/#
        var rendered = ""
        var cursor = body.startIndex
        for match in body.matches(of: placeholder) {
            rendered.append(contentsOf: body[cursor..<match.range.lowerBound])
            rendered.append(contentsOf: argument)
            cursor = match.range.upperBound
        }
        rendered.append(contentsOf: body[cursor...])
        // Keep every supplied argument byte; retain the prior empty-result contract.
        return rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : rendered
    }

    // MARK: - Write

    /// Create a new command file. Throws on invalid names and duplicate names.
    /// - Input: `name` — String, `description` — String, `template` — String, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: нет
    /// - What: Create a new command file. Throws on invalid names and duplicate names.
    /// - Dependencies: `FileManager.default`, `FileManager`, `CommandFileError.invalidName`, `CommandFileError.duplicate`
    package static func create(name: String,
                       description: String,
                       template: String,
                       homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                       fileManager: FileManager = .default) throws {
        let clean = sanitized(name: name)
        guard !clean.isEmpty else {
            throw CommandFileError.invalidName
        }
        let url = fileURL(name: clean, homeDirectory: homeDirectory)
        guard !fileManager.fileExists(atPath: url.path) else {
            throw CommandFileError.duplicate(clean)
        }
        try write(content: render(name: clean, description: description, template: template), to: url, fileManager: fileManager)
    }

    /// Update an existing command file (name change renames the file).
    /// - Input: `oldName` — String, `name` — String, `description` — String, `template` — String, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: нет
    /// - What: Update an existing command file (name change renames the file).
    /// - Dependencies: `FileManager.default`, `FileManager`, `CommandFileError.invalidName`, `CommandFileError.notFound`, `CommandFileError.duplicate`
    package static func update(from oldName: String,
                       name: String,
                       description: String,
                       template: String,
                       homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                       fileManager: FileManager = .default) throws {
        let oldClean = sanitized(name: oldName)
        let newClean = sanitized(name: name)
        guard !newClean.isEmpty else { throw CommandFileError.invalidName }
        let oldURL = fileURL(name: oldClean, homeDirectory: homeDirectory)
        guard fileManager.fileExists(atPath: oldURL.path) else {
            throw CommandFileError.notFound(oldClean)
        }
        if oldClean != newClean {
            let newURL = fileURL(name: newClean, homeDirectory: homeDirectory)
            guard !fileManager.fileExists(atPath: newURL.path) else {
                throw CommandFileError.duplicate(newClean)
            }
            try fileManager.moveItem(at: oldURL, to: newURL)
        }
        try write(content: render(name: newClean, description: description, template: template),
                  to: fileURL(name: newClean, homeDirectory: homeDirectory),
                  fileManager: fileManager)
    }

    /// Delete a command file. Returns false when it didn't exist.
    @discardableResult
    /// - Input: имя, домашний каталог, файловый менеджер и настройки команд.
    /// - Output: Bool
    /// - What: Delete a command file. Returns false when it didn't exist.
    /// - Dependencies: `FileManager.default`, `FileManager`, `removeDisabled`.
    package static func delete(named name: String,
                       homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                       fileManager: FileManager = .default,
                       defaults: UserDefaults = .standard) throws -> Bool {
        let clean = sanitized(name: name)
        let url = fileURL(name: clean, homeDirectory: homeDirectory)
        guard fileManager.fileExists(atPath: url.path) else { return false }
        try fileManager.removeItem(at: url)
        removeDisabled(clean, defaults: defaults)
        return true
    }

    /// Render a command file from its parts.
    /// - Input: `name` — String, `description` — String, `template` — String
    /// - Output: String
    /// - What: Render a command file from its parts.
    /// - Dependencies: нет
    package static func render(name: String, description: String, template: String) -> String {
        var lines = ["---", "name: \(name)"]
        if !description.isEmpty {
            lines.append("description: \(description)")
        }
        lines.append("---")
        let body = template.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            lines.append("")
            lines.append(body)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Enable / disable

    /// - Input: имя команды и настройки команд.
    /// - Output: true, если команда отключена.
    /// - What: ищет в списке disabledKey.
    /// - Dependencies: `UserDefaults`, `disabledKey`.
    package static func isDisabled(_ name: String, defaults: UserDefaults = .standard) -> Bool {
        let disabled = defaults.stringArray(forKey: disabledKey) ?? []
        return disabled.contains(name)
    }

    /// Toggle a command's enabled state; returns the new state.
    /// - Input: имя и настройки команд.
    /// - Output: Bool
    /// - What: Toggle a command's enabled state; returns the new state.
    /// - Dependencies: `UserDefaults`, `isDisabled`.
    package static func toggleEnabled(name: String, defaults: UserDefaults = .standard) -> Bool {
        var disabled = defaults.stringArray(forKey: disabledKey) ?? []
        if disabled.contains(name) {
            disabled.removeAll { $0 == name }
        } else {
            disabled.append(name)
        }
        defaults.set(disabled, forKey: disabledKey)
        return !isDisabled(name, defaults: defaults)
    }

    /// - Input: имя, флаг и настройки команд.
    /// - Output: нет.
    /// - What: убирает или добавляет имя в список отключённых.
    /// - Dependencies: `disabledKey`.
    package static func setEnabled(_ name: String, enabled: Bool, defaults: UserDefaults = .standard) {
        var disabled = defaults.stringArray(forKey: disabledKey) ?? []
        if enabled {
            disabled.removeAll { $0 == name }
        } else if !disabled.contains(name) {
            disabled.append(name)
        }
        defaults.set(disabled, forKey: disabledKey)
    }

    /// - Input: имя и настройки команд.
    /// - Output: нет.
    /// - What: удаляет имя из списка отключённых.
    /// - Dependencies: `disabledKey`.
    private static func removeDisabled(_ name: String, defaults: UserDefaults) {
        var disabled = defaults.stringArray(forKey: disabledKey) ?? []
        disabled.removeAll { $0 == name }
        defaults.set(disabled, forKey: disabledKey)
    }

    /// Keep only `[a-zA-Z0-9-_]` (dashes/slashes would break the trigger).
    /// - Input: `name` — String
    /// - Output: String
    /// - What: Keep only `[a-zA-Z0-9-_]` (dashes/slashes would break the trigger).
    /// - Dependencies: `CharacterSet.alphanumerics`, `CharacterSet`
    package static func sanitized(name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .unicodeScalars
            .filter { allowed.contains($0) }
            .map(String.init)
            .joined()
        return cleaned
    }

    /// - Input: содержимое, URL, fileManager.
    /// - Output: нет; бросает при ошибке записи.
    /// - What: создаёт каталог и атомарно пишет UTF-8.
    /// - Dependencies: `FileManager`.
    private static func write(content: String, to url: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
}

package enum CommandFileError: LocalizedError, Equatable {
    case invalidName
    case duplicate(String)
    case notFound(String)

    package var errorDescription: String? {
        switch self {
        case .invalidName:
            return "Command name is empty or contains unsupported characters."
        case .duplicate(let name):
            return "A command named /\(name) already exists."
        case .notFound(let name):
            return "Command /\(name) does not exist."
        }
    }
}


