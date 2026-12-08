import Foundation
import Testing
@testable import myCoder

/// Покрытие `GoalPlanSyncService`: запись todo-чеклиста в план видимой цели
/// (`sync(todoItems:)`/`sync(steps:)` через приватный `apply` — все guard-ветки:
/// пустой план, нет подходящей цели, план не изменился, успех + persist +
/// уведомление), восстановление плана из `todos.json`
/// (`recoveredPlan`: свой план приоритетнее, array/dict-формы файла,
/// отсутствие/битый файл) и `healPlanIfNeeded` (пусто/изменение/без изменений).
///
/// Все зависимости инъецируются: `homeDirectory` — временный каталог,
/// `fileManager` — дефолтный; `GoalStore.save` сеет goals.json.
@Suite("GoalPlanSyncService — todo-чеклист → план цели")
struct GoalPlanSyncServiceTests {

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-goal-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func goal(id: UUID = UUID(),
                      state: UserGoal.State = .active,
                      plan: [UserGoal.PlanItem] = [],
                      chatID: String? = nil,
                      projectPath: String? = nil) -> UserGoal {
        UserGoal(id: id, title: "Цель", plan: plan, state: state,
                 createdAt: Date(), updatedAt: Date(),
                 projectPath: projectPath, chatID: chatID)
    }

    private func seed(_ goals: [UserGoal], home: URL) throws {
        try GoalStore.save(goals, homeDirectory: home)
    }

    private func todo(_ content: String, status: String = "pending") -> [String: Any] {
        ["content": content, "status": status]
    }

    // MARK: - sync(todoItems:)

    @Test("sync(todoItems): план изменился — true и запись в goals.json")
    func syncUpdatesPlan() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = goal()
        try seed([goal], home: home)

        let changed = GoalPlanSyncService.sync(
            todoItems: [todo("Шаг 1"), todo("Шаг 2", status: "completed")],
            context: GoalContext(), homeDirectory: home)
        #expect(changed)

