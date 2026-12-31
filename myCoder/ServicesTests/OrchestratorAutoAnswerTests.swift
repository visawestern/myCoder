import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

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

    @Test("Композиция stems: любая формулировка с глаголом и целью данных")
    func stemCompositionCritical() {
        // Порядок слов не важен.
        #expect(OrchestratorAutoAnswerLogic.isCriticalText("Базу сбрось!"))
        #expect(OrchestratorAutoAnswerLogic.isCriticalText("drop the users table"))
        // Тот же корень без цели данных не критичен.
        #expect(!OrchestratorAutoAnswerLogic.isCriticalText("read the database schema"))
        #expect(!OrchestratorAutoAnswerLogic.isCriticalText("Удалить файл draft.txt?"))
        // Миграция «под ноль» без слова «база» закрыта точным маркером.
        #expect(OrchestratorAutoAnswerLogic.isCriticalText("миграцию под ноль"))
        // Опасные git-операции остаются критичными.
        #expect(OrchestratorAutoAnswerLogic.isCriticalText("git reset --hard"))
        #expect(OrchestratorAutoAnswerLogic.isCriticalText("push --force"))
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

    @Test("Запись файла со словами overwrite/data в содержимом — не критична")
    func fileWriteNotCritical() {
        // Реальный формат сообщения одобрения write_file: Action содержит
        // overwrite, параметры — превью содержимого с delete/data/format.
        // По stems это ложно считалось критичным (регрессия 2026-12-10).
        let approval = PendingToolApproval(
            id: "a3", callID: "c3", tool: "write_file",
            message: """
            Tool: write_file
            Action: Create or overwrite a file.
            Location: index.html
            Project: /tmp/aqua
            Parameters:
              - content = "db.data.deleteAll(); format(table)" (9000 chars)
            Effect: Creates or replaces index.html with 9000 characters of content.
            """,
            isDestructive: false)
        #expect(!OrchestratorAutoAnswerLogic.isCriticalApproval(approval))
    }

    @Test("noteInsertionIndex: сразу после ask_user, последняя позиция")
    func noteIndex() {
        let parts: [MessagePartContent] = [
            .text("a"),
            .toolCall(name: "ask_user", args: "{}", result: nil, callID: "1"),
            .text("b"),
        ]
        #expect(OrchestratorAutoAnswerLogic.noteInsertionIndex(in: parts) == 2)
        #expect(OrchestratorAutoAnswerLogic.noteInsertionIndex(in: [.text("x")]) == nil)
        let two: [MessagePartContent] = [
            .toolCall(name: "ask_user", args: "{}", result: nil, callID: "1"),
            .toolCall(name: "ask_user", args: "{}", result: nil, callID: "2"),
        ]
        #expect(OrchestratorAutoAnswerLogic.noteInsertionIndex(in: two) == 2)
    }

    @Test("git_checkout критичен через флаг анализатора команды, а не по тексту")
    func gitCheckoutCritical() {
        // Настоящее одобрение git_checkout получает isDestructive=true от
        // WebToolApprovalDetails (GitToolPolicy.riskReason по самой команде).
        let approval = PendingToolApproval(
            id: "a4", callID: "c4", tool: "git_checkout",
            message: """
            Tool: git_checkout
            Action: Switch the project to another git branch.
            Location: /tmp/p
            Project: /tmp/p
            """,
            isDestructive: true)
        #expect(OrchestratorAutoAnswerLogic.isCriticalApproval(approval))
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

    @Test("parseApprovalVerdict: строковый/нулевой JSON-вердикт не превращается в разрешение (F-GO-1)")
    func parseApprovalVerdictStringyJSON() {
        // Модель пишет JSON-строку вместо bool: отказ не должен одобряться.
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("{\"approved\": \"false\"}") == false)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("{\"approved\": \"true\"}") == true)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("{\"approved\": null}") == nil)
        // Два объекта подряд: любой отказ побеждает (fail-closed).
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict(
            "{\"approved\": true}{\"approved\": false}") == false)
    }

    @Test("parseApprovalVerdict: отрицание в тексте не превращается в разрешение")
    func negativeWordingDenies() {
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("not approved") == false)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("I do not approve this call.") == false)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("Не разрешаю запуск.") == false)
        // F-GSM-1: «not allowed»/«unapproved» содержат allow-подстроку.
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("not allowed") == false)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("This call is unapproved.") == false)
        #expect(OrchestratorAutoAnswerLogic.parseApprovalVerdict("I cannot allow this.") == false)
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

    @Test("Delegated dispatch accepts exactly one JSON boolean, never quoted or numeric permission")
    func exactDelegatedApproval() async {
        let approval = PendingToolApproval(callID: "strict", tool: "run_command", message: "fixture")
        for text in ["{\"approved\":1}", "{\"approved\":\"true\"}", "approved",
                     "example: {\"approved\":true}", "{\"approved\":false,\"approved\":true}",
                     "{\"approved\":true,\"extra\":false}", "{\"approved\":true}{\"approved\":false}"] {
            #expect(OrchestratorAutoAnswerLogic.parseExactApprovalVerdict(text) == nil)
            let service = OrchestratorAutoAnswerService { _, _ in text }
            #expect(await service.decideApproval(approval, contextSummary: "fixture") == nil)
        }
        #expect(OrchestratorAutoAnswerLogic.parseExactApprovalVerdict(" { \"approved\" : true } ") == true)
        #expect(OrchestratorAutoAnswerLogic.parseExactApprovalVerdict("{\"approved\":false}") == false)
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
