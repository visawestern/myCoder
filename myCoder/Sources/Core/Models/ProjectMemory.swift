import Foundation

/// One durable fact about the project, written by the user and reused as
/// evidence on later turns. Memory is not a chat summary: it is a small,
/// inspectable list with a source, so a stale entry can be found and removed.
package struct ProjectMemoryChunk: Equatable, Sendable {
    /// Stable hash of the normalized text: remembering the same fact twice
    /// updates the entry instead of duplicating it.
    package let id: String
    package let projectID: String
    package let kind: String
    package var text: String
    /// Project-relative files the fact is about.
    package var files: [String]
    /// Lowercased identifiers the fact mentions (entities/tags).
    package var tags: [String]
    /// The chat message this came from, when it did.
    package var sourceMessageID: String?
    package let createdAt: Int64
    package var updatedAt: Int64
    package init(id: String, projectID: String, kind: String, text: String, files: [String], tags: [String], sourceMessageID: String? = nil, createdAt: Int64, updatedAt: Int64) {
        self.id = id
        self.projectID = projectID
        self.kind = kind
        self.text = text
        self.files = files
        self.tags = tags
        self.sourceMessageID = sourceMessageID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

package enum ProjectMemoryExtraction {

    package static let kinds = ["fact", "decision", "preference", "task"]

    /// Turns `/remember <text>` into a chunk. Returns nil for empty input —
    /// an empty command must not create an empty memory.
    /// - Input: текст факта, путь проекта, файлы, источник
    /// - Output: чанк памяти или nil для пустого текста
    /// - What: нормализует текст, детектирует файлы/теги и вид факта
    /// - Dependencies: `isSafeProjectPath`
    package static func chunk(text: String,
                      projectPath: String,
                      files: [String] = [],
                      sourceMessageID: String? = nil,
                      now: Int64 = Int64(Date().timeIntervalSince1970),
                      fileManager: FileManager = .default) -> ProjectMemoryChunk? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let plan = ContextQueryPlanner.plan(for: trimmed)
        var detectedFiles: [String] = []
        for path in files + plan.files {
            guard isSafeProjectPath(path, projectPath: projectPath, fileManager: fileManager) else { continue }
            if !detectedFiles.contains(path) { detectedFiles.append(path) }
        }

        var tags: [String] = []
        for symbol in plan.symbols {
            let lower = symbol.lowercased()
            if !tags.contains(lower) { tags.append(lower) }
        }

        return ProjectMemoryChunk(
            id: stableID(for: trimmed),
            projectID: projectPath,
            kind: kind(for: trimmed),
            text: trimmed,
            files: detectedFiles,
            tags: tags,
            sourceMessageID: sourceMessageID,
            createdAt: now,
            updatedAt: now
        )
    }

    /// `decision:` / `предпочтение:` style prefixes let the user say what kind
    /// of fact this is without a separate flag.
    /// - Input: текст факта
    /// - Output: вид из `kinds`
    /// - What: префикс текста определяет вид
    /// - Dependencies: нет
    package static func kind(for text: String) -> String {
        let lower = text.lowercased()
        if lower.hasPrefix("decision") || lower.hasPrefix("решение") { return "decision" }
        if lower.hasPrefix("preference") || lower.hasPrefix("предпочт") { return "preference" }
        if lower.hasPrefix("todo") || lower.hasPrefix("task") || lower.hasPrefix("задач") { return "task" }
        return "fact"
    }

    /// - Input: текст факта
    /// - Output: стабильный `mem_…` id
    /// - What: FNV-1a по нормализованному тексту
    /// - Dependencies: нет
    package static func stableID(for text: String) -> String {
        let normalized = text
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return "mem_" + String(hash, radix: 16)
    }

    // MARK: - Автомайнинг из переписки

    /// Сообщение ленты в форме, нужной майнингу: роль строкой, текст собран
    /// из content или текстовых частей.
    package struct SourceMessage: Equatable, Sendable {
        package let id: String
        package let role: String
        package let text: String
        package let isFinished: Bool

        package init(id: String, role: String, text: String, isFinished: Bool) {
            self.id = id
            self.role = role
            self.text = text
            self.isFinished = isFinished
        }
    }


    /// Сообщения стора в форму майнинга: текст — content, иначе склейка
    /// текстовых частей (lite-загрузка истории tool-результаты не тащит).
    ///
    /// - Input: `messages` — лента или DB-хвост.
    /// - Output: `SourceMessage` в том же порядке.
    /// - What: маппит роль и собирает текст каждого сообщения.
    /// - Dependencies: нет.
    package static func sourceMessages(from messages: [Message]) -> [SourceMessage] {
        messages.map { message in
            let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? message.parts.compactMap { part -> String? in
                    if case .text(let text) = part { return text }
                    return nil
                }.joined(separator: "\n")
                : message.content
            let role: String
            switch message.role {
            case .user: role = "user"
            case .assistant: role = "assistant"
            default: role = "system"
            }
            return SourceMessage(id: message.id, role: role, text: text, isFinished: message.isFinished)
        }
    }

    /// Маркеры указаний владельца в пользовательских сообщениях.
    private static let directiveCues = [
        "нельзя", "никогда", "всегда", "обязательно", "запрещено",
        "не трогай", "не ломай", "важно:", "перед коммитом", "перед сборкой",
        "must not", "never ", "always ", "do not", "don't"
    ]

    /// Маркеры принятых решений в ответах ассистента.
    private static let assistantDecisionCues = [
        "решение:", "решили", "принято решение", "будем использ",
        "выбрали", "we decided", "decided to", "chosen:"
    ]

    /// Кандидаты в память из ленты сообщений: указания владельца,
    /// явные «запомни …», пары вопрос→ответ и решения ассистента.
    ///
    /// - Input: `messages` — лента (порядок как в чате); `existingIDs` —
    ///   уже сохранённые чанки; `projectPath` — корень проекта.
    /// - Output: новые чанки (не более `maxCandidates`, самые свежие).
    /// - What: детерминированные эвристики по тексту, без модели;
    ///   незавершённые и статусные ассистентские ходы ответами не считаются.
    /// - Dependencies: `chunk(text:…)`, `SendWaitAnswerLogic.isRealAnswer`.
    package static func candidates(from messages: [SourceMessage],
                           existingIDs: Set<String>,
                           projectPath: String,
                           maxCandidates: Int = 20,
                           now: Int64 = Int64(Date().timeIntervalSince1970)) -> [ProjectMemoryChunk] {
        var seen = existingIDs
        var usedAnswerIDs = Set<String>()
        var result: [ProjectMemoryChunk] = []

        /// - Input: текст, вид, id источника
        /// - Output: нет (мутирует локальный результат)
        /// - What: строит чанк и добавляет, если id ещё не виден
        /// - Dependencies: `chunk(text:…)`
        func appendChunk(text: String, kind: String?, sourceID: String) {
            // Секреты в переписке не уходят в долгую память (D13 аудита).
            let lowered = text.lowercased()
            guard !["api_key", "api-key", "password", "пароль", "secret_key", "sk-"]
                .contains(where: { lowered.contains($0) }) else { return }
            guard let base = chunk(text: text, projectPath: projectPath,
                                   sourceMessageID: sourceID, now: now) else { return }
            let candidate = ProjectMemoryChunk(
                id: base.id, projectID: base.projectID, kind: kind ?? base.kind,
                text: base.text, files: base.files, tags: base.tags,
                sourceMessageID: base.sourceMessageID,
                createdAt: base.createdAt, updatedAt: base.updatedAt
            )
            guard seen.insert(candidate.id).inserted else { return }
            result.append(candidate)
        }

        for (index, message) in messages.enumerated() {
            let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if message.role == "user" {
                if let remembered = rememberedText(trimmed) {
                    appendChunk(text: remembered, kind: kind(for: remembered), sourceID: message.id)
                    continue
                }
                let lower = trimmed.lowercased()
                if directiveCues.contains(where: { lower.contains($0) }) {
                    let isPreference = lower.contains("предпочит") || lower.contains("prefer")
                    appendChunk(
                        text: truncated(trimmed, limit: 1_200),
                        kind: isPreference ? "preference" : "decision",
                        sourceID: message.id
                    )
                    continue
                }
                if trimmed.contains("?"), trimmed.count <= 800,
                   let answer = firstAnswer(after: index, in: messages, excludingIDs: usedAnswerIDs) {
                    usedAnswerIDs.insert(answer.id)
                    appendChunk(
                        text: "Вопрос: \(truncated(trimmed, limit: 500))\nОтвет: \(truncated(answer.text, limit: 1_200))",
                        kind: "fact",
                        sourceID: message.id
                    )
                }
            } else if message.role == "assistant", message.isFinished,
                      SendWaitAnswerLogic.isRealAnswer(trimmed) {
                let lower = trimmed.lowercased()
                if assistantDecisionCues.contains(where: { lower.contains($0) }) {
                    appendChunk(text: truncated(trimmed, limit: 1_200), kind: "decision", sourceID: message.id)
                }
            }
        }
        return Array(result.suffix(max(0, maxCandidates)))
    }

    /// «запомни: …» / «remember: …» без префикса, или nil.
    /// - Input: `trimmed` — String
    /// - Output: String?
    /// - What: «запомни: …» / «remember: …» без префикса, или nil.
    /// - Dependencies: нет
    private static func rememberedText(_ trimmed: String) -> String? {
        let lower = trimmed.lowercased()
        let dropCount: Int
        if lower.hasPrefix("запомни") {
            dropCount = 7
        } else if lower.hasPrefix("remember") {
            dropCount = 8
        } else {
            return nil
        }
        let rest = String(trimmed.dropFirst(dropCount))
            .drop(while: { $0.isWhitespace || $0 == ":" || $0 == "," || $0 == "—" || $0 == "-" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }

    /// - Input: индекс вопроса; лента; id уже использованных ответов.
    /// - Output: первый настоящий ответ до следующего пользовательского хода.
    /// - What: останавливается на следующем user-сообщении — чужой ответ
    ///   не приписывается неотвеченному вопросу и не переиспользуется.
    /// - Dependencies: `SendWaitAnswerLogic.isRealAnswer`.
    private static func firstAnswer(after index: Int, in messages: [SourceMessage],
                                    excludingIDs: Set<String>) -> (id: String, text: String)? {
        guard index + 1 < messages.count else { return nil }
        for message in messages[(index + 1)...] {
            if message.role == "user" { break }
            guard message.role == "assistant", message.isFinished,
                  !excludingIDs.contains(message.id) else { continue }
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count >= 20, SendWaitAnswerLogic.isRealAnswer(text) {
                return (message.id, text)
            }
        }
        return nil
    }

    /// Обрезка длинного текста кандидата с пометкой концовки.
    /// - Input: `text` — String, `limit` — Int
    /// - Output: String
    /// - What: Обрезка длинного текста кандидата с пометкой концовки.
    /// - Dependencies: нет
    private static func truncated(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }

    /// A memory may only point at files inside the project; a path from the
    /// text is not trusted (`../`, absolute paths, missing files are dropped).
    /// - Input: `path` — String, `projectPath` — String, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: A memory may only point at files inside the project; a path from the text is not trusted (`../`, absolute paths, missing files are dropped).
    /// - Dependencies: `FileManager`, `ObjCBool`
    private static func isSafeProjectPath(_ path: String,
                                          projectPath: String,
                                          fileManager: FileManager) -> Bool {
        guard !projectPath.isEmpty, !path.isEmpty, !path.hasPrefix("/") else { return false }
        let components = path.split(separator: "/").map(String.init)
        guard !components.contains(".."), !components.contains(".") else { return false }
        let root = URL(fileURLWithPath: projectPath, isDirectory: true).standardizedFileURL
        let candidate = root.appendingPathComponent(path).standardizedFileURL
        guard candidate.path == root.path || candidate.path.hasPrefix(root.path + "/") else {
            return false
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory) else {
            return false
        }
        return !isDirectory.boolValue
    }
}

/// Ranks stored memories for a message. Deterministic: score, then recency,
/// then id — the same memory list and message always give the same order.
package enum ProjectMemoryRanker {

    /// - Input: `chunks`; `query`; `limit` — максимум результатов.
    /// - Output: до `limit` наиболее релевантных чанков.
    /// - What: планирует запрос и оценивает чанки по терминам и символам, отбрасывая лишнее.
    /// - Dependencies: `ContextQueryPlanner`, `ProjectMemoryChunk`.
    package static func rank(_ chunks: [ProjectMemoryChunk],
                     query: String,
                     limit: Int = 5) -> [ProjectMemoryChunk] {
        guard limit > 0 else { return [] }
        let plan = ContextQueryPlanner.plan(for: query)
        var terms = plan.terms
        for symbol in plan.symbols {
            let lower = symbol.lowercased()
            if !terms.contains(lower) { terms.append(lower) }
        }

        var scored: [(chunk: ProjectMemoryChunk, score: Double)] = []
        for chunk in chunks {
            var score = 0.0
            let lowerText = chunk.text.lowercased()
            for term in terms {
                if chunk.tags.contains(term) {
                    score += 100
                } else if chunk.tags.contains(where: { $0.hasPrefix(term) }) {
                    score += 60
                }
                if chunk.files.contains(where: { $0.lowercased().contains(term) }) {
                    score += 30
                }
                if lowerText.contains(term) {
                    score += 20
                }
            }
            // An exact kind word in the message ("decision") is a weak signal.
            if terms.contains(chunk.kind) { score += 10 }
            guard score > 0 else { continue }
            scored.append((chunk, score))
        }

        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.chunk.updatedAt != $1.chunk.updatedAt {
                return $0.chunk.updatedAt > $1.chunk.updatedAt
            }
            return $0.chunk.id < $1.chunk.id
        }
        var ranked = scored.prefix(limit).map(\.chunk)
        if ranked.count < limit {
            // Директивы владельца актуальны для любого хода: добиваем ими
            // свободные слоты, чтобы «никогда не удаляй docs/» не пряталось
            // за слабым лексическим матчем (owner 2026-12-08).
            let rankedIDs = Set(ranked.map(\.id))
            let directives = chunks
                .filter { ($0.kind == "decision" || $0.kind == "preference") && !rankedIDs.contains($0.id) }
                .sorted {
                    $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
                }
            ranked.append(contentsOf: directives.prefix(limit - ranked.count))
        }
        return ranked
    }
}
