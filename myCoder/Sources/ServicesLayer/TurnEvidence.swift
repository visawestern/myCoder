import Foundation

import MyCoderCore
import MyCoderStorage
/// Context assembly with an admitted saved-chat scope is not index maintenance.
package enum TurnContextGraphRead: Sendable {
    case maintenance
    case owned(database: DatabaseManager, scope: OrdinaryStoredHistoryScope?)
}

/// Evidence that belongs to EVERY turn but was missing from the pack:
/// the project's own instructions (AGENTS.md / PERCH.md / CLAUDE.md), the
/// skill whose SKILL.md actually matches the request, and the real code-graph
/// neighbours of the symbols the user named.
///
/// Everything here is read from disk and filtered by the user's own words —
/// no model, no invented content. When a source is absent the section is
/// absent, so the pack never claims evidence it does not have.
package enum TurnEvidence {

    /// Instruction files, in priority order. The first one that exists wins:
    /// two competing rule sets in one pack would contradict each other.
    package static let instructionFileNames = ["AGENTS.md", "PERCH.md", "CLAUDE.md", "miagents.md"]

    package static let maxInstructionBytes = 4_000
    package static let maxSkillBytes = 2_000
    package static let maxSkills = 3
    package static let maxGraphHits = 6

    // MARK: - Instructions + skills

    /// Project instructions plus the single best matching skill. Returns an
    /// empty array when neither exists — the caller then adds no section.
    /// - Input: `projectPath` — String, `query` — String, `skillsDirectory` — URL?
    /// - Output: [ContextSection]
    /// - What: Project instructions plus the single best matching skill. Returns an empty array when neither exists — the caller then adds no section.
    /// - Dependencies: `ContextSection`
    package static func instructions(projectPath: String,
                             query: String,
                             skillsDirectory: URL?) -> [ContextSection] {
        var sections: [ContextSection] = []
        if let project = projectInstructions(projectPath: projectPath) {
            sections.append(project)
        }
        sections.append(contentsOf: matchingSkills(query: query, skillsDirectory: skillsDirectory))
        return sections
    }

    /// The project's rule file, bounded. A file that is unreadable is skipped
    /// rather than reported as an empty instruction set.
    /// - Input: `projectPath` — String
    /// - Output: ContextSection?
    /// - What: The project's rule file, bounded. A file that is unreadable is skipped rather than reported as an empty instruction set.
    /// - Dependencies: `ContextSection`
    package static func projectInstructions(projectPath: String) -> ContextSection? {
        guard !projectPath.isEmpty else { return nil }
        let root = URL(fileURLWithPath: projectPath)
        for name in instructionFileNames {
            let url = root.appendingPathComponent(name)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            return ContextSection(
                title: "Инструкции проекта (\(name))",
                body: bounded(trimmed, bytes: maxInstructionBytes)
            )
        }
        return nil
    }

    /// Skills whose name or SKILL.md body matches the request. Ranking is by
    /// how many query terms hit, so a skill named after the language wins over
    /// one that merely mentions it once.
    /// - Input: `query` — String, `skillsDirectory` — URL?
    /// - Output: [ContextSection]
    /// - What: Skills whose name or SKILL.md body matches the request. Ranking is by how many query terms hit, so a skill named after the language wins over one that merely mentions it once.
    /// - Dependencies: `ContextSection`, `FileManager.default`, `SKILL.md`
    package static func matchingSkills(query: String, skillsDirectory: URL?) -> [ContextSection] {
        guard let skillsDirectory else { return [] }
        let terms = queryTerms(query)
        guard !terms.isEmpty else { return [] }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: skillsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var scored: [(score: Int, id: String, body: String)] = []
        for entry in entries {
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDir else { continue }
            let skillFile = entry.appendingPathComponent("SKILL.md")
            guard let text = try? String(contentsOf: skillFile, encoding: .utf8) else { continue }
            let id = entry.lastPathComponent
            let haystack = (id + "\n" + text).lowercased()
            let score = terms.reduce(0) { partial, term in
                partial + (haystack.contains(term) ? 1 : 0)
            }
            guard score > 0 else { continue }
            scored.append((score, id, text))
        }
        return scored
            .sorted { left, right in
                if left.score != right.score { return left.score > right.score }
                return left.id < right.id
            }
            .prefix(maxSkills)
            .map { entry in
                ContextSection(
                    title: "Скилл: \(entry.id)",
                    body: bounded(entry.body.trimmingCharacters(in: .whitespacesAndNewlines),
                                  bytes: maxSkillBytes)
                )
            }
    }

    package struct SkillEntry {
        package let id: String
        package let summary: String

        package init(id: String, summary: String) {
            self.id = id
            self.summary = summary
        }

    }

    /// Catalog cap. The user installed the full OpenCode skill set (100+),
    /// so 64 was too small — the planner could not even see all installed
    /// skills. Bumped to 128.
    package static let maxSkillCatalog = 128

    /// - Input: каталог навыков.
    /// - Output: каталог навыков, отсортированный по имени.
    /// - What: читает подкаталоги с SKILL.md и собирает записи.
    /// - Dependencies: `FileManager`, `SkillEntry`.
    package static func skillCatalog(directory: URL) -> [SkillEntry] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory,
                       includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return entries.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let text = try? String(contentsOf: url.appendingPathComponent("SKILL.md"), encoding: .utf8) else { return nil }
            return SkillEntry(id: url.lastPathComponent, summary: String(text.prefix(240)))
        }.prefix(maxSkillCatalog).map { $0 }
    }

    /// - Input: id навыков и каталог.
    /// - Output: секции контекста с содержимым выбранных навыков.
    /// - What: пересекает id с каталогом, сортирует, ограничивает число и байты.
    /// - Dependencies: `skillCatalog`, `bounded`, `maxSkills`, `maxSkillBytes`.
    package static func selectedSkills(ids: [String], directory: URL?) -> [ContextSection] {
        guard let directory else { return [] }
        let catalog = Set(skillCatalog(directory: directory).map(\.id))
        return Array(Set(ids)).sorted().filter { catalog.contains($0) }.prefix(maxSkills).compactMap { id in
            guard let text = try? String(contentsOf: directory.appendingPathComponent(id).appendingPathComponent("SKILL.md"), encoding: .utf8) else { return nil }
            return ContextSection(title: "Скилл: \(id)", body: bounded(text, bytes: maxSkillBytes))
        }
    }

    // MARK: - Code graph

    /// Real graph evidence: the symbols matching the request plus their
    /// neighbours (who calls them, what they call, what tests them). This is
    /// the part the flat context board cannot give — it has symbols but no
    /// edges.
    ///
    /// - Input: корень проекта, запрос, записи индекса и `focusTerms` —
    ///   имена символов и файлов отобранных кандидатов.
    /// - Output: секция «Граф кода».
    /// - What: F3 — запрос на русском почти никогда не совпадает с именами
    ///   символов, и граф выходил пустым, хотя кандидаты уже найдены по
    ///   тексту. Тогда граф строится по символам/файлам кандидатов.
    /// - Dependencies: `CodeIndexService.search`, `graphFocusQuery`.
    package static func graph(projectPath: String,
                      query: String,
                      records: [FileIndexRecord],
                      focusTerms: [String] = [], language: AppLanguage = .russian,
                      graphRead: TurnContextGraphRead = .maintenance) throws -> ContextSection {
        let evidence = try graphEvidence(projectPath: projectPath, query: query, records: records,
                                         focusQuery: graphFocusQuery(focusTerms), graphRead: graphRead)
        let records = evidence.records
        guard !records.isEmpty else { return ContextSection(title: ContextSection.codeGraphTitle, body: "") }
        let hits = evidence.hits ?? []
        guard !hits.isEmpty else {
            // Проект может состоять из файлов без извлекаемых символов под
            // этот запрос (standalone HTML и т.п.): показываем совпавшие
            // файлы индекса вместо честного, но бесполезного «граф пуст».
            let files = graphFallbackFiles(query: query, records: records)
            let unavailable = evidence.hits == nil
            let gap = language == .russian ? "Граф отсутствует или устарел." : "Code graph is missing or stale."
            guard !files.isEmpty else {
                let body = unavailable ? gap : (language == .russian ? "нет символов, подходящих под запрос" : "No matching symbols.")
                return ContextSection(title: ContextSection.codeGraphTitle, body: body)
            }
            let filesHeading = language == .russian ? "Подходящие файлы индекса:" : "Matching indexed files:"
            var lines = [unavailable ? gap + " " + filesHeading
                : (language == .russian ? "Символы по запросу не найдены в графе; файлы индекса, совпадающие с запросом:"
                    : "No matching graph symbols. Matching indexed files:")]
            lines.append(contentsOf: files.map { "- file \($0.path)" })
            return ContextSection(title: ContextSection.codeGraphTitle, body: lines.joined(separator: "\n"))
        }
        var lines: [String] = []
        for hit in hits {
            let symbol = hit.symbol
            lines.append("- \(symbol.kind) \(symbol.name) — \(symbol.path):\(symbol.startLine)-\(symbol.endLine)")
            for neighbor in hit.neighbors {
                let arrow = neighbor.isOutgoing ? "→" : "←"
                let edge = neighbor.edge.rawValue
                let confidence = neighbor.confidence == .exact ? "" : " (\(neighbor.confidence.rawValue))"
                let location = neighbor.startLine.map { ":\($0)" } ?? ""
                lines.append("  \(arrow) \(edge) \(neighbor.name) — \(neighbor.path)\(location)\(confidence)")
            }
        }
        return ContextSection(title: ContextSection.codeGraphTitle, body: lines.joined(separator: "\n"))
    }

    /// - Input: project root, file index, queries and the explicit read/maintenance route.
    /// - Output: live records and matching graph hits (nil means no fresh graph).
    /// - What: only standalone maintenance may prune or rebuild; outgoing context reads its admitted database.
    /// - Dependencies: PointContextIndexLogic, CodeIndexService and DatabaseManager.
    private static func graphEvidence(projectPath: String, query: String, records: [FileIndexRecord],
                                      focusQuery: String, graphRead: TurnContextGraphRead)
        throws -> (records: [FileIndexRecord], hits: [CodeSearchHit]?) {
        switch graphRead {
        case .maintenance:
            let live = PointContextIndexLogic.reconciled(records, projectPath: projectPath)
            guard !live.isEmpty else { return (live, []) }
            var hits = try CodeIndexService.search(projectPath: projectPath, query: query,
                                                   limit: maxGraphHits, records: live)
            if hits.isEmpty, !focusQuery.isEmpty {
                hits = try CodeIndexService.search(projectPath: projectPath, query: focusQuery,
                                                   limit: maxGraphHits, records: live)
            }
            return (live, hits)
        case .owned(let database, let scope):
            guard !records.isEmpty else { return ([], []) }
            guard let scope, scope.owner.storedDirectory.utf8.elementsEqual(projectPath.utf8)
            else { throw OrdinaryStoredHistoryReadError.invalidOwner }
            try database.requirePreparedDirectProjectMemory(scope)
            let live = OwnedPointGraphFiles.reconciled(records, projectPath: projectPath)
            guard !live.isEmpty else { return (live, []) }
            let hits = try database.searchExistingDirectContextGraph(scope, records: live, query: query,
                                                                    focusQuery: focusQuery, limit: maxGraphHits)
            return (live, hits)
        }
    }

    /// F3: запасной запрос графа из имён кандидатов.
    ///
    /// - Input: имена символов и пути файлов кандидатов.
    /// - Output: строка терминов (до 12) или пустая строка.
    /// - What: путь сводится к имени файла без расширения, повторы и
    ///   короткие куски отбрасываются.
    /// - Dependencies: нет.
    package static func graphFocusQuery(_ focusTerms: [String]) -> String {
        var seen = Set<String>()
        var terms: [String] = []
        for raw in focusTerms {
            let name = (raw as NSString).lastPathComponent
            let stem = (name as NSString).deletingPathExtension
            let term = stem.trimmingCharacters(in: .whitespacesAndNewlines)
            guard term.count >= 3, seen.insert(term.lowercased()).inserted else { continue }
            terms.append(term)
            if terms.count >= 12 { break }
        }
        return terms.joined(separator: " ")
    }

    /// Файлы индекса, совпадающие с запросом, когда символы не нашлись:
    /// вхождение термина в путь весит больше, чем в текст.
    ///
    /// - Input: запрос и записи файлового индекса проекта.
    /// - Output: до 8 файлов, ранжированных по числу совпадений терминов.
    /// - What: проект из одних файлов не должен выглядеть как «граф пуст»,
    ///   если его файлы есть в индексе и совпадают с запросом.
    /// - Dependencies: `CodeIndexQuery.terms`.
    package static func graphFallbackFiles(query: String, records: [FileIndexRecord]) -> [FileIndexRecord] {
        let terms = CodeIndexQuery.terms(query)
        guard !terms.isEmpty else { return [] }
        return records
            .map { record -> (record: FileIndexRecord, score: Int) in
                let path = record.path.lowercased()
                let text = (record.searchableText ?? "").lowercased()
                var score = 0
                for term in terms {
                    if path.contains(term) { score += 3 }
                    if text.contains(term) { score += 1 }
                }
                return (record, score)
            }
            .filter { $0.score > 0 }
            .sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                return $0.record.path < $1.record.path
            }
            .prefix(8)
            .map(\.record)
    }

    /// Explicit gap section used when the graph build exceeded its budget. The
    /// pack must say so honestly instead of silently dropping the section, so
    /// the model sees why the graph is missing (bюджет стадии графа).
    /// - Input: `reason` — String
    /// - Output: ContextSection
    /// - What: Explicit gap section used when the graph build exceeded its budget. The pack must say so honestly instead of silently dropping the section, so the model sees why the graph is missing (bюджет стадии графа).
    /// - Dependencies: `ContextSection`, `ContextSection.codeGraphTitle`
    package static func graphGap(reason: String) -> ContextSection {
        ContextSection(title: ContextSection.codeGraphTitle, body: reason)
    }

    // MARK: - Pieces

    /// Query terms for matching: lowercased words of three or more characters.
    /// Short words carry no signal and would match every skill.
    /// - Input: `query` — String
    /// - Output: [String]
    /// - What: Query terms for matching: lowercased words of three or more characters. Short words carry no signal and would match every skill.
    /// - Dependencies: нет
    package static func queryTerms(_ query: String) -> [String] {
        var terms: [String] = []
        var current = ""
        /// - Input: нет.
        /// - Output: нет.
        /// - What: добавляет текущее слово (>=3 символов) в термины, если его нет.
        /// - Dependencies: `current`, `terms`.
        func flush() {
            let word = current.lowercased()
            if word.count >= 3, !terms.contains(word) { terms.append(word) }
            current = ""
        }
        for character in query {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else {
                flush()
            }
        }
        flush()
        return terms
    }

    /// Truncates on a UTF-8 boundary so a multi-byte character is never split.
    /// - Input: `text` — String, `bytes` — Int
    /// - Output: String
    /// - What: Truncates on a UTF-8 boundary so a multi-byte character is never split.
    /// - Dependencies: нет
    package static func bounded(_ text: String, bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var result = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            if used + size > bytes { break }
            result.append(character)
            used += size
        }
        return result + "\n[обрезано]"
    }
}
