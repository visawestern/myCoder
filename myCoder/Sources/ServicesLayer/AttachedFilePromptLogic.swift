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
    /// Скрытая строка с абсолютным путём вложения: по ней следующие ходы
    /// находят файл после перезапуска (сами `Message.files` в базе не живут).
    package static let pathMarkerPrefix = "<!-- myCoder-attached-file: "
    package static let pathMarkerSuffix = " -->"
    /// Подзаголовок группы файлов из прошлых сообщений чата.
    package static let priorHeading = "Приложены ранее в этом чате — содержимое текущее, перечитано с диска перед этим ходом:"
    /// Общий потолок на файлы из прошлых сообщений: старое вложение не
    /// должно съедать бюджет хода; сверх него — только имя и путь.
    package static let maxPriorTotalBytes = 192 * 1024
    /// Сколько прошлых вложений вообще рассматривать (самые свежие).
    package static let maxPriorFiles = 8

    /// - Input: вложения композера и корень проекта (может быть пустым).
    /// - Output: секция для промпта, пути вложенных файлов, предупреждение.
    /// - What: читает файлы локально; ≤64 КБ — целиком (чтобы модель не
    ///   перечитывала их инструментами), больше/не читается — пометка в
    ///   секции и предупреждение, без молчаливой обрезки.
    /// - Dependencies: `maxFileBytes`, `FileManager`, `Data(contentsOf:)`.
    package static func read(files: [FileInfo],
                             priorFiles: [FileInfo] = [],
                             projectRoot: String,
                             maxBytes: Int = maxFileBytes,
                             maxPriorBytes: Int = maxPriorTotalBytes,
                             language: AppLanguage = .russian) -> AttachedFilePrompt {
        let ru = language == .russian
        let currentPaths = Set(files.compactMap { $0.path.map(standardized) })
        let prior = priorFiles.filter { file in
            guard let path = file.path, !path.isEmpty else { return false }
            return !currentPaths.contains(standardized(path))
        }
        guard !files.isEmpty || !prior.isEmpty else {
            return AttachedFilePrompt(section: nil, includedPaths: [], warning: nil)
        }
        var blocks: [String] = []
        var markers: [String] = []
        var includedPaths: [String] = []
        var warnings: [String] = []
        var anyIncluded = false
        for file in files {
            if let path = file.path, !path.isEmpty {
                markers.append(pathMarkerPrefix + standardized(path) + pathMarkerSuffix)
            }
            guard let path = file.path, !path.isEmpty else {
                blocks.append(ru ? "### \(file.name) — не прочитан: путь не указан" : "### \(file.name) — unreadable: no path")
                warnings.append("Файл \(file.name) не прочитан: путь не указан.")
                continue
            }
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try FileManager.default.attributesOfItem(atPath: path)
            } catch {
                blocks.append(ru ? "### \(file.name) — не прочитан: \(error.localizedDescription)" : "### \(file.name) — unreadable: \(error.localizedDescription)")
                warnings.append("Файл \(file.name) не прочитан: \(error.localizedDescription)")
                continue
            }
            let limitKB = max(1, (maxBytes + 1023) / 1024)
            if let size = attributes[.size] as? NSNumber, size.intValue > maxBytes {
                blocks.append(
                    ru ? "### \(file.name) — целиком не включён: файл больше лимита \(limitKB) КБ (\(size.intValue) байт). "
                        + "Точечный фрагмент может быть приведён выше; дочитай файл инструментом, если нужен целиком."
                        : "### \(file.name) — above the \(limitKB) KB limit. Only an excerpt may be present. Read with a tool if needed."
                )
                warnings.append("Файл \(file.name) больше лимита \(limitKB) КБ: целиком не включён в промпт.")
                continue
            }
            let url = URL(fileURLWithPath: path)
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                blocks.append(ru ? "### \(file.name) — не прочитан: \(error.localizedDescription)" : "### \(file.name) — unreadable: \(error.localizedDescription)")
                warnings.append("Файл \(file.name) не прочитан: \(error.localizedDescription)")
                continue
            }
            if data.count > maxBytes {
                blocks.append(
                    ru ? "### \(file.name) — целиком не включён: файл больше лимита \(limitKB) КБ (\(data.count) байт). "
                        + "Точечный фрагмент может быть приведён выше; дочитай файл инструментом, если нужен целиком."
                        : "### \(file.name) — above the \(limitKB) KB limit. Only an excerpt may be present. Read with a tool if needed."
                )
                warnings.append("Файл \(file.name) больше лимита \(limitKB) КБ: целиком не включён в промпт.")
                continue
            }
            guard let content = String(data: data, encoding: .utf8) else {
                blocks.append(ru ? "### \(file.name) — не включён: не текст UTF-8" : "### \(file.name) — omitted: not UTF-8 text")
                warnings.append("Файл \(file.name) не прочитан: это не текст UTF-8.")
                continue
            }
            anyIncluded = true
            let fence = codeFence(for: content)
            blocks.append("### \(file.name)\n\(fence)\n\(content)\n\(fence)")
            includedPaths.append(contentsOf: pathForms(path: path, projectRoot: projectRoot))
        }
        var priorBlocks: [String] = []
        var priorUsed = 0
        for file in prior {
            guard let path = file.path else { continue }
            let absolute = standardized(path)
            guard let data = FileManager.default.contents(atPath: absolute) else {
                priorBlocks.append(ru ? "### \(file.name) — приложен ранее, сейчас не читается (удалён или перемещён): \(absolute)" : "### \(file.name) — earlier attachment unavailable (removed or moved): \(absolute)")
                continue
            }
            guard data.count <= maxBytes, priorUsed + data.count <= maxPriorBytes,
                  let content = String(data: data, encoding: .utf8) else {
                priorBlocks.append(ru ? "### \(file.name) — приложен ранее, целиком не включён (лимит вложений хода); дочитай инструментом: \(absolute)" : "### \(file.name) — earlier attachment omitted (turn budget). Read with a tool if needed: \(absolute)")
                continue
            }
            priorUsed += data.count
            anyIncluded = true
            let fence = codeFence(for: content)
            priorBlocks.append("### \(file.name)\n\(fence)\n\(content)\n\(fence)")
            includedPaths.append(contentsOf: pathForms(path: absolute, projectRoot: projectRoot))
        }
        var lines: [String] = markers
        if anyIncluded {
            lines.append(ru ? "Каждый файл приложен целиком — перечитывать инструментами не нужно." : "The following files are included in full. There is no need to reread them.")
        }
        lines.append(contentsOf: blocks)
        if !priorBlocks.isEmpty {
            lines.append(ru ? priorHeading : "Earlier attachments in this chat, read again from disk for this turn:")
            lines.append(contentsOf: priorBlocks)
        }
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
    package static func applying(_ section: ContextSection?, to text: String, language: AppLanguage = .russian) -> String {
        guard let section, !section.body.isEmpty else { return text }
        let block = "## \(ContextPromptLabels.title(section.title, language: language))\n\(section.body)"
        return text.isEmpty ? block : block + "\n\n" + text
    }

    /// - Input: текст пользовательского хода и сохранённые части сообщения.
    /// - Output: текст для истории с короткой пометкой о приложенных файлах.
    /// - What: история хранит только факт вложения («приложены: a.html»),
    ///   а не снимок файла. Полный снимок в истории дробился сжатием истории
    ///   на сотни ложных «тезисов», обрезался до 600 символов и к тому же
    ///   устаревал после правок; содержимое теперь каждый ход перечитывается
    ///   с диска (`priorFiles` в `read`).
    /// - Dependencies: `historySection(in:)`, `attachedNames(in:)`.
    package static func historyContent(content: String, parts: [MessagePartContent]) -> String {
        let names = parts.flatMap { part -> [String] in
            guard case .compiledContext(let auditText) = part,
                  let section = historySection(in: auditText) else { return [] }
            return attachedNames(in: section)
        }
        guard !names.isEmpty else { return content }
        return content + "\n\n[Приложены файлы: \(names.joined(separator: ", "))]"
    }

    /// - Input: секция вложений между маркерами.
    /// - Output: имена файлов текущего хода (без группы «приложены ранее»).
    /// - What: заголовки `### имя[ — пометка]` до подзаголовка прошлых вложений.
    /// - Dependencies: `priorHeading`.
    private static func attachedNames(in section: String) -> [String] {
        var names: [String] = []
        var insideFence: String?
        for line in section.components(separatedBy: "\n") {
            if let fence = insideFence {
                if line == fence { insideFence = nil }
                continue
            }
            if line.hasPrefix("````") || line.hasPrefix("```") {
                insideFence = line
                continue
            }
            if line == priorHeading { break }
            guard line.hasPrefix("### ") else { continue }
            let title = String(line.dropFirst(4))
            let name = title.components(separatedBy: " — ").first ?? title
            if !name.isEmpty { names.append(name) }
        }
        return names
    }

    /// - Input: сообщения чата (файлы и части), самое старое первым.
    /// - Output: файлы, приложенные пользователем в этих сообщениях, самые
    ///   свежие первыми, без повторов, не больше `maxPriorFiles`.
    /// - What: путь берётся из `Message.files` (живёт в памяти сессии) и из
    ///   скрытых маркеров в аудите пака (переживает перезапуск).
    /// - Dependencies: `pathMarkerPrefix`, `historySection(in:)`.
    package static func priorFiles(in messages: [(files: [FileInfo]?, parts: [MessagePartContent])],
                                   limit: Int = maxPriorFiles) -> [FileInfo] {
        var result: [FileInfo] = []
        var seen = Set<String>()
        for message in messages.reversed() {
            var paths = (message.files ?? []).compactMap(\.path)
            for part in message.parts {
                guard case .compiledContext(let auditText) = part,
                      let section = historySection(in: auditText) else { continue }
                paths.append(contentsOf: markedPaths(in: section))
            }
            for path in paths where !path.isEmpty {
                let absolute = standardized(path)
                guard seen.insert(absolute).inserted else { continue }
                let name = (absolute as NSString).lastPathComponent
                let type = FileType.from(ext: (absolute as NSString).pathExtension)
                result.append(FileInfo(name: name, type: type, path: absolute))
                if result.count >= limit { return result }
            }
        }
        return result
    }

    /// - Input: секция вложений.
    /// - Output: абсолютные пути из скрытых маркеров.
    /// - What: строки вида `<!-- myCoder-attached-file: путь -->`.
    /// - Dependencies: `pathMarkerPrefix`, `pathMarkerSuffix`.
    private static func markedPaths(in section: String) -> [String] {
        section.components(separatedBy: "\n").compactMap { line in
            guard line.hasPrefix(pathMarkerPrefix), line.hasSuffix(pathMarkerSuffix) else { return nil }
            let path = line.dropFirst(pathMarkerPrefix.count).dropLast(pathMarkerSuffix.count)
            return path.isEmpty ? nil : String(path)
        }
    }

    /// - Input: путь с диска.
    /// - Output: нормализованный абсолютный путь.
    /// - What: убирает `.`/`..`, чтобы один файл сравнивался как один.
    /// - Dependencies: `URL.standardizedFileURL`.
    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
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
        let detailedDrop = pack.detailedDrop
        let text = TurnContextCompiler.render(
            sections: sections,
            unknowns: pack.unknowns,
            dropped: manifest.dropped,
            detailedDrop: detailedDrop, language: pack.language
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
            systemPrompt: pack.systemPrompt, language: pack.language, detailedDrop: detailedDrop
        )
    }
}
