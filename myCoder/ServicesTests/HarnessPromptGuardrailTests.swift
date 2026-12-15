import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Условные правила harness: создание медиа (2D/3D), единая база и
/// интерактивные вопросы myCoder (директива 2026-11-14), правило тестов
/// хода с правками кода.
@MainActor
@Suite("Harness prompt guardrails — media, storage, questions, tests")
struct HarnessPromptGuardrailTests {

    // MARK: - Media creation guardrail (2D/3D objects and games)

    @Test("Нативный промпт несёт блок создания 2D/3D-объектов")
    func nativeRoutesCarryMediaReferenceGuardrail() throws {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build)
        let lower = native.lowercased()
        #expect(lower.contains("\"make an aquarium\""), "блок должен упоминать пример аквариума")
        #expect(lower.contains("reference images"), "должны требоваться референсы-картинки")
        #expect(lower.contains("skip ready-made 3d objects"), "нужна явная опция отказа от готовых 3D-объектов")
        #expect(lower.contains("choose which reference"), "юзер выбирает референс перед созданием")
        #expect(lower.contains("confirm"), "ничего не делается до подтверждения юзера")
        // Бесплатность готовых 3D-объектов — обязательная проверка.
        #expect(lower.contains("must be free"), "готовые 3D-объекты обязаны быть бесплатными")
        #expect(lower.contains("license"), "лицензию/цену нужно проверять")
        // Опция платных моделей по явному запросу.
        #expect(lower.contains("show paid 3d models"), "должна быть опция «покажи платные 3D модели»")
        // Порядок важен: референсы → выбор → проверка цены → платные модели.
        let reference = try #require(lower.range(of: "first find reference images"))
        let choice = try #require(lower.range(of: "let the user choose"))
        let price = try #require(lower.range(of: "must be free"))
        let paid = try #require(lower.range(of: "show paid 3d models"))
        #expect(reference.lowerBound < choice.lowerBound)
        #expect(choice.lowerBound < price.lowerBound)
        #expect(price.lowerBound < paid.lowerBound)
        // Ссылка на правило Problem solving — без дублирования инструкций.
        #expect(lower.contains("problem solving"), "блок должен ссылаться на существующее правило поиска готового")
        // Правило встречается ровно один раз (никаких дублей).
        let count = native.components(separatedBy: "skip ready-made 3D objects").count - 1
        #expect(count == 1, "правило задублировано: \(count) вхождений")
    }

    @Test("Web/OpenAI-маршруты несут компактную версию правила медиа")
    func webRoutesCarryCompactMediaGuardrail() throws {
        for route in [
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build)
            let lower = prompt.lowercased()
            #expect(lower.contains("\"make an aquarium\""), "web-маршрут \(route): пример аквариума")
            #expect(lower.contains("reference images"), "web-маршрут \(route): референсы-картинки")
            #expect(lower.contains("skip ready-made 3d objects"), "web-маршрут \(route): опция отказа от готовых 3D-объектов")
            #expect(lower.contains("let the user choose"), "web-маршрут \(route): юзер выбирает референс")
            #expect(lower.contains("must be free"), "web-маршрут \(route): готовые 3D-объекты бесплатны")
            #expect(lower.contains("show paid 3d models"), "web-маршрут \(route): опция платных моделей")
            // Порядок проверяем внутри медиа-блока: kickoff-блок проектов
            // теперь легально несёт «let the user choose» раньше по промпту.
            let mediaStart = try #require(lower.range(of: "\"make an aquarium\"")).lowerBound
            let mediaTail = mediaStart..<lower.endIndex
            let reference = try #require(lower.range(of: "first find reference images", range: mediaTail))
            let choice = try #require(lower.range(of: "let the user choose", range: mediaTail))
            let price = try #require(lower.range(of: "must be free", range: mediaTail))
            let paid = try #require(lower.range(of: "show paid 3d models", range: mediaTail))
            #expect(reference.lowerBound < choice.lowerBound)
            #expect(choice.lowerBound < price.lowerBound)
            #expect(price.lowerBound < paid.lowerBound)
        }
    }

    // MARK: - Пункт 13: интерактивные вопросы, единая база,
    // планирование как конечный продукт (директива 2026-11-14)

    @Test("Native-промпт несёт правило единой базы и интерактивные вопросы")
    func nativeSystemCarriesInteractiveQuestionsAndSingleDBRule() {
        // Правило единой базы адресовано только репозиторию самого myCoder.
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build, isMyCoderProject: true)
        let lower = native.lowercased()
        // Единая база: legacy-миграции больше нет, старые файлы не трогаем.
        #expect(lower.contains("single shared database"), "native: единая база")
        #expect(lower.contains("per-project"), "native: запрет per-project файлов")
        #expect(lower.contains("legacy project databases"), "native: старые БД не трогаем")
        #expect(lower.contains("ask before any migration"), "native: спрос перед любой миграцией")
        // Интерактивные вопросы в чате.
        #expect(lower.contains("interactively"), "вопросы — интерактивно")
        #expect(lower.contains("in the chat"), "вопросы — в чате")
        #expect(lower.contains("answer options"), "варианты ответов")
        #expect(lower.contains("custom answer"), "возможность своего ответа")
        #expect(lower.contains("predefined options"), "заложенные варианты")
        // Планирование как конечный продукт.
        #expect(lower.contains("final product"), "планирование — как конечный продукт")
        #expect(lower.contains("quick hack"), "не поделка на коленке")
        #expect(lower.contains("ask the user about the desired result"),
                "спросить юзера о желаемом результате")
    }

    @Test("Web/OpenAI-маршруты несут компактную версию правил п.13")
    func webRoutesCarryCompactInteractiveQuestionsRule() {
        for route in [
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let prompt = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build, isMyCoderProject: true)
            let lower = prompt.lowercased()
            #expect(lower.contains("single shared database"), "web-маршрут \(route): единая база")
            #expect(lower.contains("ask before any migration"), "web-маршрут \(route): спрос перед миграцией")
            #expect(lower.contains("ask the user"), "web-маршрут \(route): спросить пользователя")
            #expect(lower.contains("interactively"), "web-маршрут \(route): вопросы интерактивно")
            #expect(lower.contains("options"), "web-маршрут \(route): варианты ответов")
            #expect(lower.contains("custom answer"), "web-маршрут \(route): свой ответ")
            #expect(lower.contains("final product"), "web-маршрут \(route): конечный продукт")
            #expect(lower.contains("quick hack"), "web-маршрут \(route): не поделка")
        }
    }

    @Test("Правила п.13 встречаются в native ровно один раз (без дублей)")
    func interactiveQuestionsRuleIsNotDuplicatedInNative() {
        let native = TurnDelivery.systemInstruction(
            route: .mimoServe, userRules: "", projectRoot: "/project",
            isProject: true, agentMode: .build, isMyCoderProject: true)
        let count = native.lowercased().components(separatedBy: "single shared database").count - 1
        #expect(count == 1, "правило задублировано: \(count) вхождений")
    }

    @Test("Правило тестов: только затронутые после правки, полный — при финализации")
    func targetedTestingRuleReachesEveryRoute() {
        // Нативный маршрут и эмуляция веба получают один и тот же полный
        // текст — он модуль хода с правками, а не часть стабильного ядра.
        let full = HarnessPromptQuality.targetedTestingWorkflow
        #expect(full.contains("run ONLY the tests that cover what you touched"))
        #expect(full.contains("Run the FULL test suite exactly ONCE"))
        for route in [
            SendRoute.mimoServe,
            SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            SendRoute.web(configID: "cfg")
        ] {
            let fix = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build, message: "исправь ошибку сериализации")
            #expect(fix.components(separatedBy: full).count == 2,
                    "route \(route): полный текст прогона тестов входит ровно один раз")
            let explain = TurnDelivery.systemInstruction(
                route: route, userRules: "", projectRoot: "/project",
                isProject: true, agentMode: .build, message: "объясни как работает отправка")
            #expect(!explain.contains(full), "route \(route): ход только для чтения без правила тестов")
        }
        #expect(!HarnessPromptQuality.collaborationCore.contains("FULL suite once"))
    }
}