        let reloaded = GoalStore.load(homeDirectory: home)
        #expect(reloaded.first?.plan.count == 2)
        #expect(reloaded.first?.plan.first?.title == "Шаг 1")
        #expect(reloaded.first?.plan.last?.status == .done)
    }

    @Test("sync(todoItems): тот же план — false (обновление не нужно)")
    func syncIdempotent() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let items = [todo("Шаг 1")]
        let plan = GoalPlanSyncLogic.planItems(fromTodoItems: items)
        try seed([goal(plan: plan)], home: home)

        #expect(GoalPlanSyncService.sync(
            todoItems: items, context: GoalContext(), homeDirectory: home) == false)
    }

    @Test("sync(todoItems): пустой чеклист — false")
    func syncEmptyPlan() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try seed([goal()], home: home)
        // Пустые элементы не дают план (content обязателен).
        #expect(GoalPlanSyncService.sync(
            todoItems: [], context: GoalContext(), homeDirectory: home) == false)
        #expect(GoalPlanSyncService.sync(
            todoItems: [["status": "pending"]], context: GoalContext(),
            homeDirectory: home) == false)
    }

    @Test("sync(todoItems): нет видимой цели — false")
    func syncNoGoal() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // Цель привязана к другому чату — в нашем контексте не видна.
        try seed([goal(chatID: "other-chat")], home: home)
        #expect(GoalPlanSyncService.sync(
            todoItems: [todo("Шаг")], context: GoalContext(chatID: "my-chat"),
            homeDirectory: home) == false)
    }

    @Test("sync(todoItems): запись плана не удалась (read-only store) — false")
    func syncWriteFails() throws {
        let home = try tempHome()
        // Каталог store'а (.mycoder под home) — только чтение. Сам home
        // остаётся writable: чтение goals.json идёт через .mycoder,
        // а атомарная запись — в него же (проверено 2026-11-19: chmod
        // одного home не мешал — подкаталог сохранял 0700).
        let appDir = home.appendingPathComponent(".mycoder", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: appDir.path)
            try? FileManager.default.removeItem(at: home)
        }
        let goal = goal()
        try seed([goal], home: home)
        #expect(FileManager.default.fileExists(atPath: appDir.path))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: appDir.path)

        #expect(GoalPlanSyncService.sync(
            todoItems: [todo("Шаг")], context: GoalContext(),
            homeDirectory: home) == false)
        // План на диске не появился.
        #expect(GoalStore.load(homeDirectory: home).first?.plan.isEmpty == true)
    }

    @Test("sync(todoItems): все цели завершены — false")
    func syncAllGoalsDone() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try seed([goal(state: .done)], home: home)
        #expect(GoalPlanSyncService.sync(
            todoItems: [todo("Шаг")], context: GoalContext(), homeDirectory: home) == false)
    }

    @Test("sync(todoItems): активная цель приоритетнее незавершённой новой")
    func syncPrefersActiveGoal() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let pending = goal(state: .pending)
        let active = goal(state: .active)
        // save сортирует по updatedAt при load — сеем оба, оба видимы.
        try seed([pending, active], home: home)

        let changed = GoalPlanSyncService.sync(
            todoItems: [todo("Шаг")], context: GoalContext(), homeDirectory: home)
        #expect(changed)

        let reloaded = GoalStore.load(homeDirectory: home)
        // Обновилась АКТИВНАЯ цель, pending осталась без плана.
        #expect(reloaded.first(where: { $0.id == active.id })?.plan.count == 1)
        #expect(reloaded.first(where: { $0.id == pending.id })?.plan.isEmpty == true)
    }

    // MARK: - sync(steps:)

    @Test("sync(steps): шаги панели — план в том же порядке со статусами")
    func syncFromSteps() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try seed([goal()], home: home)

        let steps = [
            TaskStep(title: "Панель-1", status: .completed),
            TaskStep(title: "Панель-2", status: .inProgress),
            TaskStep(title: "Панель-3", status: .waiting)
        ]
        #expect(GoalPlanSyncService.sync(
            steps: steps, context: GoalContext(), homeDirectory: home))

        let plan = GoalStore.load(homeDirectory: home).first?.plan ?? []
        #expect(plan.map(\.title) == ["Панель-1", "Панель-2", "Панель-3"])
        #expect(plan.map(\.status) == [.done, .inProgress, .todo])
    }

    // MARK: - recoveredPlan

    @Test("recoveredPlan: у цели уже есть план — он возвращается как есть")
    func recoveredPlanKeepsExisting() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let existing = [UserGoal.PlanItem(title: "Уже есть", status: .inProgress, note: nil)]
        // Даже когда todos.json на диске — свой план приоритетнее.
        let todosURL = MyCoderPaths.sessionTodosURL(sessionId: "s1", homeDirectory: home)
        try FileManager.default.createDirectory(
            at: todosURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"[{"content":"Из файла","status":"pending"}]"#.utf8).write(to: todosURL)
        #expect(GoalPlanSyncService.recoveredPlan(
            for: goal(plan: existing, chatID: "s1"), homeDirectory: home) == existing)
    }

    @Test("recoveredPlan: todos.json — три формы (array, dict.todos, мусор/нет файла)")
    func recoveredPlanFileShapes() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = MyCoderPaths.sessionTodosURL(sessionId: "s1", homeDirectory: home)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        // 1. Чистый массив.
        try Data(#"[{"content":"Раз","status":"completed"},{"content":"Два"}]"#.utf8).write(to: url)
        let fromArray = GoalPlanSyncService.recoveredPlan(
            for: goal(chatID: "s1"), homeDirectory: home)
        #expect(fromArray.map(\.title) == ["Раз", "Два"])
        #expect(fromArray.first?.status == .done)

        // 2. Словарь с ключом todos.
        try Data(#"{"todos":[{"content":"Три","status":"running"}]}"#.utf8).write(to: url)
        let fromDict = GoalPlanSyncService.recoveredPlan(
            for: goal(chatID: "s1"), homeDirectory: home)
        #expect(fromDict.map(\.title) == ["Три"])
        #expect(fromDict.first?.status == .inProgress)

        // 3. Незнакомая форма — пусто.
        try Data(#"{"other":[]}"#.utf8).write(to: url)
        #expect(GoalPlanSyncService.recoveredPlan(
            for: goal(chatID: "s1"), homeDirectory: home).isEmpty)

        // 4. Битый JSON — пусто.
        try Data("not json".utf8).write(to: url)
        #expect(GoalPlanSyncService.recoveredPlan(
            for: goal(chatID: "s1"), homeDirectory: home).isEmpty)

        // 5. Файла нет — пусто.
        try FileManager.default.removeItem(at: url)
        #expect(GoalPlanSyncService.recoveredPlan(
            for: goal(chatID: "s1"), homeDirectory: home).isEmpty)
    }

    @Test("recoveredPlan: привязанная к чату цель не берёт проектный todos.json")
    func recoveredPlanChatBoundSkipsProjectTodos() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = FileManager.default.temporaryDirectory
            .appendingPathComponent("proj-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: project) }
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        // Проектный общий чеклист (12 пунктов N1) — чужой для чата N3.
        let projectTodos = MyCoderPaths.todosURL(projectPath: project.path)
        try FileManager.default.createDirectory(
            at: projectTodos.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"[{"content":"N1 чужой пункт","status":"completed"}]"#.utf8).write(to: projectTodos)

        // Цель привязана к N3: проектный файл игнорируется…
        let bound = goal(chatID: "chat-n3", projectPath: project.path)
        #expect(GoalPlanSyncService.recoveredPlan(for: bound, homeDirectory: home).isEmpty)

        // …а непривязанная проектная цель по-прежнему его читает.
        let unbound = goal(chatID: nil, projectPath: project.path)
        #expect(GoalPlanSyncService.recoveredPlan(
            for: unbound, homeDirectory: home).map(\.title) == ["N1 чужой пункт"])
    }

    @Test("recoveredPlan: общий ~/.mycoder/todos.json чужим целям не подставляется")
    func recoveredPlanIgnoresSharedLegacyTodos() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // Общий legacy-чеклист (аквариум и т.п.) лежит в корне ~/.mycoder.
        let legacyURL = MyCoderPaths.todosURL(projectPath: home.path)
        try FileManager.default.createDirectory(
            at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"[{"content":"Рыбы"},{"content":"Трава"}]"#.utf8).write(to: legacyURL)

        // Standalone-цель с chatID читает только свой per-session файл.
        #expect(GoalPlanSyncService.recoveredPlan(
            for: goal(chatID: "s1"), homeDirectory: home).isEmpty)

        // Standalone-цель без chatID не берёт чужой общий чеклист вообще.
        #expect(GoalPlanSyncService.recoveredPlan(
            for: goal(), homeDirectory: home).isEmpty)
    }

    @Test("recoveredPlan: projectPath цели важнее homeDirectory")
    func recoveredPlanUsesProjectRoot() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = try tempHome()
        defer { try? FileManager.default.removeItem(at: project) }
        let projectTodos = MyCoderPaths.todosURL(projectPath: project.path)
        try FileManager.default.createDirectory(
            at: projectTodos.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"[{"content":"Проектный шаг"}]"#.utf8).write(to: projectTodos)

        let plan = GoalPlanSyncService.recoveredPlan(
            for: goal(projectPath: project.path), homeDirectory: home)
        #expect(plan.map(\.title) == ["Проектный шаг"])
    }

    // MARK: - healPlanIfNeeded

    @Test("healPlanIfNeeded: recovered пуст — план не трогаем")
    func healKeepsGoalWithoutTodos() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = goal()
        try seed([goal], home: home)

        let healed = GoalPlanSyncService.healPlanIfNeeded(
            for: goal, homeDirectory: home)
        #expect(healed.isEmpty)
        #expect(GoalStore.load(homeDirectory: home).first?.plan.isEmpty == true)
    }

    @Test("healPlanIfNeeded: recovered изменил план — сохраняет и возвращает")
    func healUpdatesPlan() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = goal(chatID: "s1")
        try seed([goal], home: home)
        let url = MyCoderPaths.sessionTodosURL(sessionId: "s1", homeDirectory: home)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"[{"content":"Выздоровленный шаг"}]"#.utf8).write(to: url)

        let healed = GoalPlanSyncService.healPlanIfNeeded(
            for: goal, homeDirectory: home)
        #expect(healed.map(\.title) == ["Выздоровленный шаг"])
        // План сохранился в goals.json.
        #expect(GoalStore.load(homeDirectory: home).first?.plan.map(\.title) == ["Выздоровленный шаг"])
    }

    @Test("healPlanIfNeeded: recovered совпал с планом — без записи")
    func healNoOpWhenEqual() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let plan = [UserGoal.PlanItem(title: "Тот же шаг", status: .todo, note: nil)]
        let goal = goal(plan: plan, chatID: "s1")
        try seed([goal], home: home)
        let url = MyCoderPaths.sessionTodosURL(sessionId: "s1", homeDirectory: home)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"[{"content":"Тот же шаг","status":"pending"}]"#.utf8).write(to: url)

        let healed = GoalPlanSyncService.healPlanIfNeeded(
            for: goal, homeDirectory: home)
        #expect(healed == plan)
        // План остался ровно тем же (одним шагом).
        #expect(GoalStore.load(homeDirectory: home).first?.plan == plan)
    }
}