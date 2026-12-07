import Foundation
import Testing
@testable import myCoder

/// Оркестратор отвечает на вопросы модели и запуски инструментов сам
/// (owner directive 2026-12-06), кроме критичных деструктивных запросов.
@MainActor
@Suite("Orchestrator auto-answer — вопросы и одобрения")
struct OrchestratorAutoAnswerTests {

    private func question(_ prompt: String, options: [String] = ["A", "B"]) -> PlanQuestion {
        PlanQuestion(
            id: "q1", header: "H", prompt: prompt,
            options: options.enumerated().map {
                PlanQuestionOption(id: "o\($0.offset)", label: $0.element, description: "")
            },
            allowsMultiple: false
        )
    }

    private func pending(_ questions: [PlanQuestion]) -> PendingQuestionRequest {
        PendingQuestionRequest(requestID: "r1", sessionID: "s1", questions: questions)
    }

    // MARK: - Гейт режима

    @Test("Автоответ только в оркестраторе")
    func autoAnswerOnlyInOrchestrator() {
        #expect(OrchestratorAutoAnswerLogic.shouldAutoAnswer(effectiveMode: .orchestrator))
        #expect(!OrchestratorAutoAnswerLogic.shouldAutoAnswer(effectiveMode: .pointContext))
        #expect(!OrchestratorAutoAnswerLogic.shouldAutoAnswer(effectiveMode: .normal))
    }

    // MARK: - Критичность

    @Test("Обычный вопрос выбора результата — не критичный")
    func ordinaryQuestionNotCritical() {
        let request = pending([question("Какой результат отдавать первым?")])
        #expect(!OrchestratorAutoAnswerLogic.isCritical(request))
    }

    @Test("Сброс базы/миграция в ноль — критично, вопрос остаётся пользователю")
    func databaseResetIsCritical() {
        #expect(OrchestratorAutoAnswerLogic.isCritical(pending([
            question("Сбросить базу данных новой миграцией под ноль?")
        ])))
        #expect(OrchestratorAutoAnswerLogic.isCritical(pending([
            question("Wipe the database and run a fresh migration?")
        ])))
    }

    @Test("Удаление всех данных — критично; один файл — нет")
    func deleteAllIsCritical() {
        #expect(OrchestratorAutoAnswerLogic.isCritical(pending([
            question("Удалить все данные проекта?")
        ])))
        #expect(!OrchestratorAutoAnswerLogic.isCritical(pending([
            question("Удалить файл draft.txt?")
        ])))
    }

    @Test("Destructive-одобрение всегда критично; обычное — нет")
    func destructiveApprovalCritical() {
        let destructive = PendingToolApproval(
            id: "a1", callID: "c1", tool: "run_command",
            message: "rm -rf build", isDestructive: true)
        let ordinary = PendingToolApproval(
            id: "a2", callID: "c2", tool: "read_file",
            message: "Read file", isDestructive: false)
        #expect(OrchestratorAutoAnswerLogic.isCriticalApproval(destructive))
        #expect(!OrchestratorAutoAnswerLogic.isCriticalApproval(ordinary))
    }

    // MARK: - Разбор ответов модели

    @Test("parseQuestionAnswers: JSON с метками опций")
    func parseAnswersJSON() {
        let questions = [question("Первый?"), question("Второй?", options: ["X", "Y"])]
        let parsed = OrchestratorAutoAnswerLogic.parseQuestionAnswers(
            "{\"answers\": [[\"B\"], [\"X\"]]}", questions: questions)
        #expect(parsed == [["B"], ["X"]])
    }

    @Test("parseQuestionAnswers: мусор → nil (fallback пользователю)")
    func parseAnswersGarbageNil() {
        let parsed = OrchestratorAutoAnswerLogic.parseQuestionAnswers(
            "не знаю", questions: [question("Первый?")])
        #expect(parsed == nil)
    }

    @Test("parseApprovalVerdict: JSON true/false, мусор → nil")
    func parseApprovalVerdict() {
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("{\"approved\": true}") == true)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("{\"approved\": false}") == false)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("{\"approved\":false}") == false)
        // Пробел перед двоеточием — всё ещё валидный JSON.
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("{\"approved\" : false}") == false)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("может быть") == nil)
    }

    @Test("parseApprovalVerdict: отрицание в тексте не превращается в разрешение")
    func negativeWordingDenies() {
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("not approved") == false)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("I do not approve this call.") == false)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("Не разрешаю запуск.") == false)
    }

    // MARK: - Сервис с фейковой моделью

    @Test("Сервис: вопрос → ответы оркестратора; ошибка модели → nil")
    func serviceAnswersQuestions() async {
        let request = pending([question("Какой результат отдавать первым?")])
        let service = OrchestratorAutoAnswerService { _, _ in
            "{\"answers\": [[\"A\"]]}"
        }
        let answers = await service.answerQuestions(request, contextSummary: "Чат про CVE.")
        #expect(answers == [["A"]])

        let failing = OrchestratorAutoAnswerService { _, _ in
            throw NSError(domain: "test", code: 1)
        }
        let failed = await failing.answerQuestions(request, contextSummary: "")
        #expect(failed == nil)
    }

    @Test("Сервис: одобрение инструмента по вердикту модели")
    func serviceDecidesApproval() async {
        let approval = PendingToolApproval(
            id: "a1", callID: "c1", tool: "read_file",
            message: "Read auditdeck/src/web.rs", isDestructive: false)
        let allow = OrchestratorAutoAnswerService { _, _ in "{\"approved\": true}" }
        #expect(await allow.decideApproval(approval, contextSummary: "") == true)
        let deny = OrchestratorAutoAnswerService { _, _ in "{\"approved\": false}" }
        #expect(await deny.decideApproval(approval, contextSummary: "") == false)
    }
}
