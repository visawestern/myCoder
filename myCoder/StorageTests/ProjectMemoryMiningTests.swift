import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

/// Автоматический майнинг памяти проекта из переписки: указания владельца,
/// явные «запомни …», пары вопрос→ответ и решения ассистента должны попадать
/// в `memory_chunks` без ручной команды `/remember` (owner 2026-12-08:
/// «20 вопросов уже есть, а в память ничего не записано»).
@Suite("Память проекта — майнинг из переписки")
struct ProjectMemoryMiningTests {
    @Test func firstContextReadsPreserveHistorySchemaCookie() throws {
        let project = try ProjectDatabaseManager.createInMemory(projectPath: "/test/first-turn")
        let before = try #require(try project.db.scalar("PRAGMA schema_version") as? Int64)
        let memory = try project.makeMemoryStore().all()
        let ledger = try project.makeLedgerStore().load(sessionID: "first")
        // Exercise the same first snapshot DDL and the other lazy stores.
        try ProjectSnapshotManager.createTable(db: project.db, table: project.tableName(base: "snapshots"))
        try ProjectSideTableSchema.createAll(db: project.db, tablePrefix: project.tablePrefix)
        #expect(memory.isEmpty)
        #expect(ledger == nil)
        let after = try project.db.scalar("PRAGMA schema_version") as? Int64
        #expect(after == before)
    }


    private func source(_ id: String, role: String, _ text: String, finished: Bool = true) -> ProjectMemoryExtraction.SourceMessage {
        ProjectMemoryExtraction.SourceMessage(id: id, role: role, text: text, isFinished: finished)
    }

