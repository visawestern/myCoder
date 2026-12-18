import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие чистых хелперов `ProjectWebToolExecutor+Tools.swift`: нормализация
/// статусов задач, перевод статусов в план-словарь, glob→regex, баундинг
/// скиллов, сообщения о необходимости аппрува и краевые случаи веб-фетча.
///
/// happy-path сетевых инструментов покрыт в `WebToolsClaudeParityTests`,
/// grep/glob-усечения — в `DevilsAdvocateRound29Tests`, todo-персистентность —
/// в `ProjectWebToolTodoTests`; здесь только то, что осталось непокрытым.
@MainActor
@Suite("Project web tool executor — чистые хелперы и края")
struct ProjectWebToolExecutorPureTests {

    private func makeRoot(prefix: String = "mimo-pure") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Task status vocabulary

    @Test("normalizedTaskStatus: все write-алиасы своратываются в три статуса")
    func taskStatusAliasesNormalize() {
        for alias in ["pending", "todo", "open", "new", "  PENDING  ", "ToDo"] {
            #expect(ProjectWebToolExecutor.normalizedTaskStatus(alias) == "pending",
                    "'\(alias)' должен читаться как pending")
        }
        for alias in ["in_progress", "in-progress", "inprogress", "active", "doing", "started"] {
            #expect(ProjectWebToolExecutor.normalizedTaskStatus(alias) == "in_progress",
                    "'\(alias)' должен читаться как in_progress")
        }
        for alias in ["completed", "complete", "done", "finished", "closed", "DONE"] {
            #expect(ProjectWebToolExecutor.normalizedTaskStatus(alias) == "completed",
                    "'\(alias)' должен читаться как completed")
        }
    }

    @Test("normalizedTaskStatus: nil, пустота и пробелы — nil (без выдумывания статуса)")
    func taskStatusEmptyInputs() {
        #expect(ProjectWebToolExecutor.normalizedTaskStatus(nil) == nil)
        #expect(ProjectWebToolExecutor.normalizedTaskStatus("") == nil)
        #expect(ProjectWebToolExecutor.normalizedTaskStatus("   ") == nil)
        #expect(ProjectWebToolExecutor.normalizedTaskStatus("\n\t ") == nil)
    }

    @Test("normalizedTaskStatus: неизвестный статус — nil, вызывающий отдаёт ошибку")
    func taskStatusUnknownIsNil() {
        #expect(ProjectWebToolExecutor.normalizedTaskStatus("blocked") == nil)
        #expect(ProjectWebToolExecutor.normalizedTaskStatus("в работе") == nil)
    }

    @Test("planStatus: алиасы completed/done и running-варианты")
    func planStatusAliases() {
        for alias in ["completed", "complete", "done", "DONE"] {
            #expect(ProjectWebToolExecutor.planStatus(for: alias) == "done")
        }
        for alias in ["in_progress", "in-progress", "inprogress", "active"] {
            #expect(ProjectWebToolExecutor.planStatus(for: alias) == "running")
        }
        #expect(ProjectWebToolExecutor.planStatus(for: "pending") == "pending")
        #expect(ProjectWebToolExecutor.planStatus(for: "unknown") == "pending")
        #expect(ProjectWebToolExecutor.planStatus(for: "") == "pending")
    }

    // MARK: - Task create/update against the real todo file

    @Test("taskCreate: без статуса — pending, с неизвестным — честная ошибка")
    func taskCreateStatusHandling() async throws {
        let root = try makeRoot()
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)

        let created = exec.taskCreate(content: "написать тест", status: nil)
        #expect(created.hasPrefix("ok: created task"), "got: \(created)")
        #expect(created.contains("[pending]"), "got: \(created)")
        #expect(created.contains("написать тест"), "got: \(created)")

        let empty = exec.taskCreate(content: "пустой статус", status: "")
        #expect(empty.contains("[pending]"), "got: \(empty)")

        let bad = exec.taskCreate(content: "мусор", status: "blocked")
        #expect(bad == "error: unknown status 'blocked' (use pending, in_progress, or completed)", "got: \(bad)")

        let upper = exec.taskCreate(content: "верхний регистр", status: "IN_PROGRESS")
        #expect(upper.contains("[in_progress]"), "got: \(upper)")
    }

    @Test("taskUpdate: контент, статус, неизвестный id и неизвестный статус")
    func taskUpdateBranches() async throws {
        let root = try makeRoot()
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)
        let created = exec.taskCreate(content: "исходный текст", status: "pending")
        // "ok: created task <id> [pending]: <content>" — третий токен после пробелов.
        let id = created.split(separator: " ")[3].description
        #expect(!id.isEmpty)

        let edited = exec.taskUpdate(id: id, content: "новый текст", status: nil)
        #expect(edited.contains("новый текст"), "got: \(edited)")
        #expect(!edited.contains("исходный текст"), "пустой status не должен затирать прежний: \(edited)")

        let moved = exec.taskUpdate(id: id, content: nil, status: "done")
        #expect(moved.contains("no evidence of work"), "без работы completed не принимается: \(moved)")
        // Реальный вызов инструмента открывает доказательство работы.
        _ = await exec.execute(WebToolCall(name: "write_file", arguments: [
            "path": "текст.txt", "content": "новый текст"
        ]))
        let accepted = exec.taskUpdate(id: id, content: nil, status: "done")
        #expect(accepted.contains("[completed]"), "got: \(accepted)")
        #expect(accepted.contains("новый текст"), "status-only update не теряет контент: \(accepted)")

        let badStatus = exec.taskUpdate(id: id, content: nil, status: "blocked")
        #expect(badStatus.contains("unknown status 'blocked'"), "got: \(badStatus)")

        let unknown = exec.taskUpdate(id: "deadbeef", content: nil, status: nil)
        #expect(unknown == "error: no task with id 'deadbeef' — use task_list or todo_read to see ids", "got: \(unknown)")

        // Файл на диске действительно обновлён — читаем обратно.
        let items = exec.loadTodoItems()
        #expect(items.count == 1)
        #expect(items[0]["status"] as? String == "completed")
        #expect(items[0]["content"] as? String == "новый текст")
    }

    @Test("updatePlanItem: без статуса или с неизвестным id — nil, не выдумывая план")
    func updatePlanItemHonestNils() throws {
        let root = try makeRoot()
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)
        #expect(exec.updatePlanItem(id: "whatever", status: nil) == nil)
        #expect(exec.updatePlanItem(id: "whatever", status: "") == nil)
    }

    // MARK: - Skills (hermetic homeDirectory)

    @Test("skillList: нет каталога и пустой каталог — одинаковое честное сообщение")
    func skillListEmptyCases() throws {
        let root = try makeRoot()
        let home = try makeRoot(prefix: "mimo-home")
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess,
                                          homeDirectory: home)
        // Каталога skills нет вовсе.
        #expect(exec.skillList().contains("no installed skills"))
        // Каталог есть, но внутри только файл — директорий скиллов нет.
        let skills = home.appendingPathComponent(".mycoder/skills", isDirectory: true)
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try "x".write(to: skills.appendingPathComponent("loose.txt"),
                      atomically: true, encoding: .utf8)
        #expect(exec.skillList().contains("no installed skills"))
    }

    @Test("skillList: директории сортируются, registry отфильтровывается")
    func skillListFiltersAndSorts() throws {
        let root = try makeRoot()
        let home = try makeRoot(prefix: "mimo-home")
        let skills = home.appendingPathComponent(".mycoder/skills", isDirectory: true)
        for id in ["zeta", "alpha", "registry"] {
            try FileManager.default.createDirectory(
                at: skills.appendingPathComponent(id, isDirectory: true),
                withIntermediateDirectories: true)
        }
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess,
                                          homeDirectory: home)
        let listed = exec.skillList()
        #expect(listed.hasPrefix("installed skills:"), "got: \(listed)")
        #expect(listed.contains("- alpha"))
        #expect(listed.contains("- zeta"))
        #expect(!listed.contains("registry"), "registry — служебная директория, не скилл: \(listed)")
        #expect(listed.range(of: "- alpha")!.lowerBound < listed.range(of: "- zeta")!.lowerBound,
                "идем сортировка по алфавиту")
    }

    @Test("skillRead: пустой/пробельный SKILL.md — ошибка со списком, а не пустота")
    func skillReadEmptyContentFailsHonestly() throws {
        let root = try makeRoot()
        let home = try makeRoot(prefix: "mimo-home")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".mycoder/skills/blank", isDirectory: true),
            withIntermediateDirectories: true)
        try "   \n\t\n".write(
            to: home.appendingPathComponent(".mycoder/skills/blank/SKILL.md"),
            atomically: true, encoding: .utf8)
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess,
                                          homeDirectory: home)
        let read = exec.skillRead(name: "blank")
        #expect(read.contains("error: no installed skill named 'blank'"), "got: \(read)")
        // Ответ честно продолжает список установленного (включая саму blank).
        #expect(read.contains("- blank"), "пустой скилл всё ещё числится установленным: \(read)")
    }

    @Test("skillRead: неизвестное имя предлагает установленный список")
    func skillReadUnknownNameSuggests() throws {
        let root = try makeRoot()
        let home = try makeRoot(prefix: "mimo-home")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".mycoder/skills/demo", isDirectory: true),
            withIntermediateDirectories: true)
        try "# Demo".write(to: home.appendingPathComponent(".mycoder/skills/demo/SKILL.md"),
                           atomically: true, encoding: .utf8)
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess,
                                          homeDirectory: home)
        let read = exec.skillRead(name: "ghost")
        #expect(read.contains("error"), "got: \(read)")
        #expect(read.contains("demo"), "неизвестное имя должно подсказать установленные: \(read)")
    }

    @Test("boundedSkillText: под потолком — как есть, над — обрезка с пометкой")
    func boundedSkillTextCaps() {
        #expect(ProjectWebToolExecutor.boundedSkillText("short", name: "s") == "short")
        let long = String(repeating: "y", count: 20)
        let cut = ProjectWebToolExecutor.boundedSkillText(long, name: "big", charCap: 10)
        #expect(cut.hasPrefix(String(repeating: "y", count: 10)), "got: \(cut)")
        #expect(cut.contains("[truncated: skill 'big' exceeds 10 chars, first 10 shown]"), "got: \(cut)")
        // Ровно на границе — не трогаем.
        #expect(ProjectWebToolExecutor.boundedSkillText(long, name: "big", charCap: 20) == long)
        // Дефолтный потолок 12000.
        let huge = String(repeating: "z", count: 12_001)
        #expect(ProjectWebToolExecutor.boundedSkillText(huge, name: "h").contains("truncated"))
    }

    // MARK: - Approval messages

    @Test("approvalMessage: путь вне проекта называет путь и корень проекта")
    func approvalMessageOutOfProject() {
        let root = URL(fileURLWithPath: "/tmp/mimo-approval-root", isDirectory: true)
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)
        let message = exec.approvalMessage(
            for: WebToolCall(name: "read_file", arguments: ["path": "/etc/passwd"])
        )
        #expect(message.contains("read_file"), "got: \(message)")
        #expect(message.contains("/etc/passwd"), "got: \(message)")
        #expect(message.contains("outside the project folder"), "got: \(message)")
        #expect(message.contains("/tmp/mimo-approval-root"), "got: \(message)")
        #expect(!message.contains("Read-only commands"), "путь-ветка не должна лить fallback: \(message)")
    }

    @Test("approvalMessage: обычный инструмент внутри проекта — базовый текст уровня")
    func approvalMessageBaseLevel() throws {
        let root = try makeRoot()
        let exec = ProjectWebToolExecutor(projectRoot: root.path,
                                          accessLevel: .askBeforeChanges)
        let message = exec.approvalMessage(
            for: WebToolCall(name: "read_file", arguments: ["path": "src/main.swift"])
        )
        #expect(message == "read_file requires approval (AccessLevel: Ask before changes); not executed", "got: \(message)")
    }

    @Test("approvalMessage: run_command получает список read-only альтернатив")
    func approvalMessageRunCommandFallback() throws {
        let root = try makeRoot()
        let exec = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .askBeforeChanges)
        let message = exec.approvalMessage(
            for: WebToolCall(name: "run_command", arguments: ["command": "rm -rf build"])
        )
        #expect(message.contains("run_command"), "got: \(message)")
        #expect(message.contains("AccessLevel: Ask before changes"), "got: \(message)")
        #expect(message.contains("Read-only commands (cat, grep, head, tail"), "got: \(message)")
        #expect(message.contains("read_file offset/limit"), "got: \(message)")
    }

    // MARK: - Web fetch pure helpers (edge cases beyond the parity suite)

    @Test("validatedFetchURL: пробелы срезаются, схема в верхнем регистре ок, host обязателен")
    func validatedFetchURLEdgeCases() {
        let spaced = ProjectWebToolExecutor.validatedFetchURL("  https://example.com/x \n")
        #expect(spaced?.absoluteString == "https://example.com/x", "got: \(String(describing: spaced))")
        #expect(ProjectWebToolExecutor.validatedFetchURL("HTTPS://example.com") != nil)
        #expect(ProjectWebToolExecutor.validatedFetchURL("http://") == nil)
        #expect(ProjectWebToolExecutor.validatedFetchURL("https:///path") == nil)
        #expect(ProjectWebToolExecutor.validatedFetchURL("") == nil)
        #expect(ProjectWebToolExecutor.validatedFetchURL("   ") == nil)
    }

    @Test("stripHTMLToText: noscript, комментарии, entities и block-теги")
    func stripHTMLEdgeCases() {
        let html = """
        <div>a<noscript>нет JS</noscript>b</div><!-- скрытый коммент -->
        <ul><li>one</li><li>two</li></ul>
        <p>x "q" 'ap&apos;&nbsp;end</p><style>.c{color:red}</style>
        """
        let text = ProjectWebToolExecutor.stripHTMLToText(html)
        #expect(!text.contains("нет JS"), "noscript должен вырезаться: \(text)")
        #expect(!text.contains("скрытый коммент"), "комментарий должен вырезаться: \(text)")
        #expect(!text.contains("color:red"), "style должен вырезаться: \(text)")
        #expect(text.contains("\"q\""), "quot decode: \(text)")
        #expect(text.contains("'ap'"), "' и &apos; → апостроф: \(text)")
        #expect(text.contains("one"), "got: \(text)")
        #expect(text.contains("two"), "got: \(text)")
        // li — block-тег: пункты списка на отдельных строках.
        let lines = text.components(separatedBy: "\n")
        #expect(lines.contains("one"), "li должен переводить строку: \(text)")
        #expect(lines.contains("two"), "li должен переводить строку: \(text)")
        // Пустой html — пустой текст (не nil, не падение).
        #expect(ProjectWebToolExecutor.stripHTMLToText("   ") == "")
        #expect(ProjectWebToolExecutor.stripHTMLToText("<p></p>") == "")
    }

    @Test("truncateFetch: нулевой и отрицательный лимит режут всё")
    func truncateFetchZeroAndNegative() {
        let text = String(repeating: "q", count: 5)
        let zero = ProjectWebToolExecutor.truncateFetch(text, limit: 0)
        #expect(zero.contains("[truncated: page exceeds 0 chars, first 0 shown."),
                "got: \(zero)")
        let negative = ProjectWebToolExecutor.truncateFetch(text, limit: -10)
        #expect(negative.contains("exceeds 0 chars"), "got: \(negative)")
        #expect(ProjectWebToolExecutor.truncateFetch("", limit: nil) == "")
    }

    // MARK: - glob → regex conversion

    @Test("globToRegexPattern: спецсимволы и разделители дают корректный regex")
    func globToRegexConversion() {
        #expect(ProjectWebToolExecutor.globToRegexPattern("") == nil)
        #expect(ProjectWebToolExecutor.globToRegexPattern("]") == nil)
        #expect(ProjectWebToolExecutor.globToRegexPattern("a[bc") == nil,
                "незакрытый класс — честный nil")
        #expect(ProjectWebToolExecutor.globToRegexPattern("*.swift") == "^[^/]*\\.swift$")
        #expect(ProjectWebToolExecutor.globToRegexPattern("a?.txt") == "^a[^/]\\.txt$")
        #expect(ProjectWebToolExecutor.globToRegexPattern("**/*.swift") == "^.*[^/]*\\.swift$")
        #expect(ProjectWebToolExecutor.globToRegexPattern("**x.swift") == "^.*x\\.swift$")
        #expect(ProjectWebToolExecutor.globToRegexPattern("[abc].txt") == "^[abc]\\.txt$")
        #expect(ProjectWebToolExecutor.globToRegexPattern("[!abc].txt") == "^[^abc]\\.txt$")
        #expect(ProjectWebToolExecutor.globToRegexPattern("a+b(c).txt") == "^a\\+b\\(c\\)\\.txt$")
        #expect(ProjectWebToolExecutor.globToRegexPattern("x^y$z|{w}") == "^x\\^y\\$z\\|\\{w\\}$")
        #expect(ProjectWebToolExecutor.globToRegexPattern("src/main.swift") == "^src/main\\.swift$")
    }

    @Test("globToRegexPattern: класс с ] сразу после [ или !")
    func globToRegexClassEdge() {
        // "[]a]" в glob-трактовке: пустой-leading-класс — ']' считается частью класса.
        #expect(ProjectWebToolExecutor.globToRegexPattern("[]a]") == "^[]a]$")
        #expect(ProjectWebToolExecutor.globToRegexPattern("[!]a]") == "^[^]a]$")
    }

    @Test("globToRegexPattern: результат работает как regex над путями")
    func globToRegexBehavior() throws {
        func matches(_ pattern: String, _ path: String) throws -> Bool {
            guard let rx = ProjectWebToolExecutor.globToRegexPattern(pattern),
                  let regex = try? NSRegularExpression(pattern: rx) else {
                Issue.record("не удалось построить regex из '\(pattern)'")
                return false
            }
            return regex.firstMatch(in: path,
                                    range: NSRange(path.startIndex..., in: path)) != nil
        }
        let nested = try matches("src/*.swift", "src/main.swift")
        #expect(nested)
        let deep = try matches("src/*.swift", "src/util/deep.swift")
        #expect(!deep, "* не пересекает /")
        let spanned = try matches("**/*.swift", "src/util/deep.swift")
        #expect(spanned)
        let top = try matches("*.swift", "main.swift")
        #expect(top)
        let underDir = try matches("*.swift", "sub/main.swift")
        #expect(!underDir)
        let question = try matches("a?c.txt", "abc.txt")
        #expect(question)
        let questionOverSlash = try matches("a?c.txt", "a/c.txt")
        #expect(!questionOverSlash)
        let digit = try matches("v[0-9].txt", "v7.txt")
        #expect(digit)
        let negatedDigit = try matches("v[!0-9].txt", "v7.txt")
        #expect(!negatedDigit)
        let negatedLetter = try matches("v[!0-9].txt", "vX.txt")
        #expect(negatedLetter)
        // '+' экранирован литералом: совпадёт ровно "a+b.txt", но не "aaab.txt".
        let plusLiteral = try matches("a+b.txt", "a+b.txt")
        #expect(plusLiteral, "плюс литерален, не квантификатор")
        let plusQuantified = try matches("a+b.txt", "aaab.txt")
        #expect(!plusQuantified, "экранированный плюс не должен быть квантификатором")
    }
}