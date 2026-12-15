import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Тексты журнала контекста и сообщений о целях, вынесенные из вьюх в
/// `ContextActionText`/`GoalFeedText`, и строки панелей, переведённые на `L.t`.
@Suite("ContextActionText")
struct ContextActionTextTests {
    private var query: PointContextQueryLogic.BoundedQuery {
        PointContextQueryLogic.bounded(
            message: "fix parser",
            plan: ContextQueryPlan(terms: [], symbols: [], files: [], lineNumbers: []))
    }

    @Test func emptyProjectIsNamedNotOpen() {
        #expect(ContextActionText.requestResult(priorTurns: 3, projectRoot: "")
            == "История: 3 ход(ов); проект: не открыт")
        #expect(ContextActionText.systemRequest(modelID: "m", projectRoot: "/p", mode: "code")
            == "Модель: m; проект: /p; режим: code")
    }

    @Test func indexAndMemoryLines() {
        #expect(ContextActionText.indexResult(fileCount: 0) == "Индекс пуст: файлов в индексе 0.")
        #expect(ContextActionText.indexResult(fileCount: 5) == "Файлов в индексе: 5.")
        #expect(ContextActionText.memoryStageDetail(fileCount: 0).isEmpty)
        #expect(ContextActionText.memoryStageDetail(fileCount: 2) == "файлов в индексе: 2")
        #expect(ContextActionText.memoryResult(failed: true, failureReason: "r", chunks: 9, mined: 9)
            == "Память проекта не прочитана: r")
        #expect(ContextActionText.memoryResult(failed: false, failureReason: "", chunks: 4, mined: 1)
            == "Чанков памяти: 4 (новых из переписки: 1).")
        #expect(ContextActionText.memoryResult(failed: false, failureReason: "", chunks: 4, mined: 0)
            == "Чанков памяти: 4.")
    }

    @Test func stageRequestsCarryTheQuerySummary() {
        let evidence = PointContextQueryLogic.evidenceRequestSummary(query)
        #expect(ContextActionText.skillsRequest(directoryPath: "/s", query: query)
            == "Каталог скиллов: /s\n\(evidence)")
        #expect(ContextActionText.filesRequest(query: query, budgetTokens: 10, maxFiles: 2)
            == "Бюджет: 10 токенов · кандидатов до 2\n\(evidence)")
        #expect(ContextActionText.filesRequest(query: query).hasPrefix(
            "Бюджет: \(TurnContextCompiler.defaultBudgetTokens) токенов · кандидатов до \(TurnContextCompiler.defaultMaxFiles)\n"))
    }

    @Test func ledgerRequestWithoutGoal() {
        #expect(ContextActionText.ledgerRequest(sessionID: "s1", goal: nil) == "Сессия: s1; цель: не задана")
        #expect(ContextActionText.ledgerRequest(sessionID: "s1", goal: "g") == "Сессия: s1; цель: g")
    }

    @Test func goalFeedTexts() {
        #expect(GoalFeedText.goalAchieved(title: "T") == "🎯 Цель выполнена: T. Запущена итоговая проверка плана.")
        #expect(GoalFeedText.commandFailed("boom") == "Ошибка команды цели: boom")
    }

    @Test func sectionTitlesMatchTheirProducers() {
        #expect(ContextSection.codeGraphTitle == "Граф кода")
        #expect(ContextSection.impactTitle == "Вопросы харнесса о зависимостях")
    }

    @Test func panelStringsAreTranslatedToRussian() {
        #expect(LocalizationRuntime.t("Connected: %@", language: .russian) == "Подключено: %@")
        #expect(LocalizationRuntime.t("Open screenshots folder", language: .russian) == "Открыть папку скриншотов")
        #expect(LocalizationRuntime.t("Connected: %@", language: .english) == "Connected: %@")
        for key in LocalizationRuntime.panelsRussian.keys {
            #expect(!key.unicodeScalars.contains { (0x400...0x4FF).contains(Int($0.value)) }, "\(key)")
        }
    }
}
