import Testing
import Foundation
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport
import MyCoderStorageTestSupport

/// The ledger must capture the task state deterministically, survive a restart,
/// and replace a long raw transcript in the model-bound text.
@MainActor
@Suite("Ledger задачи — состояние, персистентность и замена истории")
struct TaskLedgerStoreTests {

    private func makeProjectDir() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-ledger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func cleanup(_ root: URL) {
        ProjectDatabaseManager.evictProject(projectPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }

    private func message(_ id: String, _ role: MessageRole, _ content: String) -> Message {
        Message(id: id, role: role, content: content, isFinished: true)
    }

    private func sampleLedger() -> TaskLedger {
        TaskLedger(
            sessionID: "s1",
            projectPath: "/tmp/ledger-project",
            goal: "Добавить поиск по проекту",
            constraints: ["Не трогай UserStore.swift — публичный API должен остаться прежним"],
            decisions: ["decision: используем SQLite FTS5"],
            entities: ["UserStore", "SearchIndex"],
            artifacts: ["Sources/UserStore.swift"],
            openQuestions: ["Почему падает UserStore.load?"],
            coverage: ["m1", "m2"],
            sourceMessageIDs: ["m1", "m2"],
            updatedAt: 1_700_000_000
        )
    }

    // MARK: - T1: fields, verbatim constraints, source ids

    @Test("Ledger хранит цель, ограничения дословно, решения, сущности, артефакты и вопросы")
    func extractionKeepsEveryField() {
        let messages = [
            message("m1", .user, "Нужно добавить поиск. Не трогай UserStore.swift — must keep the public API."),
            message("m2", .assistant, "decision: используем SQLite FTS5"),
            message("m3", .user, "Почему падает UserStore.load?\nTODO: проверить гонку")
        ]
        let memory = ProjectMemoryChunk(
            id: "mem_1", projectID: "/tmp/p", kind: "decision",
            text: "decision: кэш только в памяти",
            files: [], tags: ["cache"], sourceMessageID: "m2",
            createdAt: 10, updatedAt: 10
        )

        let ledger = TaskLedgerExtraction.build(
            sessionID: "s1",
            projectPath: "/tmp/p",
            goal: "Добавить поиск по проекту",
            messages: messages,
            memories: [memory]
        )

        #expect(ledger.goal == "Добавить поиск по проекту")
        // Constraints are stored as the user wrote them, not paraphrased.
        #expect(ledger.constraints == [messages[0].content])
        #expect(ledger.decisions.contains("decision: используем SQLite FTS5"))
        #expect(ledger.decisions.contains("decision: кэш только в памяти"))
        #expect(ledger.entities.contains("UserStore"))
        #expect(ledger.artifacts.contains("UserStore.swift"))
        #expect(ledger.openQuestions.contains("Почему падает UserStore.load?"))
        #expect(ledger.openQuestions.contains("TODO: проверить гонку"))
        #expect(ledger.sourceMessageIDs.contains("m1"))
        #expect(ledger.sourceMessageIDs.contains("m3"))
        #expect(ledger.coverage.contains("m1"))
        #expect(ledger.coverage.contains("m2"))
        #expect(!ledger.isEmpty)
    }

    @Test("Файл, созданный ассистентом, попадает в артефакты ledger")
    func assistantCreatedFileBecomesArtifact() {
        // Live 2026-11-12: the model created aquarium_3d.html, but the ledger
        // only scanned USER messages, so the next turn no longer knew the file
        // existed and re-searched for it.
        let messages = [
            message("m1", .user, "сделай 3D аквариум"),
            message("m2", .assistant, "Готово. Создал файл `aquarium_3d.html` в корне и открыл его.")
        ]
        let ledger = TaskLedgerExtraction.build(
            sessionID: "s1",
            projectPath: "/tmp/p",
            goal: nil,
            messages: messages
        )
        #expect(ledger.artifacts.contains("aquarium_3d.html"),
                "фактически: \(ledger.artifacts) — ожидался aquarium_3d.html")
    }

