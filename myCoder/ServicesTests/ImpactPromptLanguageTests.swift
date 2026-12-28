import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Язык инструкций для анализа зависимостей")
struct ImpactPromptLanguageTests {
    /// - Input: пустой индекс и намерение рефакторинга без маркера в сообщении.
    /// - Output: отчёт на русском по умолчанию и на английском для остальных языков.
    /// - What: проверяет предупреждения, искусственный маркер, порядок работ и вопросы.
    /// - Dependencies: ImpactAnalyzer, AppLanguage, ContextSection.
    @Test("Пустой индекс сохраняет предупреждения и локализует намерение")
    func emptyGraph() throws {
        let report = try #require(ImpactAnalyzer.analyze(
            message: "Clean up the storage layer", seeds: [], graph: .empty, intent: .refactor
        ))
        let russian = report.section(language: .russian)
        #expect(report.section() == russian)
        #expect(russian.body.contains("Признаки изменения в запросе: намерение: refactor."))
        #expect(russian.body.contains("Ядро задачи не найдено в индексе"))
        #expect(russian.body.contains("3. Измени ядро: найденный механизм"))
        #expect(russian.body.contains("Подтверждённых связей в выбранном срезе нет."))

        let english = report.section(language: .english)
        #expect(english.title == ContextSection.impactTitle)
        #expect(english.body.contains("Change indicators in the request: intent: refactor."))
        #expect(english.body.contains("graph may be incomplete"))
        #expect(english.body.contains("no core symbols"))
        #expect(english.body.contains("no confirmed connections"))
        #expect(english.body.contains("Dependencies may still exist"))
        #expect(english.body.contains("3. Update the mechanism you identified"))
        #expect(english.body.contains("analyze it without changing files"))
        #expect(english.body.range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil)
        for language in AppLanguage.allCases where language != .russian {
            #expect(report.section(language: language) == english)
        }
    }

    /// - Input: входящий тест и исходящая эвристическая связь с состоянием UI.
    /// - Output: подписи обоих рёбер, решения, вопросы и точные ссылки.
    /// - What: проверяет перевод всех инструкций и сохранность координат ссылок.
    /// - Dependencies: CodeSymbol, ImpactGraph, ImpactAnalyzer, TaskReference.
    @Test("Английский отчёт различает подтверждённые и эвристические связи")
    func populatedGraph() throws {
        let core = CodeSymbol(path: "Store.swift", name: "save", kind: "func", startLine: 2, endLine: 5)
        let view = CodeSymbol(path: "UI/SettingsView.swift", name: "folder", kind: "var", startLine: 8, endLine: 8)
        let test = CodeSymbol(path: "Tests/StoreTests.swift", name: "testSave", kind: "func", startLine: 9, endLine: 12)
        let graph = ImpactGraph(symbolsByID: [core.id: core, view.id: view, test.id: test], edges: [
            CodeEdge(from: core.id, to: view.id, kind: .calls, confidence: .heuristic),
            CodeEdge(from: test.id, to: core.id, kind: .tests, confidence: .exact)
        ])
        let report = try #require(ImpactAnalyzer.analyze(
            message: "Replace save", seeds: [core], graph: graph, depth: 1, maxDependents: 4
        ))
        let english = report.section(language: .english).body
        #expect(english.contains("Change indicators in the request: replace."))
        #expect(english.contains("depth: 1, relation limit: 4"))
        #expect(english.contains("3. Update save according to the new contract and test."))
        #expect(english.contains("Store.swift:2-5 save → UI/SettingsView.swift:8-8 folder"))
        #expect(english.contains("Tests/StoreTests.swift:9-12 testSave → Store.swift:2-5 save"))
        #expect(english.contains("heuristic, verify this hypothesis against the source"))
        #expect(english.contains("tests, exact; depth 1"))
        #expect(english.components(separatedBy: "check every consumer before removing it").count == 3)
        #expect(english.contains("Check UI/SettingsView.swift"))
        #expect(english.contains("Check Tests/StoreTests.swift"))
        #expect(english.contains("Who else reads or writes this state?"))
        #expect(english.range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil)

        let russian = report.section(language: .russian).body
        #expect(russian.contains("heuristic; гипотеза — проверь по исходникам; глубина 1"))
        #expect(russian.contains("Проверь конкретные файлы: UI/SettingsView.swift"))
        #expect(russian.contains("Проверь: Tests/StoreTests.swift"))
        #expect(russian.contains("Кто ещё читает или пишет это состояние?"))
        #expect(report.references(language: .russian) == report.refs)
        #expect(report.refs.contains { $0.why == "зависимость: calls, heuristic" })
        let refs = report.references(language: .english)
        #expect(refs.count == 2)
        #expect(refs.contains(TaskReference(path: view.path, symbol: view.name, startLine: 8, endLine: 8,
                                            why: "dependency: calls, heuristic")))
        #expect(refs.contains(TaskReference(path: test.path, symbol: test.name, startLine: 9, endLine: 12,
                                            why: "dependency: tests, exact")))
    }

    /// - Input: фрагмент русского запроса, кириллические символы и пути.
    /// - Output: английские инструкции с исходными данными проекта.
    /// - What: отделяет пользовательский маркер и имена файлов от шаблонов.
    /// - Dependencies: CodeSymbol, CodeEdge, ImpactAnalyzer.
    @Test("Маркеры запроса, имена и пути сохраняют исходный язык")
    func projectText() throws {
        let core = CodeSymbol(path: "Ядро/Склад.swift", name: "сохранить", kind: "func", startLine: 1, endLine: 2)
        let caller = CodeSymbol(path: "UI/Выбор.swift", name: "выбрать", kind: "func", startLine: 3, endLine: 4)
        let graph = ImpactGraph(symbolsByID: [core.id: core, caller.id: caller], edges: [
            CodeEdge(from: caller.id, to: core.id, kind: .calls, confidence: .exact)
        ])
        let report = try #require(ImpactAnalyzer.analyze(
            message: "Удали сохранить", seeds: [core], graph: graph, intent: .refactor
        ))
        let english = report.section(language: .english).body
        #expect(english.contains("Change indicators in the request: удал."))
        #expect(!english.contains("intent: refactor"))
        #expect(english.contains("UI/Выбор.swift:3-4 выбрать → Ядро/Склад.swift:1-2 сохранить"))
        #expect(english.contains("3. Update сохранить according to the new contract and test."))
        #expect(english.contains("Check UI/Выбор.swift"))
    }

    /// - Input: вручную переданные метки, вопросы и пояснения к ссылке.
    /// - Output: исходные значения внутри английского оформления.
    /// - What: исключает подстановку перевода по совпадению с текстом шаблона.
    /// - Dependencies: ImpactReport, ImpactDependency, ImpactFate, TaskReference.
    @Test("Внешние инструкции и пояснения остаются дословными")
    func customText() {
        let dependency = ImpactDependency(name: "путь", kind: "var", path: "Файл.swift", startLine: 7,
                                          edge: .calls, confidence: .heuristic, depth: 1, isTest: false)
        let report = ImpactReport(
            triggers: ["намерение: refactor"], affected: [], dependents: [dependency],
            fates: [ImpactFate(dependency: dependency, question: "Кто использует путь?")],
            order: ["Проверь журнал"], questions: ["Какой формат нужен?"],
            refs: [TaskReference(path: dependency.path, why: "зависимость: ручное пояснение")]
        )
        let english = report.section(language: .english).body
        #expect(english.contains("Change indicators in the request: намерение: refactor."))
        #expect(english.contains("Файл.swift:7 путь"))
        #expect(english.contains("Кто использует путь?"))
        #expect(english.contains("Проверь журнал"))
        #expect(english.contains("Какой формат нужен?"))
        #expect(report.references(language: .english) == report.refs)
    }
}
