import AppKit
import Foundation

import MyCoderCore
import MyCoderStorage
/// Click-to-open for file paths shown in chat messages. A violet inline-code
/// token that resolves to an existing file opens a menu asking which
/// application to open it with (the default handler first, then every app
/// registered for the extension, plus Finder reveal).
package enum ChatFileOpenLogic {
    /// Распознаёт, похож ли токен текста на путь файла/папки.
    ///
    /// - Input: `token` — сырой токен из текста ответа.
    /// - Output: true, если токен похож на путь (префикс `./`/`../`/`/`/`~`,
    ///   содержит `/` или имя с расширением ≤12 букв), и это не URL-схема.
    /// - What: отсекает URL-схемы, переводы строки, backtick и пустые строки,
    ///   чтобы обычный текст не становился кликабельным путём.
    /// - Dependencies: нет (чистая функция).
    package static func looksLikeFilePath(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 512 else { return false }
        guard !trimmed.contains("\n"), !trimmed.contains("`") else { return false }
        let lowered = trimmed.lowercased()
        for scheme in ["http://", "https://", "file://", "mailto:", "ssh://", "ftp://"] where lowered.hasPrefix(scheme) {
            return false
        }
        if trimmed.hasPrefix("./") || trimmed.hasPrefix("../") || trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            return true
        }
        if trimmed.contains("/") {
            return true
        }
        let name = (trimmed as NSString).lastPathComponent
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ext = name[name.index(after: dot)...]
        return !ext.isEmpty && ext.count <= 12 && ext.allSatisfy { $0.isLetter || $0.isNumber }
    }

    /// Разрешает токен в существующий абсолютный путь на диске.
    ///
    /// - Input: `token` — токен из текста; `projectRoot` — корень проекта или nil.
    /// - Output: стандартизованный абсолютный путь, только если файл/папка
    ///   существует; иначе nil.
    /// - What: срезает хвостовую пунктуацию, раскрывает `~`, относительные
    ///   пути разрешает от `projectRoot` (fallback — рабочая папка процесса).
    /// - Dependencies: `FileManager` (проверка существования).
    package static func resolveFilePath(_ token: String, projectRoot: String?) -> String? {
        resolveFilePath(token, projectRoot: projectRoot, homeDirectory: nil)
    }

    /// - Input: file token, optional project root and optional explicit home directory.
    /// - Output: standardized existing absolute path, or nil.
    /// - What: resolves current-user tilde against the explicit home when provided.
    ///   Named-user expansion remains available only in the ordinary system resolver.
    /// - Dependencies: Foundation path resolution and FileManager.
    package static func resolveFilePath(_ token: String, projectRoot: String?, homeDirectory: URL?) -> String? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        // Хвостовая пунктуация (точка/запятая/скобка/кавычка) не является
        // частью имени файла — «App.swift.» → «App.swift».
        var candidateRaw = trimmed
        while let last = candidateRaw.last, ".,;:!?)]}>».»\"'".contains(last) {
            candidateRaw.removeLast()
        }
        guard !candidateRaw.isEmpty else { return nil }
        // Голые имена без расширения допустимы, только если ведут к
        // существующей папке (клик по папке → «Открыть в Finder»).
        let isBareName = !candidateRaw.contains("/") && !candidateRaw.hasPrefix("~")
        if !looksLikeFilePath(candidateRaw) {
            guard isBareName else { return nil }
        }
        var candidate = candidateRaw
        if candidate == "~" || candidate.hasPrefix("~/") {
            let home = homeDirectory?.path ?? ("~" as NSString).expandingTildeInPath
            candidate = home + String(candidate.dropFirst())
        } else if candidate.hasPrefix("~") {
            guard homeDirectory == nil else { return nil }
            candidate = (candidate as NSString).expandingTildeInPath
        }
        if !candidate.hasPrefix("/") {
            if let root = projectRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty {
                candidate = (root as NSString).appendingPathComponent(candidate)
            } else {
                // Fallback для standalone-чатов: рабочая папка процесса (только
                // если файл реально существует — ложных ссылок не создаём).
                let cwd = FileManager.default.currentDirectoryPath
                guard cwd != "/" else { return nil }
                candidate = (cwd as NSString).appendingPathComponent(candidate)
            }
        }
        let standardized = URL(fileURLWithPath: candidate).standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized, isDirectory: &isDirectory) else { return nil }
        return standardized
    }

    /// - Input: `fileURL`.
    /// - Output: приложения, умеющие открыть файл.
    /// - What: спрашивает `NSWorkspace`.
    /// - Dependencies: `NSWorkspace.shared.urlsForApplications`.
    package static func applicationsThatCanOpen(fileURL: URL) -> [URL] {
        NSWorkspace.shared.urlsForApplications(toOpen: fileURL)
    }

    /// - Input: `fileURL`.
    /// - Output: приложение по умолчанию или nil.
    /// - What: спрашивает `NSWorkspace`.
    /// - Dependencies: `NSWorkspace.shared.urlForApplication`.
    package static func defaultApplication(fileURL: URL) -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: fileURL)
    }

    /// - Input: дефолтное приложение и кандидаты.
    /// - Output: список без дублей, дефолт первым.
    /// - What: ставит default в начало и добавляет остальные.
    /// - Dependencies: нет.
    package static func orderedApplications(default defaultApp: URL?, candidates: [URL]) -> [URL] {
        var result: [URL] = []
        if let defaultApp {
            result.append(defaultApp)
        }
        for url in candidates where !result.contains(url) {
            result.append(url)
        }
        return result
    }

    /// - Input: URL приложения.
    /// - Output: имя приложения без расширения (или полное).
    /// - What: берёт lastPathComponent, отбрасывая `.app`.
    /// - Dependencies: нет.
    package static func applicationName(at appURL: URL) -> String {
        let name = appURL.deletingPathExtension().lastPathComponent
        return name.isEmpty ? appURL.lastPathComponent : name
    }

    // MARK: - Единственная точка открытия Finder/приложений (owner report 2026-12-06)
    //
    // Все открытия Finder в приложении обязаны идти через эти швы: тесты
    // передают рекордеры в конкретный вызов, а дефолтные замыкания стоят
    // под `TestRunDetector`-стражей, поэтому ни один тест не открывает окно
    // Finder на машине владельца (раньше `project.finder.open` в тестах
    // звал настоящий `NSWorkspace.open("/tmp")`). Прямые вызовы
    // `NSWorkspace` из Views/App запрещены — это пинится source-scan тестом
    // `ChatFileOpenLogicEdgeTests.finderSeamIsSinglePoint`.

    /// Шов открытия папки в Finder.
    ///
    /// - Input: `url` — папка для открытия.
    /// - Output: нет.
    /// - What: открывает папку; под тест-раннером ничего не делает.
    /// - Dependencies: `NSWorkspace` (production default), в тестах передаётся отдельный рекордер.
    package static let folderOpener: @Sendable (URL) -> Void = { url in
        guard !TestRunDetector.isRunningTests else { return }
        NSWorkspace.shared.open(url)
    }

    /// Шов открытия файла в приложении.
    ///
    /// - Input: `fileURL` — файл; `applicationURL` — приложение или nil (default).
    /// - Output: нет.
    /// - What: открывает файл в приложении (или default); под тест-раннером ничего не делает.
    /// - Dependencies: `NSWorkspace` (production default), в тестах передаётся отдельный рекордер.
    package static let fileOpener: @Sendable (URL, URL?) -> Void = { fileURL, applicationURL in
        guard !TestRunDetector.isRunningTests else { return }
        if let applicationURL {
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([fileURL], withApplicationAt: applicationURL, configuration: configuration)
        } else {
            NSWorkspace.shared.open(fileURL)
        }
    }

    /// Шов «показать в Finder» (активировать окно с выделением файла).
    ///
    /// - Input: `url` — файл для выделения.
    /// - Output: нет.
    /// - What: активирует окно Finder с выделением файла; под тест-раннером ничего не делает.
    /// - Dependencies: `NSWorkspace` (production default), в тестах передаётся отдельный рекордер.
    package static let revealer: @Sendable (URL) -> Void = { url in
        guard !TestRunDetector.isRunningTests else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Шов выделения файла в окне Finder по пути-вьюверу.
    ///
    /// - Input: `path` — абсолютный путь файла.
    /// - Output: нет.
    /// - What: выделяет файл в окне Finder по пути; под тест-раннером ничего не делает.
    /// - Dependencies: `NSWorkspace` (production default), в тестах передаётся отдельный рекордер.
    package static let fileSelector: @Sendable (String) -> Void = { path in
        guard !TestRunDetector.isRunningTests else { return }
        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
    }

    /// Шов открытия каталога в Terminal.
    ///
    /// - Input: `url` — каталог для открытия.
    /// - Output: нет.
    /// - What: `/usr/bin/open -a Terminal <dir>`; под тест-раннером ничего не делает.
    /// - Dependencies: `Process` (production default), в тестах передаётся отдельный рекордер.
    package static let terminalOpener: @Sendable (URL) -> Void = { url in
        guard !TestRunDetector.isRunningTests else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", url.path]
        try? process.run()
    }

    /// Открыть каталог в Terminal через шов `terminalOpener`.
    ///
    /// - Input: `url` — каталог. `perform` — шов конкретного вызова.
    /// - Output: нет.
    /// - What: делегирует шву без собственной логики.
    /// - Dependencies: `terminalOpener`.
    package static func openTerminal(at url: URL, perform: @Sendable (URL) -> Void = terminalOpener) {
        perform(url)
    }

    /// Можно ли открыть файл во внутреннем браузере приложения.
    ///
    /// - Input: URL файла.
    /// - Output: true для html/md/текста/картинок/pdf/json.
    /// - What: чистое правило по расширению (lowercase).
    /// - Dependencies: нет.
    package static func isPreviewableInBrowser(_ url: URL) -> Bool {
        let previewable: Set<String> = [
            "html", "htm", "md", "markdown", "txt", "png", "jpg", "jpeg",
            "gif", "svg", "pdf", "json",
        ]
        return previewable.contains(url.pathExtension.lowercased())
    }

    /// Относительный путь файла от корня проекта, если файл внутри него.
    ///
    /// - Input: абсолютный путь файла; корень проекта.
    /// - Output: путь от корня или nil (нет корня / файл снаружи).
    /// - What: стандартизует оба пути и срезает префикс корня со слэшем.
    /// - Dependencies: нет (чистая функция).
    package static func relativePath(of path: String, from root: String?) -> String? {
        guard let rootRaw = root?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rootRaw.isEmpty else { return nil }
        let standardizedRoot = URL(fileURLWithPath: rootRaw).standardizedFileURL.path
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
        let prefix = "/" + standardizedRoot + "/"
        guard standardizedPath.hasPrefix(prefix) else { return nil }
        return String(standardizedPath.dropFirst(prefix.count))
    }

    /// Открыть папку в Finder через шов `folderOpener`.
    ///
    /// - Input: `url` — папка. `perform` — шов конкретного вызова.
    /// - Output: нет.
    /// - What: делегирует шву без собственной логики.
    /// - Dependencies: `folderOpener`.
    package static func openFolder(_ url: URL, perform: @Sendable (URL) -> Void = folderOpener) {
        perform(url)
    }

    /// Открыть файл через шов `fileOpener`.
    ///
    /// - Input: `fileURL` — файл; `applicationURL` — приложение или nil. `perform` — шов конкретного вызова.
    /// - Output: нет.
    /// - What: делегирует шву без собственной логики.
    /// - Dependencies: `fileOpener`.
    package static func open(fileURL: URL, applicationURL: URL?, perform: @Sendable (URL, URL?) -> Void = fileOpener) {
        perform(fileURL, applicationURL)
    }

    /// - Input: URL локального HTML-файла, выбранного в результатах хода.
    /// - Output: нет.
    /// - What: открывает файл в системном браузере, а не в обработчике .html.
    /// - Dependencies: TurnArtifactActionLogic.openInBrowser, defaultApplication, fileOpener.
    package static func openInSystemBrowser(fileURL: URL) {
        TurnArtifactActionLogic.openInBrowser(fileURL: fileURL, handler: defaultApplication(fileURL:)) { file, browser in
            open(fileURL: file, applicationURL: browser)
        }
    }

    /// Показать файл в Finder через шов `revealer`.
    ///
    /// - Input: `fileURL` — файл. `perform` — шов конкретного вызова.
    /// - Output: нет.
    /// - What: делегирует шву без собственной логики.
    /// - Dependencies: `revealer`.
    package static func revealInFinder(fileURL: URL, perform: @Sendable (URL) -> Void = revealer) {
        perform(fileURL)
    }

    /// Выделить файл в Finder по пути через шов `fileSelector`.
    ///
    /// - Input: `path` — абсолютный путь файла. `perform` — шов конкретного вызова.
    /// - Output: нет.
    /// - What: делегирует шву без собственной логики.
    /// - Dependencies: `fileSelector`.
    package static func selectFile(_ path: String, perform: @Sendable (String) -> Void = fileSelector) {
        perform(path)
    }
}
