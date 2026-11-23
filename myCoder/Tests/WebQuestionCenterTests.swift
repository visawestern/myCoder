import Foundation
import Testing
@testable import myCoder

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

        let waiting = Task.detached {
            await center.awaitAnswer(timeoutSeconds: 30)
        }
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
            await center.awaitAnswer(timeoutSeconds: 30)
        }
        center.resolve(requestID: "q-1", answers: [["Риф"]])
        #expect(await waiting.value == [["Риф"]])
    }

    @Test("Ожидание без ответа возвращает nil (тайм-аут)")
    func timeoutReturnsNil() async {
        let center = WebQuestionCenter()
        center.register(makeRequest())
        let result = await center.awaitAnswer(timeoutSeconds: 0)
        #expect(result == nil)
        #expect(center.current?.requestID == "q-1")
    }
}
