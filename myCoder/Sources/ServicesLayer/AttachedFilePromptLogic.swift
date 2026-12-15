import Foundation

import MyCoderCore
import MyCoderStorage

/// Результат чтения приложенных пользователем файлов для одного хода.
package struct AttachedFilePrompt: Equatable, Sendable {
    /// Секция промпта с полными файлами и пометками о непрочитанных.
    package let section: ContextSection?
    /// Пути вложенных файлов (абсолютная и относительная к проекту формы):
    /// по ним из пака убираются excerpt'ы тех же файлов.
    package let includedPaths: [String]
    /// Видимое предупреждение о файлах, которые не удалось вложить.
    package let warning: String?

    package init(section: ContextSection?, includedPaths: [String], warning: String?) {
        self.section = section
        self.includedPaths = includedPaths
        self.warning = warning
    }

    /// - Input: нет.
    /// - Output: true, если вложений нет и секция не создавалась.
    /// - What: быстрый признак «вкладывать нечего»; для файлов с ошибкой
    ///   секция с честными пометками всё равно создаётся.
    /// - Dependencies: нет.
    package var isEmpty: Bool { section == nil }
}

/// Вложение приложенных файлов в промпт целиком.
package enum AttachedFilePromptLogic {
    /// Потолок размера одного вложения: больше не вкладываем, а честно
    /// говорим модели и пользователю.
    package static let maxFileBytes = 64 * 1024
    /// Заголовок секции промпта с приложенными файлами.
    package static let sectionTitle = "Приложенные файлы"
    /// Маркеры помогают вернуть полное вложение из сохранённого аудита
    /// при построении следующих ходов чата.
    package static let historyStart = "<!-- myCoder-attached-files:start -->"
    package static let historyEnd = "<!-- myCoder-attached-files:end -->"

    /// - Input: вложения композера и корень проекта (может быть пустым).
    /// - Output: секция для промпта, пути вложенных файлов, предупреждение.
    /// - What: читает файлы локально; ≤64 КБ — целиком (чтобы модель не
    ///   перечитывала их инструментами), больше/не читается — пометка в
    ///   секции и предупреждение, без молчаливой обрезки.
    /// - Dependencies: `maxFileBytes`, `FileManager`, `Data(contentsOf:)`.
    package static func read(files: [FileInfo],
                             projectRoot: String,
                             maxBytes: Int = maxFileBytes) -> AttachedFilePrompt {
        guard !files.isEmpty else {
            return AttachedFilePrompt(section: nil, includedPaths: [], warning: nil)
        }
        var blocks: [String] = []
        var includedPaths: [String] = []
        var warnings: [String] = []
        var anyIncluded = false
        for file in files {
            guard let path = file.path, !path.isEmpty else {
                blocks.append("### \(file.name) — не прочитан: путь не указан")
                warnings.append("Файл \(file.name) не прочитан: путь не указан.")
                continue
            }
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try FileManager.default.attributesOfItem(atPath: path)
            } catch {
                blocks.append("### \(file.name) — не прочитан: \(error.localizedDescription)")
                warnings.append("Файл \(file.name) не прочитан: \(error.localizedDescription)")
                continue
            }
            let limitKB = max(1, (maxBytes + 1023) / 1024)
            if let size = attributes[.size] as? NSNumber, size.intValue > maxBytes {
                blocks.append(
                    "### \(file.name) — целиком не включён: файл больше лимита \(limitKB) КБ (\(size.intValue) байт). "
                        + "Точечный фрагмент может быть приведён выше; дочитай файл инструментом, если нужен целиком."
                )
                warnings.append("Файл \(file.name) больше лимита \(limitKB) КБ: целиком не включён в промпт.")
                continue
            }
            let url = URL(fileURLWithPath: path)
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                blocks.append("### \(file.name) — не прочитан: \(error.localizedDescription)")
                warnings.append("Файл \(file.name) не прочитан: \(error.localizedDescription)")
                continue
            }
            if data.count > maxBytes {
                blocks.append(
                    "### \(file.name) — целиком не включён: файл больше лимита \(limitKB) КБ (\(data.count) байт). "
                        + "Точечный фрагмент может быть приведён выше; дочитай файл инструментом, если нужен целиком."
                )
                warnings.append("Файл \(file.name) больше лимита \(limitKB) КБ: целиком не включён в промпт.")
                continue
            }
            guard let content = String(data: data, encoding: .utf8) else {
                blocks.append("### \(file.name) — не включён: не текст UTF-8")
                warnings.append("Файл \(file.name) не прочитан: это не текст UTF-8.")
                continue
            }
            anyIncluded = true
            let fence = codeFence(for: content)
            blocks.append("### \(file.name)\n\(fence)\n\(content)\n\(fence)")
            includedPaths.append(contentsOf: pathForms(path: path, projectRoot: projectRoot))
        }
        var lines: [String] = []
        if anyIncluded {
            lines.append("Каждый файл приложен целиком — перечитывать инструментами не нужно.")
        }
        lines.append(contentsOf: blocks)
        let body = historyStart + "\n" + lines.joined(separator: "\n") + "\n" + historyEnd
        let warning = warnings.isEmpty ? nil : warnings.joined(separator: "\n")
        return AttachedFilePrompt(
            section: ContextSection(title: sectionTitle, body: body),
            includedPaths: includedPaths,
            warning: warning
        )
    }

    /// - Input: путь вложения с диска и корень проекта.
    /// - Output: абсолютная нормализованная форма и, если файл внутри
    ///   проекта, путь относительно корня (форма кандидатов индекса).
    /// - What: даёт обе формы, чтобы дедупликация excerpt'ов срабатывала и
    ///   по путям индекса, и по абсолютным путям вложений.
    /// - Dependencies: `URL.standardizedFileURL`.
    package static func pathForms(path: String, projectRoot: String) -> [String] {
        let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
        guard !projectRoot.isEmpty else { return [absolute, path] }
        let root = URL(fileURLWithPath: projectRoot).standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        var forms = [absolute, path]
        if absolute.hasPrefix(prefix) {
            forms.append(String(absolute.dropFirst(prefix.count)))
        }
        return Array(Set(forms)).sorted()
    }

    /// - Input: текст вложенного файла.
    /// - Output: Markdown fence, длиннее любой последовательности backtick'ов
    ///   в самом файле.
    /// - What: сохраняет содержимое с любыми обычными тройными/четверными
    ///   backtick-блоками внутри, не закрывая внешний блок преждевременно.
    /// - Dependencies: нет.
    private static func codeFence(for text: String) -> String {
        var longestRun = 0
        var currentRun = 0
        for character in text {
            if character == "`" {
                currentRun += 1
                longestRun = max(longestRun, currentRun)
            } else {
                currentRun = 0
            }
        }
        return String(repeating: "`", count: max(4, longestRun + 1))
    }

    /// - Input: секция вложений (может быть nil) и текст запроса.
    /// - Output: текст для модели с секцией вложений в начале (или исходный
    ///   текст, если секции нет).
    /// - What: для ходов без пака (контекст выключен, нет проекта, история
    ///   чата) — вложение всё равно обязано дойти до модели.
    /// - Dependencies: `sectionTitle`.
    package static func applying(_ section: ContextSection?, to text: String) -> String {
        guard let section, !section.body.isEmpty else { return text }
        let block = "## \(section.title)\n\(section.body)"
        return text.isEmpty ? block : block + "\n\n" + text
    }

    /// - Input: текст пользовательского хода и сохранённые части сообщения.
    /// - Output: текст для истории, дополненный полными файлами из аудита.
    /// - What: извлекает только секции с собственными маркерами; прочие
    ///   compiled-context пакеты не копируются повторно.
    /// - Dependencies: `historyStart`, `historyEnd`, `MessagePartContent`.
    package static func historyContent(content: String, parts: [MessagePartContent]) -> String {
        let sections = parts.compactMap { part -> String? in
            guard case .compiledContext(let auditText) = part else { return nil }
            return historySection(in: auditText)
        }
        guard !sections.isEmpty else { return content }
        return content + "\n\n" + sections.joined(separator: "\n\n")
    }

    /// - Input: сохранённый аудит полного пакета.
    /// - Output: секция приложения с разделителями, либо nil для старых
    ///   сообщений и пакетов без полных вложений.
    /// - What: извлекает только текст между уникальными маркерами вложения.
    /// - Dependencies: `historyStart`, `historyEnd`.
    private static func historySection(in auditText: String) -> String? {
        guard let start = auditText.range(of: historyStart),
              let end = auditText.range(of: historyEnd, range: start.upperBound..<auditText.endIndex),
              start.upperBound <= end.lowerBound else { return nil }
        return String(auditText[start.lowerBound..<end.upperBound])
    }

    /// - Input: собранный пак, секция вложений и пути вложенных целиком файлов.
    /// - Output: пак, из которого убраны excerpt'ы вложенных файлов и их
    ///   цитаты, а секция вложений добавлена и текст перерисован.
    /// - What: убирает дубль «файл целиком + кусок того же файла» и держит
    ///   `text`/`auditText` согласованными с секциями и манифестом.
    /// - Dependencies: `TurnContextCompiler.render`, `ContextDeduplication.filePath`.
    package static func applied(_ prompt: AttachedFilePrompt,
                                to pack: CompiledContextPack) -> CompiledContextPack {
        guard let section = prompt.section, !section.body.isEmpty else { return pack }
        let included = Set(prompt.includedPaths)
        let sections = pack.sections
            .filter { section in
                guard let path = ContextDeduplication.filePath(in: section) else { return true }
                return !included.contains(path)
            }
            + [section]
        let citations = pack.citations.filter { !included.contains($0.path) }
        let manifest = ContextManifest(
            included: pack.manifest.included.filter { !included.contains($0) },
            dropped: pack.manifest.dropped.filter { !included.contains($0.path) },
            considered: pack.manifest.considered
        )
        let detailedDrop = !pack.text.contains("полный список в манифесте")
        let text = TurnContextCompiler.render(
            sections: sections,
            unknowns: pack.unknowns,
            dropped: manifest.dropped,
            detailedDrop: detailedDrop
        )
        return CompiledContextPack(
            sections: sections,
            citations: citations,
            unknowns: pack.unknowns,
            manifest: manifest,
            estimatedTokens: (text.utf8.count + TurnContextCompiler.bytesPerToken - 1) / TurnContextCompiler.bytesPerToken,
            text: text,
            memoryIDs: pack.memoryIDs,
            ledgerSummary: pack.ledgerSummary,
            planStatus: pack.planStatus,
            systemPrompt: pack.systemPrompt
        )
    }
}
