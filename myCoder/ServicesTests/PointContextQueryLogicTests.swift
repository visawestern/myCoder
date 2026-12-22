import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import Synchronization

/// Запросы стадий точечного контекста должны быть фокусными: сущности и
/// термины текущего шага, с капой, без истории и служебного boilerplate.
/// Живой баг 2026-12-08: «Запрос к графу» содержал весь синтезированный
/// промпт цели (план целиком + последний ответ модели + хвост токенов),
/// из-за чего граф, файлы и скиллы ранжировались по мусору.
@Suite("PointContextQueryLogic: фокусный запрос вместо дампа всего хода")
struct PointContextQueryLogicTests {

    /// Goal-промпт в формате GoalPromptBuilder.fullPrompt: цель, план,
    /// продолжение и (важно!) последний ответ модели с мусором.
    private var goalPrompt: String {
        """
        Цель: сделать аналог XSpider с матрицей CVE и связкой новость→PoC

        План:
        1. [done] Инспекция старых контрактов hostsHtml и logf_f
        2. [in_progress] Инспекция контрактов: web.rs pocs_page pocs_set_all pocs_toggle, web_pages.rs poc_offcanvas severity_badge, реестр PoC meta.json — зафиксировать связку новость→PoC
           2.1. [in_progress] Изучить сигнатуры функций в auditdeck/src/web.rs
           2.2. [todo] Проверить структуру auditdeck/src/web_pages.rs
        3. [todo] TDD red: тест на docs/THREATS_MATRIX_RU.html без CDN

        Продолжение:
        Продолжай по плану, обнови прогресс. План ещё не полностью готов.

        Последний ответ модели:
        Составлю через todo инструменты затем начну research потом генерацию standalone html hostsHtml die logf_ f progress_json poc_kernel_cve_2026_98432_tcp_uaf/meta.json .smoke/login_e2e.mjs
        """
    }

    @Test("activeText берёт текущий шаг и заголовок цели, а не последний ответ")
    func activeTextExcludesLastAnswer() {
        let active = PointContextQueryLogic.activeText(from: goalPrompt)
        #expect(active.contains("аналог XSpider"))
        #expect(active.contains("pocs_page"))
        #expect(active.contains("auditdeck/src/web.rs"))
        #expect(!active.contains("hostsHtml"), "мусор последнего ответа не должен попадать в активный запрос")
        #expect(!active.contains("login_e2e"))
        #expect(!active.contains("Продолжай по плану"))
    }

    @Test("bounded: символы и файлы текущего шага, последний ответ отрезан")
    func boundedUsesCurrentStepOnly() {
        let plan = ContextQueryPlanner.plan(for: goalPrompt)
        let bounded = PointContextQueryLogic.bounded(message: goalPrompt, plan: plan)

        #expect(bounded.symbols.contains("pocs_page"))
        #expect(bounded.symbols.contains("pocs_set_all"))
        #expect(bounded.files.contains("auditdeck/src/web.rs"))
        #expect(bounded.files.contains("auditdeck/src/web_pages.rs"))
        #expect(!bounded.symbols.contains("hostsHtml"))
        #expect(!bounded.files.contains(".smoke/login_e2e.mjs"))
        #expect(!bounded.terms.contains("login_e2e"))
    }

    @Test("bounded: капы держат запрос коротким даже на гигантском входе")
    func boundedCapsLength() {
        let filler = (0..<400).map { "token\($0)extra" }.joined(separator: " ")
        let giant = goalPrompt + "\n" + filler
        let plan = ContextQueryPlanner.plan(for: giant)
        let bounded = PointContextQueryLogic.bounded(message: giant, plan: plan)

        #expect(bounded.symbols.count <= 16)
        #expect(bounded.terms.count <= 24)
        #expect(bounded.files.count <= 8)
        #expect(bounded.searchText.utf8.count <= 1200)
    }

    @Test("bounded: служебные слова goal-обвязки не попадают в термины")
    func boilerplateIsFiltered() {
        let plan = ContextQueryPlanner.plan(for: goalPrompt)
        let bounded = PointContextQueryLogic.bounded(message: goalPrompt, plan: plan)
        for boilerplate in ["продолжай", "плану", "обнови", "прогресс", "последний", "модели", "составлю"] {
            #expect(!bounded.terms.contains(boilerplate), "\(boilerplate) — служебное слово, не поисковый термин")
        }
    }

    @Test("Обычный короткий запрос не ломается: символы, файлы и термины на месте")
    func shortMessageStillWorks() {
        let message = "Исправь pocs_toggle в auditdeck/src/web.rs, он не обновляет meta.json при ошибке"
        let plan = ContextQueryPlanner.plan(for: message)
        let bounded = PointContextQueryLogic.bounded(message: message, plan: plan)
        #expect(bounded.symbols.contains("pocs_toggle"))
        #expect(bounded.files.contains("auditdeck/src/web.rs"))
        #expect(bounded.files.contains("meta.json"))
        #expect(bounded.searchText.contains("pocs_toggle"))
    }

    @Test("Сводка запроса к графу короткая, с числом файлов индекса")
    func graphSummaryIsShort() {
        let plan = ContextQueryPlanner.plan(for: goalPrompt)
        let bounded = PointContextQueryLogic.bounded(message: goalPrompt, plan: plan)
        let summary = PointContextQueryLogic.graphRequestSummary(bounded, indexedFileCount: 5572)
        #expect(summary.contains("pocs_page"))
        #expect(summary.contains("5572"))
        #expect(summary.utf8.count <= 280)
        #expect(!summary.contains("Продолжай по плану"))
    }