    @Test("Инлайн-код без расширения не считается артефактом")
    func inlineCodeWithoutExtensionIsNotArtifact() {
        let ledger = TaskLedgerExtraction.build(
            sessionID: "s1",
            projectPath: "/tmp/p",
            goal: nil,
            messages: [message("m1", .assistant, "Обновил `todo_write` и вызвал `task_list`.")]
        )
        #expect(!ledger.artifacts.contains("todo_write"),
                "фактически: \(ledger.artifacts) — ожидалось пусто")
        #expect(!ledger.artifacts.contains("task_list"))
    }

    @Test("Короткая история без фактов не даёт пустых полей-призраков")
    func smallTalkIsNotInvented() {
        let ledger = TaskLedgerExtraction.build(
            sessionID: "s2",
            projectPath: "/tmp/p",
            goal: nil,
            messages: [message("m1", .user, "привет")]
        )
        #expect(ledger.goal == "привет")
        #expect(ledger.constraints.isEmpty)
        #expect(ledger.decisions.isEmpty)
        #expect(ledger.entities.isEmpty)
        #expect(ledger.openQuestions.isEmpty)
    }

    @Test("Новый ledger не забывает ограничение из прошлого после обрезки истории")
    func mergeKeepsPrunedConstraints() {
        let previous = TaskLedger(
            sessionID: "s1", projectPath: "/tmp/p",
            goal: "Цель",
            constraints: ["Не трогай миграции"],
            decisions: [], entities: [], artifacts: [], openQuestions: [],
            coverage: ["old1"], sourceMessageIDs: ["old1"], updatedAt: 100
        )
        let ledger = TaskLedgerExtraction.build(
            sessionID: "s1",
            projectPath: "/tmp/p",
            goal: nil,
            messages: [message("new1", .user, "добавь кнопку")],
            previous: previous,
            now: 200
        )
        #expect(ledger.constraints == ["Не трогай миграции"])
        #expect(ledger.goal == "Цель")
        #expect(ledger.sourceMessageIDs.contains("old1"))
        #expect(ledger.sourceMessageIDs.contains("new1"))
        #expect(ledger.updatedAt == 200)
    }

    // MARK: - T2: persistence

    @Test("Ledger переживает перезапуск")
    func ledgerSurvivesRestart() throws {
        let root = try makeProjectDir()
        defer { cleanup(root) }

        var ledger = sampleLedger()
        ledger.projectPath = root.path

        let store = try TestDatabaseScratch.manager(forProjectPath: root.path).makeLedgerStore()
        try store.save(ledger)

        ProjectDatabaseManager.evictProject(projectPath: root.path)

        let reopened = try TestDatabaseScratch.manager(forProjectPath: root.path).makeLedgerStore()
        #expect(try #require(try reopened.load(sessionID: "s1")) == ledger)
        #expect(try reopened.count() == 1)
    }

    @Test("Повторное сохранение обновляет строку, а не дублирует её")
    func saveIsUpsert() throws {
        let manager = try ProjectDatabaseManager.createInMemory(projectPath: "/tmp/ledger-t2")
        let store = try manager.makeLedgerStore()

        var ledger = sampleLedger()
        try store.save(ledger)
        ledger.openQuestions = ["Новый вопрос?"]
        ledger.updatedAt = 300
        try store.save(ledger)

        #expect(try store.count() == 1)
        #expect(try store.load(sessionID: "s1")?.openQuestions == ["Новый вопрос?"])
    }

    @Test("Ledger хранит одинаковые id сессий в разных пространствах проекта")
    func ledgerNamespacesShareOnlyTheConnection() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ledger-namespaces-\(UUID().uuidString)", isDirectory: true)
        let manager = try ProjectDatabaseManager.createInMemory(
            projectPath: root.appendingPathComponent("a").path)
        let store = try manager.makeLedgerStore()
        let usesProjectConnection = store.db === manager.db
        #expect(usesProjectConnection)
        let matchingTables = try manager.db.scalar(
            "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = ?",
            "\(manager.tablePrefix)_task_ledgers") as? Int64
        #expect(matchingTables == 1)

        let otherPath = root.appendingPathComponent("b").path
        let otherPrefix = ProjectTableNamespace.tablePrefix(
            projectID: IdentifierNormalization.projectID(for: ChatSession.normalizedPath(otherPath)))
        try #require(otherPrefix != manager.tablePrefix)
        try TaskLedgerStore.createSchema(manager.db, prefix: otherPrefix)
        let otherStore = TaskLedgerStore(db: manager.db, prefix: otherPrefix)

        var first = sampleLedger()
        first.projectPath = manager.projectPath
        var second = first
        second.projectPath = otherPath
        second.goal = "Независимая цель второго проекта"
        try store.save(first)
        #expect(try otherStore.load(sessionID: first.sessionID) == nil)
        try otherStore.save(second)

        #expect(try store.load(sessionID: first.sessionID) == first)
        #expect(try otherStore.load(sessionID: second.sessionID) == second)
        #expect(try store.count() == 1)
        #expect(try otherStore.count() == 1)
    }

    // MARK: - T3: pack and history replacement

    private func priorTurns() -> [ChatHistoryBuilder.Turn] {
        [
            ChatHistoryBuilder.Turn(role: "user", content: "предыдущий вопрос", isFinished: true),
            ChatHistoryBuilder.Turn(role: "assistant", content: "предыдущий ответ", isFinished: true)
        ]
    }

    private func createUserStoreFixture(in root: URL) throws -> String {
        let path = "Sources/UserStore.swift"
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("struct UserStore {}\n".utf8).write(to: file)
        return path
    }

    @Test("Ledger передаёт дословную сводку и существующий артефакт")
    func ledgerReachesPack() throws {
        let root = try makeProjectDir()
        defer { cleanup(root) }
        let livePath = try createUserStoreFixture(in: root)
        var ledger = sampleLedger()
        ledger.projectPath = root.path
        ledger.artifacts = [livePath]

        let preparation = SendContextPreparationLogic.prepare(
            message: "продолжай",
            records: [],
            projectPath: root.path,
            isEnabled: true,
            ledger: ledger,
            priorTurns: priorTurns()
        )

        let pack = try #require(preparation.pack)
        #expect(pack.ledgerSummary == ledger.summaryText)
        #expect(pack.text.contains("## Состояние задачи"))
        #expect(pack.text.contains("Не трогай UserStore.swift — публичный API должен остаться прежним"))
        #expect(pack.text.contains("decision: используем SQLite FTS5"))
        #expect(pack.text.contains("- Артефакты: \(livePath)"))
        #expect(preparation.modelText.contains("## Состояние задачи"))
        #expect(preparation.modelText.contains("- Артефакты: \(livePath)"))
    }

    @Test("Отсутствующий артефакт не уходит модели, а факты и существующий путь сохраняются")
    func ledgerOmitsMissingArtifactOnlyFromLiveContext() throws {
        let root = try makeProjectDir()
        defer { cleanup(root) }
        let livePath = try createUserStoreFixture(in: root)
        let missingPath = "Sources/RetiredLedgerArtifact.swift"
        var ledger = sampleLedger()
        ledger.projectPath = root.path
        ledger.artifacts = [livePath, missingPath]

        let preparation = SendContextPreparationLogic.prepare(
            message: "продолжай",
            records: [],
            projectPath: root.path,
            isEnabled: true,
            ledger: ledger,
            priorTurns: priorTurns()
        )

        let pack = try #require(preparation.pack)
        let summary = try #require(pack.ledgerSummary)
        let constraint = try #require(ledger.constraints.first)
        let decision = try #require(ledger.decisions.first)
        let goal = try #require(ledger.goal)
        for text in [summary, pack.text, preparation.modelText] {
            #expect(text.contains("- Артефакты: \(livePath)"))
            #expect(text.contains("Файлов из истории задачи сейчас нет на диске: 1"))
            #expect(!text.contains(missingPath))
            #expect(text.contains(goal))
            #expect(text.contains(constraint))
            #expect(text.contains(decision))
        }
        #expect(summary.contains("- Покрытие: 2 сообщений, 1 файлов"))
        #expect(ledger.summaryText.contains(missingPath), "Filtering the live pack must not erase ledger history.")
    }

    @Test("Ledger заменяет сырую историю только когда она действительно длинная")
    func replacementPolicy() throws {
        let root = try makeProjectDir()
        defer { cleanup(root) }
        let ledger = sampleLedger()

        let preparation = SendContextPreparationLogic.prepare(
            message: "продолжай",
            records: [],
            projectPath: root.path,
            isEnabled: true,
            ledger: ledger,
            priorTurns: priorTurns()
        )

        #expect(!SendContextPreparationLogic.replacesRawHistory(preparation, priorTurnCount: 2))
        #expect(SendContextPreparationLogic.replacesRawHistory(preparation, priorTurnCount: 20))
        #expect(TaskLedgerPolicy.minimumTurnsToReplace == 6)

        // No ledger → raw history is never silently dropped.
        let withoutLedger = SendContextPreparationLogic.prepare(
            message: "продолжай",
            records: [],
            projectPath: root.path,
            isEnabled: true,
            priorTurns: priorTurns()
        )
        #expect(!SendContextPreparationLogic.replacesRawHistory(withoutLedger, priorTurnCount: 20))
    }

    @Test("В model-bound тексте с ledger нет сырых двадцати сообщений")
    func rawHistoryIsNotAppendedTwice() throws {
        let root = try makeProjectDir()
        defer { cleanup(root) }
        let ledger = sampleLedger()

        let preparation = SendContextPreparationLogic.prepare(
            message: "что дальше?",
            records: [],
            projectPath: root.path,
            isEnabled: true,
            ledger: ledger,
            priorTurns: priorTurns()
        )
        let text = preparation.modelText
        #expect(text.contains("## Запрос"))
        #expect(text.contains("## Состояние задачи"))
        #expect(!text.contains("assistant:"))
        #expect(!text.contains("user:"))
    }

    // MARK: - T4: wiring

    @Test("Отправка строит и сохраняет ledger, а ветки провайдеров его используют")
    func sendWiring() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("TaskLedgerExtraction.build("))
        #expect(source.contains("TaskLedgerStore.load("))
        #expect(source.contains("TaskLedgerStore.save(taskLedger)"))
        #expect(source.contains("ledger: taskLedger"))
        #expect(source.contains("SendContextPreparationLogic.replacesRawHistory("))
    }

    @Test("Схема ledger живёт в проектной БД, а не в отдельном хранилище")
    func schemaWiring() throws {
        let root = try makeProjectDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("owner/mycoder.db")
        let projects = ["first", "second"].map { root.appendingPathComponent($0) }
        let prefixes = ["p_0000000000000001", "p_0000000000000002"]
        for project in projects {
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        }

        var first = sampleLedger()
        first.projectPath = projects[0].path
        var second = first
        second.projectPath = projects[1].path
        second.goal = "Отдельная цель"
        second.updatedAt += 1

        // Close both writers before opening the same file on a fresh read-only
        // connection. An in-memory or sidecar write will not survive this read.
        do {
            let a = try ProjectDatabaseManager.openConnection(
                atFileURL: database, projectPath: first.projectPath, tablePrefix: prefixes[0])
            let b = try ProjectDatabaseManager.openConnection(
                atFileURL: database, projectPath: second.projectPath, tablePrefix: prefixes[1])
            try a.makeLedgerStore().save(first)
            try b.makeLedgerStore().save(second)
        }

        let reader = try Connection(database.path, readonly: true)
        let tables = try SQLiteSafeQuery.rows(reader.prepare(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name GLOB '*_task_ledgers'"
        )).compactMap { $0.first as? String }
        #expect(Set(tables) == Set(prefixes.map { "\($0)_task_ledgers" }))
        #expect(try TaskLedgerStore(db: reader, prefix: prefixes[0]).load(sessionID: first.sessionID) == first)
        #expect(try TaskLedgerStore(db: reader, prefix: prefixes[1]).load(sessionID: first.sessionID) == second)
        for project in projects {
            #expect(try FileManager.default.contentsOfDirectory(atPath: project.path).isEmpty)
        }
    }
}
