import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Компакция истории чата")
struct HistoryCompactifierTests {

    private func turn(_ role: String, _ content: String) -> ChatHistoryBuilder.Turn {
        ChatHistoryBuilder.Turn(role: role, content: content, isFinished: true)
    }

    @Test("Сжатая история — цепочка тезисов, не сырой текст")
    func compactProducesThesisChain() {
        let turns = [
            turn("user", "Исправь баг в UserStore.swift"),
            turn("assistant", "Сделано: поправил метод loadUser, добавил тест.")
        ]
        let body = HistoryCompactifier.compact(turns)
        #expect(body.contains("История чата (сжатая"))
        #expect(body.contains("1. [Пользователь]"))
        #expect(body.contains("2. [Ассистент]"))
        #expect(body.contains("[сделано]"))
        // Raw dump must not leak verbatim.
        #expect(!body.contains("[Пользователь] Исправь баг"))
    }

    @Test("Статус делается по версии чата")
    func statusClassification() {
        #expect(HistoryCompactifier.classify("Сделано: добавил тест", role: "assistant") == .done)
        #expect(HistoryCompactifier.classify("Нужно ещё поправить парсер", role: "assistant") == .notDone)
        #expect(HistoryCompactifier.classify("А что будет с кэшем?", role: "assistant") == .open)
        // Empty/ambiguous assistant turn without completion verbs → not done.
        #expect(HistoryCompactifier.classify("Посмотрел код", role: "assistant") == .notDone)
    }

    @Test("Разбиение на предложения не режет пути")
    func splitKeepsPathsTogether() {
        let sentences = HistoryCompactifier.splitSentences("Открой file.swift. Поправь v1.2. Готово!")
        #expect(sentences == ["Открой file.swift.", "Поправь v1.2.", "Готово!"])
    }

    @Test("Ключевые тезисы распознаются")
    func keyThesisDetection() {
        #expect(HistoryCompactifier.isKeyThesis("исправил файл UserStore.swift"))
        #expect(HistoryCompactifier.isKeyThesis("решили взять gpt-4o"))
        #expect(!HistoryCompactifier.isKeyThesis("да"))
    }

    @Test("Пустая история даёт пустую секцию")
    func emptyHistory() {
        #expect(HistoryCompactifier.compact([]) == "")
    }

    @Test("Последние вопросы с ответами сохраняются дословно")
    func recentExchangesKeepsLastQuestions() {
        let turns = [
            ChatHistoryBuilder.Turn(role: "user", content: "как сделать аквариум?", isFinished: true),
            ChatHistoryBuilder.Turn(role: "assistant", content: "Предлагаю стиль 1.", isFinished: true),
            ChatHistoryBuilder.Turn(role: "user", content: "а какой стиль лучше?", isFinished: true),
            ChatHistoryBuilder.Turn(role: "assistant", content: "Здесь варианты: 1, 2, 3.", isFinished: true),
            ChatHistoryBuilder.Turn(role: "user", content: "сделай вариант 2", isFinished: true),
            ChatHistoryBuilder.Turn(role: "assistant", content: "Делаю.", isFinished: true)
        ]
        let text = HistoryCompactifier.recentExchanges(turns)
        // Два последних ВОПРОСА с ответами сохраняются дословно; команда
        // без '?' не является вопросом и не вытесняет их.
        #expect(text.contains("как сделать аквариум?"))
        #expect(text.contains("Предлагаю стиль 1."))
        #expect(text.contains("а какой стиль лучше?"))
        #expect(text.contains("Здесь варианты: 1, 2, 3."))
    }

    @Test("Мало вопросов — хвост дополняется последними обменами")
    func recentExchangesBackfillsNonQuestions() {
        let turns = [
            ChatHistoryBuilder.Turn(role: "user", content: "привет", isFinished: true),
            ChatHistoryBuilder.Turn(role: "assistant", content: "здравствуйте", isFinished: true),
            ChatHistoryBuilder.Turn(role: "user", content: "начнём", isFinished: true),
            ChatHistoryBuilder.Turn(role: "assistant", content: "ок", isFinished: true)
        ]
        let text = HistoryCompactifier.recentExchanges(turns, count: 2)
        #expect(text.contains("начнём"))
        #expect(text.contains("привет"))
        #expect(text.contains("здравствуйте"))
    }
}

@MainActor
@Suite("Новые дефолты контекста")
struct ContextDefaultsTests {

    @Test("Бюджет чтения файлов — 128 000 токенов")
    func defaultBudgetIs128k() {
        #expect(TurnContextCompiler.defaultBudgetTokens == 128_000)
    }

    @Test("Каталог скиллов вмещает весь установленный набор (≥106)")
    func skillCatalogCapSufficient() {
        #expect(TurnEvidence.maxSkillCatalog >= 106)
        #expect(LocalPlannerPromptBuilder.maxSkillCatalogItems >= 106)
    }

    // MARK: - classify

    @Test("classify: вопросы, done/notDone и роль ассистента")
    func classifyTheses() {
        // Вопрос — открыт (все три маркера вопроса).
        #expect(HistoryCompactifier.classify("Что делать дальше?", role: "user") == .open)
        #expect(HistoryCompactifier.classify("вопрос по архитектуре", role: "user") == .open)
        #expect(HistoryCompactifier.classify("Уточни, пожалуйста, про БД", role: "user") == .open)

        // Готово без оговорок — done.
        #expect(HistoryCompactifier.classify("Сделано: миграция применена", role: "assistant") == .done)
        // Готово, но с оговоркой — notDone (маркер невыполнения сильнее).
        #expect(HistoryCompactifier.classify("Сделано, но ещё нужно потестить", role: "assistant") == .notDone)
        // Только невыполнено.
        #expect(HistoryCompactifier.classify("Осталось написать тесты", role: "assistant") == .notDone)

        // Ассистент с кодом — done, без кода — notDone.
        #expect(HistoryCompactifier.classify("Вот патч:\n```swift\nlet x = 1\n```", role: "assistant") == .done)
        #expect(HistoryCompactifier.classify("Посмотрю код", role: "assistant") == .notDone)
        #expect(HistoryCompactifier.classify("Подумаю и отвечу", role: "assistant") == .notDone)

        // Пользователь без маркеров — открыт.
        // Формулировка попадает под маркеры notDone — зафиксировано поведение.
        #expect(HistoryCompactifier.classify("Давай сделаем красивую иконку", role: "user") == .notDone)
    }
}
