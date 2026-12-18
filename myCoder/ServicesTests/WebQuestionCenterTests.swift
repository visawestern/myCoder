import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// TDD для центра интерактивных вопросов: драйвер ждёт ответ пользователя,
/// resolve отпускает ожидание, устаревшие id не срабатывают. Каждый тест
/// использует собственный инстанс (не синглтон), чтобы параллельный запуск
/// не перезаписывал состояние соседних тестов.
@MainActor
@Suite("WebQuestionCenter — interactive question mailbox")
struct WebQuestionCenterTests {

    private func makeRequest(id: String = "q-1") -> PendingQuestionRequest {
        PendingQuestionRequest(
            requestID: id,
            sessionID: "s-1",
            questions: [
                PlanQuestion(
                    id: "q", header: "Стиль", prompt: "Какой стиль?",
                    options: [PlanQuestionOption(id: "a", label: "Амазонка", description: "")],
                    allowsMultiple: false
                )
            ]
        )
    }

    @Test("register + resolve отпускает ожидание драйвера")
    func resolveReleasesWaitingDriver() async {
        let center = WebQuestionCenter()
        center.register(makeRequest())
        #expect(center.current?.requestID == "q-1")

        // Бюджет с запасом: под полной параллельной нагрузкой MainActor-очередь
        // задерживает и тест, и waiter на минуты — 30 с таймаута срабатывал
        // до resolve (флак полного прогона 2026-12-06 на 142 с).
        let waiting = Task { @MainActor in
            await center.awaitAnswer(requestID: "q-1", timeoutSeconds: 600)
        }
        await Task.yield()
        center.resolve(requestID: "q-1", answers: [["Амазонка"]])

        #expect(await waiting.value == [["Амазонка"]])
        #expect(center.answer(for: "q-1") == [["Амазонка"]])
    }

    @Test("Устаревший requestID не отпускает текущий вопрос")
    func staleResolutionIgnored() async {
        let center = WebQuestionCenter()
        center.register(makeRequest())
        center.resolve(requestID: "old", answers: [["x"]])

        #expect(center.current?.requestID == "q-1")
        #expect(center.answer(for: "q-1") == nil)

        let waiting = Task.detached {
            await center.awaitAnswer(requestID: "q-1", timeoutSeconds: 600)
        }
        center.resolve(requestID: "q-1", answers: [["Риф"]])
        #expect(await waiting.value == [["Риф"]])
    }

    @Test("Ожидание без ответа возвращает nil (тайм-аут)")
    func timeoutReturnsNil() async {
        let center = WebQuestionCenter()
        center.register(makeRequest())
        let result = await center.awaitAnswer(requestID: "q-1", timeoutSeconds: 0)
        #expect(result == nil)
        #expect(center.current?.requestID == "q-1")
    }

    @Test("Ответ, данный до ожидания, возвращается без блокировки")
    func resolveBeforeAwaitReturnsStoredAnswer() async {
        let center = WebQuestionCenter()
        center.register(makeRequest())
        center.resolve(requestID: "q-1", answers: [["Готово"]])

        let result = await center.awaitAnswer(requestID: "q-1", timeoutSeconds: 30)

        #expect(result == [["Готово"]])
    }

    @Test("Новый вопрос завершает старое ожидание и не смешивает ответы")
    func answerIsScopedToRequestID() async {
        let center = WebQuestionCenter()
        center.register(makeRequest(id: "q-1"))
        let oldWait = Task {
            await center.awaitAnswer(requestID: "q-1", timeoutSeconds: 30)
        }
        await Task.yield()

        center.register(makeRequest(id: "q-2"))
        #expect(await oldWait.value == nil)

        let newWait = Task {
            await center.awaitAnswer(requestID: "q-2", timeoutSeconds: 30)
        }
        await Task.yield()
        center.resolve(requestID: "q-2", answers: [["Новый"]])
        #expect(await newWait.value == [["Новый"]])
    }

    @Test("Отмена ожидания завершается без семафора и тайм-аута")
    func cancellationReleasesAwaiter() async {
        let center = WebQuestionCenter()
        center.register(makeRequest())
        let waiting = Task {
            await center.awaitAnswer(requestID: "q-1", timeoutSeconds: 3_600)
        }
        await Task.yield()

        waiting.cancel()

        #expect(await waiting.value == nil)
        center.resolve(requestID: "q-1", answers: [["После отмены"]])
        #expect(center.answer(for: "q-1") == [["После отмены"]])
    }

    @Test("Реальный тайм-аут: ожидание отпускается задачей-таймером")
    func realTimeoutReleasesAwaiter() async {
        let center = WebQuestionCenter()
        center.register(makeRequest())
        let started = Date()
        let result = await center.awaitAnswer(requestID: "q-1", timeoutSeconds: 1)
        #expect(result == nil)
        #expect(Date().timeIntervalSince(started) >= 1)
        // Таймаут не отвечает за пользователя: вопрос остаётся активным.
        #expect(center.current?.requestID == "q-1")
    }

    @Test("resetForTesting отпускает ожидание с nil")
    func resetReleasesAwaiter() async {
        let center = WebQuestionCenter()
        center.register(makeRequest())
        let waiting = Task {
            await center.awaitAnswer(requestID: "q-1", timeoutSeconds: 3_600)
        }
        await Task.yield()
        center.resetForTesting()
        #expect(await waiting.value == nil)
        #expect(center.current == nil)
    }
}
