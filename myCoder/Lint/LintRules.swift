import Foundation

/// Одно нарушение стандарта кодирования.
///
/// Линтер проверяет не ошибки компилятора, а архитектурные и документальные
/// стандарты проекта (директива владельца 2026-12-05).
struct LintViolation: Equatable, Hashable {
    let rule: String
    let path: String
    let line: Int
    let message: String
}

/// Правила Enforced Coding Standards. Все функции чистые: вход — строки
/// исходника, выход — нарушения; файловую систему читает только вызывающий.
enum LintRules {

    static let maxFileLines = 600
    /// Четыре обязательных маркера контракта функции (en/ru формы).
    static let contractMarkers = [
        ("input", "вход"), ("output", "выход"),
        ("what", "что"), ("dependencies", "зависимост")
    ]
    /// `DispatchQueue(label` and not any `DispatchQueue`: a file that only
    /// calls `DispatchQueue.main.async` has no queue guarding its state, yet
    /// it used to pass (audit 2026-12-11, F59).
    static let syncEvidence = [
        "NSLock", "os_unfair_lock", "DispatchQueue(label", "ManagedAtomic",
        "NSRecursiveLock", "NSCondition"
    ]
    /// Импорты, запрещённые модулю Core (модулизация 2026-12-14).
    static let coreForbiddenImports: Set<String> = [
        "import SwiftUI", "import AppKit", "import SQLite", "import SQLite3", "import UIKit"
    ]
    /// SQLite — зависимость только `MyCoderStorage`: другой модуль, импортирующий
    /// его, работает с базой в обход слоя хранения и опирается на модуль, которого
    /// нет в его зависимостях в Package.swift (видим лишь транзитивно).
    static let sqliteImports: Set<String> = ["import SQLite", "import SQLite3"]
    static let rootAllowedFiles: Set<String> = [
        ".DS_Store", ".gitignore", ".gitattributes", "LICENSE", "CHANGELOG.md",
        "Package.swift", "Package.resolved", "README.md",
        "TECHNICAL_SPECIFICATION.md", "build-app.sh", "logo.png",
        "compare-x99-vs-mac.html", "library-updates-2026-11-19.md",
        "nginx-cve-2026-123007-root.md", "nginx-security-watch.sh"
    ]

    /// Потолок общих экземпляров процесса (`static let shared`), книга, п. 3.4.
    static let maxProcessSingletons = 10
    /// Пометка, с которой начинается обоснование общего экземпляра.
    static let singletonJustification = "общий экземпляр процесса"