    @Test("Пустой план цели: активный текст — только заголовок, без последнего ответа")
    func emptyPlanGoalFallsBackToTitle() {
        let prompt = """
        Цель: тестовая цель xyzzy

        План:
        (план пуст)

        Продолжение:
        Продолжай

        Последний ответ модели:
        мусорный ответ hostsHtml с хвостом logf_f
        """
        let active = PointContextQueryLogic.activeText(from: prompt)
        #expect(active.contains("тестовая цель xyzzy"))
        #expect(!active.contains("hostsHtml"))
    }

    @Test("Английский goal-промпт: текущий шаг без последнего ответа")
    func englishGoalPrompt() {
        let prompt = """
        Goal: build scanner matrix

        Plan:
        1. [in_progress] Inspect pocs_page in web.rs
        2. [todo] Write matrix.html

        Continuation:
        Continue with the plan

        Model's last answer:
        junk_token_here should_not_leak
        """
        let active = PointContextQueryLogic.activeText(from: prompt)
        #expect(active.contains("pocs_page"))
        #expect(!active.contains("junk_token_here"))
    }

    @Test("Текущее подзадание: соседние подзадачи берутся, следующий шаг — нет")
    func subtaskCurrentIncludesSiblings() {
        let prompt = """
        Цель: тестовая цель

        План:
        1. [todo] Шаг один alpha_one
        2. [todo] Шаг два beta_two
           2.1. [in_progress] Подзадача gamma_three
           2.2. [todo] Подзадача delta_four
        3. [todo] Шаг три epsilon_five
        """
        let active = PointContextQueryLogic.activeText(from: prompt)
        #expect(active.contains("gamma_three"))
        #expect(active.contains("delta_four"))
        #expect(!active.contains("epsilon_five"))
        #expect(!active.contains("alpha_one"))
    }

    @Test("В пакет с одним местом попадает файл текущего шага, а не старого ответа")
    func compilerRanksCurrentStepFirst() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-active-query-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = [
            ("Glyph.swift", "let drawingCode = 17\n"),
            ("Shelf.swift", "func decoy_noise() { print(91) }\n"),
        ]
        let records = try files.map { path, text in
            try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
            return FileIndexRecord(path: path, hash: path, size: text.utf8.count,
                                   lastModified: 0, language: "swift", searchableText: text)
        }
        let board = ContextBoardBuilder.build(projectPath: root.path, records: records)
        let pack = TurnContextCompiler.compile(
            message: """
            Цель: проверка

            План:
            1. [in_progress] Изучить glyph
            2. [todo] Изучить decoy_noise

            Последний ответ модели:
            decoy_noise
            """,
            board: board, projectRoot: root.path, maxFiles: 1
        )
        #expect(pack.manifest.included == ["Glyph.swift"])
        #expect(pack.sections.contains { $0.title == "Glyph.swift" && $0.body.contains("let drawingCode = 17") })
        #expect(!pack.sections.contains { $0.title == "Shelf.swift" })
    }

    @Test("Стадия графа записывает фокусную сводку, но не сырой запрос хода")
    func pipelineLogsBoundedQuery() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-graph-journal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let message = """
        Цель: улучшить сортировку полок

        План:
        1. [in_progress] Изучить arrangeShelves в Shelf.swift
        2. [todo] Обновить руководство

        Последний ответ модели:
        RAW_TURN_MARKER_989 \(String(repeating: "лишний текст ", count: 150))
        """
        let source = "func arrangeShelves() {}\n"
        try source.write(to: root.appendingPathComponent("Shelf.swift"), atomically: true, encoding: .utf8)
        let indexed = [
            FileIndexRecord(path: "Shelf.swift", hash: "shelf", size: source.utf8.count,
                            lastModified: 0, language: "swift", searchableText: source)
        ]
        let skills = root.appendingPathComponent("skills", isDirectory: true)
        let query = PointContextQueryLogic.bounded(message: message, plan: ContextQueryPlanner.plan(for: message))
        let log = Mutex(ContextAssemblyLogLogic.Log.empty)
        defer { ProjectDatabaseManager.evictProject(projectPath: root.path) }

        _ = TurnContextCompiler.compile(
            message: message, board: ContextBoardBuilder.build(projectPath: root.path, records: indexed),
            projectRoot: root.path, skillsDirectory: skills, records: indexed,
            onStage: { stage in
                let request = ContextActionText.compilerStageRequest(
                    stage, message: message, query: query, skillsDirectoryPath: skills.path,
                    indexedFileCount: indexed.count
                )
                log.withLock {
                    $0 = ContextAssemblyLogLogic.start(
                        key: stage.rawValue, title: ContextAssemblyLogLogic.title(for: stage),
                        request: request, processing: ContextStageLogLogic.line(for: stage), in: $0
                    )
                }
            }
        )

        let entries = log.withLock { $0.entries }
        let graph = try #require(entries.first { $0.key == ContextAssemblyLogLogic.graphKey })
        #expect(entries.filter { $0.key == ContextAssemblyLogLogic.graphKey }.count == 1)
        #expect(graph.request.hasPrefix("Запрос к графу:"))
        #expect(graph.request.contains("arrangeShelves"))
        #expect(graph.request.contains("Shelf.swift"))
        #expect(graph.request.contains("в индексе файлов: 1"))
        #expect(graph.request.utf8.count <= 280)
        #expect(!graph.request.contains("RAW_TURN_MARKER_989"))
        #expect(entries.first { $0.key == ContextAssemblyLogLogic.skillsKey }?.request.contains(skills.path) == true)
        #expect(entries.first { $0.key == ContextAssemblyLogLogic.filesKey }?.request.hasPrefix("Бюджет:") == true)
    }
}