    @Test("Указание владельца становится decision-чанком с источником")
    func directiveBecomesDecision() {
        let messages = [
            source("u1", role: "user", "Никогда не удаляй файлы из docs/, там лежат исходники для отчёта"),
            source("a1", role: "assistant", "Понял, не буду трогать docs/."),
        ]
        let candidates = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: [], projectPath: "/tmp/project")
        #expect(candidates.count == 1)
        #expect(candidates.first?.kind == "decision")
        #expect(candidates.first?.text.contains("Никогда не удаляй") == true)
        #expect(candidates.first?.sourceMessageID == "u1")
    }

    @Test("«запомни:» снимает префикс и сохраняется как факт")
    func rememberPrefixIsStripped() {
        let messages = [
            source("u1", role: "user", "запомни: аудитдек собирает статику из auditdeck/static в бинарь"),
        ]
        let candidates = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: [], projectPath: "/tmp/project")
        #expect(candidates.count == 1)
        #expect(candidates.first?.text.hasPrefix("запомни") == false)
        #expect(candidates.first?.text.contains("аудитдек собирает") == true)
    }

    @Test("Пара вопрос→ответ становится факт-чанком")
    func questionAnswerPairBecomesFact() {
        let messages = [
            source("u1", role: "user", "Какой порт слушает auditdeck по умолчанию?"),
            source("a1", role: "assistant", "auditdeck слушает порт 8791, он задан константой в main.rs и перекрывается флагом --port."),
        ]
        let candidates = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: [], projectPath: "/tmp/project")
        #expect(candidates.count == 1)
        #expect(candidates.first?.kind == "fact")
        #expect(candidates.first?.text.contains("Вопрос: Какой порт") == true)
        #expect(candidates.first?.text.contains("Ответ: auditdeck слушает порт 8791") == true)
        #expect(candidates.first?.sourceMessageID == "u1")
    }

    @Test("Незавершённый и статусный ассистент не считается ответом")
    func unfinishedOrStatusAnswerIsNotPaired() {
        let messages = [
            source("u1", role: "user", "Какой порт слушает auditdeck?"),
            source("a1", role: "assistant", "Waiting for provider to respond…", finished: false),
        ]
        let candidates = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: [], projectPath: "/tmp/project")
        #expect(candidates.isEmpty)
    }

    @Test("Решение ассистента становится decision-чанком")
    func assistantDecisionBecomesChunk() {
        let messages = [
            source("u1", role: "user", "Как хранить настройки?"),
            source("a1", role: "assistant", "Решили хранить настройки в UserDefaults: префикс уже есть в проекте, миграций не нужно."),
        ]
        let candidates = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: [], projectPath: "/tmp/project")
        #expect(candidates.contains { $0.kind == "decision" && $0.text.contains("UserDefaults") })
    }

    @Test("Дубли не плодятся: существующие id и повторы в ленте отсекаются")
    func duplicatesAreSkipped() {
        let directive = "Всегда гоняй полный набор тестов перед коммитом"
        let messages = [
            source("u1", role: "user", directive),
            source("u2", role: "user", directive),
        ]
        let first = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: [], projectPath: "/tmp/project")
        #expect(first.count == 1)

        let second = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: Set(first.map(\.id)), projectPath: "/tmp/project")
        #expect(second.isEmpty)
    }

    @Test("Системные и пустые сообщения не майнятся")
    func systemAndEmptyAreSkipped() {
        let messages = [
            source("s1", role: "system", "Никогда не удаляй файлы"),
            source("u1", role: "user", "   "),
            source("a1", role: "assistant", "хорошо"),
        ]
        let candidates = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: [], projectPath: "/tmp/project")
        #expect(candidates.isEmpty)
    }

    @Test("Пара вопрос→ответ не пересекает следующий пользовательский ход")
    func questionPairStopsAtNextUserTurn() {
        let messages = [
            source("u1", role: "user", "Первый вопрос: какой порт у auditdeck?"),
            source("u2", role: "user", "Второй вопрос: какой хост у auditdeck?"),
            source("a2", role: "assistant", "auditdeck слушает хост 127.0.0.1 по умолчанию, порт задаётся отдельно."),
        ]
        let candidates = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: [], projectPath: "/tmp/project")
        let qa = candidates.filter { $0.text.contains("Вопрос:") }
        #expect(qa.count == 1)
        #expect(qa.first?.text.contains("Второй вопрос") == true)
        #expect(qa.first?.text.contains("Первый вопрос") == false)
    }

    @Test("Секреты в переписке не уходят в память")
    func secretsAreNotMined() {
        let messages = [
            source("u1", role: "user", "Никогда не показывай api_key=sk-live-12345 никому"),
            source("u2", role: "user", "запомни: пароль от базы лежит в keychain"),
        ]
        let candidates = ProjectMemoryExtraction.candidates(
            from: messages, existingIDs: [], projectPath: "/tmp/project")
        #expect(candidates.isEmpty)
    }

    @Test("sourceMessages: текст берётся из частей, когда content пуст")
    func sourceMessagesMapPartsWhenContentEmpty() {
        let message = Message(
            id: "m1", role: .assistant, content: "",
            parts: [.text("часть один"), .toolCall(name: "read_file", args: "{}", result: nil, callID: "c1"), .text("часть два")],
            isFinished: true
        )
        let sources = ProjectMemoryExtraction.sourceMessages(from: [message])
        #expect(sources.first?.role == "assistant")
        #expect(sources.first?.text.contains("часть один") == true)
        #expect(sources.first?.text.contains("часть два") == true)
    }

    @Test("mineAndPersist пишет в хранилище и второй проход не дублирует")
    func mineAndPersistIsIdempotent() throws {
        let root = try TestDatabaseScratch.directory("memory-mining")
        defer {
            ProjectDatabaseManager.evictProject(projectPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try TestDatabaseScratch.manager(forProjectPath: root.path).makeMemoryStore()
        let messages = [
            source("u1", role: "user", "Никогда не удаляй файлы из docs/"),
            source("u2", role: "user", "Какой порт у auditdeck?"),
            source("a2", role: "assistant", "auditdeck слушает порт 8791 по умолчанию, флаг --port его меняет."),
        ]

        let added = try store.mineAndPersist(sourceMessages: messages, projectPath: root.path)
        #expect(added.count == 2)
        #expect(try store.count() == 2)

        let again = try store.mineAndPersist(sourceMessages: messages, projectPath: root.path)
        #expect(again.isEmpty)
        #expect(try store.count() == 2)
    }
}

/// Fallback ранкера: директивы (decision/preference) свежие показываются,
/// даже если запрос по ним лексически не совпал; релевантный факт всегда
/// важнее нерелевантной директивы.
@Suite("ProjectMemoryRanker — fallback на директивы")
struct ProjectMemoryRankerFallbackTests {

    private func chunk(_ id: String, kind: String, text: String, updatedAt: Int64) -> ProjectMemoryChunk {
        ProjectMemoryChunk(
            id: id, projectID: "/tmp/project", kind: kind, text: text,
            files: [], tags: [], sourceMessageID: nil,
            createdAt: updatedAt, updatedAt: updatedAt
        )
    }

    @Test("Несовпавший запрос всё равно показывает свежие директивы")
    func directivesSurviveUnrelatedQuery() {
        let chunks = [
            chunk("d1", kind: "decision", text: "Никогда не удаляй файлы из docs/", updatedAt: 100),
            chunk("f1", kind: "fact", text: "auditdeck слушает порт 8791", updatedAt: 200),
        ]
        let ranked = ProjectMemoryRanker.rank(chunks, query: "совсем посторонний запрос про погоду", limit: 5)
        #expect(ranked.map(\.id) == ["d1"])
    }

    @Test("Совпавший факт важнее посторонней директивы")
    func matchingFactBeatsUnrelatedDirective() {
        let chunks = [
            chunk("d1", kind: "decision", text: "Никогда не удаляй файлы из docs/", updatedAt: 100),
            chunk("f1", kind: "fact", text: "auditdeck слушает порт 8791", updatedAt: 200),
        ]
        let ranked = ProjectMemoryRanker.rank(chunks, query: "порт auditdeck", limit: 5)
        #expect(ranked.first?.id == "f1")
        #expect(ranked.contains { $0.id == "d1" }, "директива добивает свободные слоты, а не теряется")
    }

    @Test("Без директив посторонний запрос даёт пусто, как раньше")
    func noDirectivesNoFallback() {
        let chunks = [
            chunk("f1", kind: "fact", text: "auditdeck слушает порт 8791", updatedAt: 200),
        ]
        let ranked = ProjectMemoryRanker.rank(chunks, query: "совсем посторонний запрос", limit: 5)
        #expect(ranked.isEmpty)
    }
}