    private static let funcRegex = try? NSRegularExpression(
        pattern: #"^\s*[\w@()\[\]<>,:?\s]*\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)"#)
    private static let stringRegex = try? NSRegularExpression(
        pattern: #""(?:[^"\\]|\\.)*""#)

    /// - Input: `path` — абсолютный путь; `root` — корень репозитория.
    /// - Output: путь относительно корня; файл вне корня возвращается как есть
    ///   (тестовые фикстуры).
    /// - What: стабильный ключ baseline.
    /// - Dependencies: нет.
    static func relativePath(_ path: String, root: String) -> String {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
        return path
    }

    /// - Input: путь и строки файла.
    /// - Output: нарушение, если строк больше 600.
    /// - What: потолок размера файла — самодостаточные модули.
    /// - Dependencies: `maxFileLines`.
    static func fileLength(path: String, lines: [String]) -> [LintViolation] {
        guard lines.count > maxFileLines else { return [] }
        return [LintViolation(rule: "file-max-lines", path: path, line: maxFileLines + 1,
                              message: "\(lines.count) lines > \(maxFileLines); split the file into modules")]
    }

    /// - Input: строка кода.
    /// - Output: true для `//`, `///` и `*` продолжений блока.
    /// - What: фильтр комментариев при сканировании.
    /// - Dependencies: нет.
    private static func isComment(_ line: String) -> Bool {
        let stripped = line.trimmingCharacters(in: .whitespaces)
        return stripped.hasPrefix("//") || stripped.hasPrefix("*")
    }

    /// - Input: строки файла и индекс объявления.
    /// - Output: текст doc-комментария над объявлением (нижний регистр).
    /// - What: строки атрибутов (@MainActor) между doc и func пропускаются.
    /// - Dependencies: Swift doc-разметка `///`.
    private static func contractAbove(lines: [String], index: Int) -> String {
        var collected: [String] = []
        var j = index - 1
        while j >= 0 {
            let stripped = lines[j].trimmingCharacters(in: .whitespaces)
            if stripped.hasPrefix("@") { j -= 1; continue }
            if stripped.hasPrefix("///") { collected.append(stripped); j -= 1; continue }
            break
        }
        return collected.joined(separator: "\n").lowercased()
    }

    /// - Input: путь и строки исходника.
    /// - Output: нарушение на каждую функцию без контракта.
    /// - What: ищет `func` вне комментариев и многострочных строк; требует
    ///   четыре маркера (Input/Output/What/Dependencies) в doc-блоке выше.
    /// - Dependencies: `funcRegex`, `contractMarkers`, `contractAbove`.
    static func functionContracts(path: String, lines: [String]) -> [LintViolation] {
        var violations: [LintViolation] = []
        var inBlockComment = false
        var inMultilineString = false
        for (i, line) in lines.enumerated() {
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if inMultilineString {
                if line.contains("\"\"\"") { inMultilineString = false }
                continue
            }
            if inBlockComment {
                if line.contains("*/") { inBlockComment = false }
                continue
            }
            if stripped.hasPrefix("/*") {
                if !stripped.contains("*/") { inBlockComment = true }
                continue
            }
            if isComment(line) { continue }
            if line.components(separatedBy: "\"\"\"").count % 2 == 0 {
                inMultilineString = true
                continue
            }
            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            guard let match = funcRegex?.firstMatch(in: line, range: range),
                  match.numberOfRanges > 1 else { continue }
            let name = nsLine.substring(with: match.range(at: 1))
            let contract = contractAbove(lines: lines, index: i)
            let missing = contractMarkers.compactMap { markers -> String? in
                let present = contract.contains(markers.0) || contract.contains(markers.1)
                return present ? nil : markers.0
            }
            if !missing.isEmpty {
                violations.append(LintViolation(
                    rule: "function-contract", path: path, line: i + 1,
                    message: "func \(name) lacks contract markers: \(missing.joined(separator: ", "))"))
            }
        }
        return violations
    }

    /// - Input: строка.
    /// - Output: true, если в ней есть кириллица.
    /// - What: диапазон U+0400…U+04FF.
    /// - Dependencies: нет.
    private static func hasCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x400...0x4FF).contains(Int($0.value)) }
    }

    /// - Input: путь от корня репозитория.
    /// - Output: true, если файл — UI-код, где текст обязан идти через `L.t`.
    /// - What: Views и App слоя UI плюс точка входа приложения. Пути после
    ///   разделения на модули; старые `Sources/Views`/`Sources/App` больше не
    ///   существуют, и правило по ним молча ничего не проверяло.
    /// - Dependencies: раскладка `Package.swift` (MyCoderUI, myCoder).
    static func isUISource(_ path: String) -> Bool {
        uiSourcePrefixes.contains { path.hasPrefix($0) }
    }

    static let uiSourcePrefixes = [
        "myCoder/Sources/UILayer/Views/",
        "myCoder/Sources/UILayer/App/",
        "myCoder/Sources/AppEntry/"
    ]

    /// - Input: путь (Views/App) и строки исходника.
    /// - Output: нарушение на каждый сырой кириллический литерал.
    /// - What: UI-текст обязан идти через `L.t`; комментарии и многострочные
    ///   литералы-аргументы `L.t` не считаются нарушением.
    /// - Dependencies: `stringRegex`, таблица локализации `L.t`.
    static func uiCyrillic(path: String, lines: [String]) -> [LintViolation] {
        var violations: [LintViolation] = []
        var inBlockComment = false
        var inMultilineString = false
        for (i, line) in lines.enumerated() {
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if inMultilineString {
                if line.contains("\"\"\"") { inMultilineString = false }
                continue
            }
            if inBlockComment {
                if line.contains("*/") { inBlockComment = false }
                continue
            }
            if stripped.hasPrefix("/*") {
                if !stripped.contains("*/") { inBlockComment = true }
                continue
            }
            if isComment(line) { continue }
            if line.contains("\"\"\"") {
                if !line.contains("L.t("), hasCyrillic(line) {
                    violations.append(LintViolation(
                        rule: "ui-hardcoded-cyrillic", path: path, line: i + 1,
                        message: "Cyrillic literal bypasses L.t"))
                }
                if line.components(separatedBy: "\"\"\"").count % 2 == 0 {
                    inMultilineString = true
                }
                continue
            }
            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            stringRegex?.enumerateMatches(in: line, range: range) { match, _, _ in
                guard let match else { return }
                let literal = nsLine.substring(with: match.range)
                guard hasCyrillic(literal) else { return }
                let prefix = nsLine.substring(to: match.range.location)
                if prefix.suffix(40).contains("L.t(") { return }
                violations.append(LintViolation(
                    rule: "ui-hardcoded-cyrillic", path: path, line: i + 1,
                    message: "Cyrillic literal \(literal.prefix(40)) bypasses L.t"))
            }
        }
        return violations
    }

    /// - Input: строки исходника.
    /// - Output: строки той же длины без комментариев и содержимого литералов.
    /// - What: правила срабатывают на код, а не на прозу (промпт-правило,
    ///   упоминающее `@unchecked Sendable`, — не conformance).
    /// - Dependencies: `stringRegex`; построчная аппроксимация, не полный парсер.
    static func sanitizedCode(lines: [String]) -> [String] {
        var result: [String] = []
        var inBlockComment = false
        var inMultiline = false
        for line in lines {
            if inMultiline {
                if line.contains("\"\"\"") { inMultiline = false }
                result.append("")
                continue
            }
            if inBlockComment {
                if line.contains("*/") { inBlockComment = false }
                result.append("")
                continue
            }
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if stripped.hasPrefix("/*") {
                if !stripped.contains("*/") { inBlockComment = true }
                result.append("")
                continue
            }
            if line.contains("\"\"\"") {
                if line.components(separatedBy: "\"\"\"").count % 2 == 0 { inMultiline = true }
                result.append("")
                continue
            }
            let nsLine = line as NSString
            var code = ""
            var lastEnd = 0
            stringRegex?.enumerateMatches(in: line, range: NSRange(location: 0, length: nsLine.length)) { match, _, _ in
                guard let match else { return }
                code += nsLine.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
                code += "\"\""
                lastEnd = match.range.location + match.range.length
            }
            code += nsLine.substring(from: lastEnd)
            result.append(code.components(separatedBy: "//").first ?? "")
        }
        return result
    }

    /// - Input: путь и строки исходника.
    /// - Output: нарушение на `@unchecked Sendable` без синхронизации.
    /// - What: ищет conformance и доказательства только в коде; комментарий
    ///   про NSLock доказательством не является.
    /// - Dependencies: `syncEvidence`, `sanitizedCode`.
    static func uncheckedSendable(path: String, lines: [String]) -> [LintViolation] {
        let code = sanitizedCode(lines: lines)
        let joined = code.joined(separator: "\n")
        guard joined.contains("@unchecked Sendable") else { return [] }
        if syncEvidence.contains(where: { joined.contains($0) }) { return [] }
        return code.enumerated().compactMap { index, line in
            line.contains("@unchecked Sendable")
                ? LintViolation(rule: "unchecked-sendable", path: path, line: index + 1,
                                message: "@unchecked Sendable without NSLock/DispatchQueue evidence")
                : nil
        }
    }

    /// - Input: строки исходника.
    /// - Output: индексы строк с объявлением `static let shared` в коде.
    /// - What: строки и комментарии отброшены, поэтому упоминание в тексте
    ///   объявлением не считается.
    /// - Dependencies: `sanitizedCode`.
    static func singletonDeclarations(lines: [String]) -> [Int] {
        sanitizedCode(lines: lines).enumerated().compactMap { index, line in
            line.range(of: #"\bstatic\s+let\s+shared\b"#, options: .regularExpression) != nil
                ? index : nil
        }
    }

    /// - Input: путь и строки исходника.
    /// - Output: нарушение на каждый `static let shared` без обоснования.
    /// - What: общий экземпляр допустим только с doc-комментарием, который
    ///   начинается «Общий экземпляр процесса» и объясняет, почему он один на
    ///   процесс; остальное живёт в `AppEnvironment`/`AppUIServices`.
    /// - Dependencies: `singletonDeclarations`, `contractAbove`,
    ///   `singletonJustification`.
    static func processSingletons(path: String, lines: [String]) -> [LintViolation] {
        singletonDeclarations(lines: lines).compactMap { index in
            contractAbove(lines: lines, index: index).contains(singletonJustification)
                ? nil
                : LintViolation(rule: "process-singleton", path: path, line: index + 1,
                                message: "static let shared without a process-wide justification")
        }
    }

    /// - Input: число объявлений `static let shared` во всех исходниках.
    /// - Output: нарушение, если их больше `maxProcessSingletons`.
    /// - What: новые общие экземпляры не появляются в обход контейнеров.
    /// - Dependencies: `maxProcessSingletons`.
    static func singletonBudget(total: Int) -> [LintViolation] {
        guard total > maxProcessSingletons else { return [] }
        return [LintViolation(
            rule: "process-singleton-budget", path: "myCoder/Sources", line: 0,
            message: "\(total) static let shared, limit \(maxProcessSingletons)")]
    }

    /// - Input: путь и строки исходника.
    /// - Output: нарушения архитектурных границ импортов.
    /// - What: Models не импортирует UI, Views не импортирует SQLite,
    ///   модуль Core (`Sources/Core`) — ни UI, ни SQLite: он собирается и
    ///   тестируется без приложения; SQLite импортирует только Storage
    ///   (у Core и Views на это свои правила, нарушение не дублируется).
    /// - Dependencies: слои `Sources/Models`, `Sources/Views`, `Sources/Core`,
    ///   `Sources/Storage`.
    static func imports(path: String, lines: [String]) -> [LintViolation] {
        var violations: [LintViolation] = []
        for (i, line) in lines.enumerated() {
            let stripped = line.trimmingCharacters(in: .whitespaces)
            guard stripped.hasPrefix("import ") else { continue }
            if path.contains("myCoder/Sources/UILayer/Models/"),
               stripped == "import SwiftUI" || stripped == "import AppKit" {
                violations.append(LintViolation(
                    rule: "architecture-models-no-swiftui", path: path, line: i + 1,
                    message: "Models must stay UI-free, found `\(stripped)`"))
            }
            if path.contains("myCoder/Sources/Core/"),
               coreForbiddenImports.contains(stripped) {
                violations.append(LintViolation(
                    rule: "architecture-core-no-ui", path: path, line: i + 1,
                    message: "Core must stay free of UI and SQLite, found `\(stripped)`"))
            }
            if path.contains("myCoder/Sources/Storage/"),
               stripped == "import SwiftUI" || stripped == "import AppKit" {
                violations.append(LintViolation(
                    rule: "architecture-storage-no-ui", path: path, line: i + 1,
                    message: "Storage must stay UI-free (SQLite layer), found `\(stripped)`"))
            }
            let isViews = path.contains("myCoder/Sources/UILayer/Views/")
            if isViews, sqliteImports.contains(stripped) {
                violations.append(LintViolation(
                    rule: "architecture-views-no-sqlite", path: path, line: i + 1,
                    message: "Views must not touch SQLite directly; use a store/service"))
            }
            if path.contains("myCoder/Sources/"), !isViews,
               !path.contains("myCoder/Sources/Storage/"),
               !path.contains("myCoder/Sources/Core/"),
               sqliteImports.contains(stripped) {
                violations.append(LintViolation(
                    rule: "architecture-sqlite-only-storage", path: path, line: i + 1,
                    message: "Only MyCoderStorage may import SQLite; go through a Storage API, found `\(stripped)`"))
            }
        }
        return violations
    }

    /// - Input: `root` — корень репозитория; `fileManager` — для тестов.
    /// - Output: нарушение на каждый необъявленный файл в корне.
    /// - What: корень — не свалка; каталоги не проверяются.
    /// - Dependencies: `rootAllowedFiles`, FileManager.
    static func rootHygiene(root: URL, fileManager: FileManager = .default) -> [LintViolation] {
        let entries = (try? fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        var violations: [LintViolation] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let isFile = (try? entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile == true else { continue }
            let name = entry.lastPathComponent
            if rootAllowedFiles.contains(name) { continue }
            violations.append(LintViolation(
                rule: "root-no-stray-files", path: name, line: 1,
                message: "stray file in repository root; move it into docs/, scripts/ or myCoder/"))
        }
        return violations
    }
}
