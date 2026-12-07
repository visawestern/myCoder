import Foundation

/// Автоответ оркестратора на вопросы модели и одобрения инструментов
/// (owner directive 2026-12-06): в режиме оркестратора такие вопросы
/// уходят не пользователю, а внутренней модели, которая отвечает сама,
/// анализируя вопрос и ситуацию. Исключение — критичные деструктивные
/// запросы (удаление всех данных, сброс базы миграцией и т.п.): они
/// всегда остаются пользователю.
///
/// - Input: режим хода, тексты вопросов/одобрений, контекст чата.
/// - Output: выборы оркестратора или nil (fallback — спросить пользователя).
/// - Dependencies: `InternalModelRunner` (production completer).
enum OrchestratorAutoAnswerLogic {

    /// - Input: `effectiveMode` — эффективный режим хода.
    /// - Output: true только для оркестратора.
    /// - What: без внутренней модели effectiveMode не бывает оркестратором,
    ///   поэтому гейт самодостаточен.
    /// - Dependencies: нет.
    static func shouldAutoAnswer(effectiveMode: ContextMode) -> Bool {
        effectiveMode == .orchestrator
    }

    /// Маркеры массового необратимого разрушения и опасных git-операций.
    private static let criticalMarkers = [
        "wipe", "drop table", "drop database", "truncate",
        "migrate:fresh", "migrate --force", "migrate reset", "fresh migration",
        "database reset", "reset the database", "db:wipe",
        "delete all data", "delete everything", "удалить все данные",
        "удалить все", "сброс базы", "сбросить базу", "сброс базы данных",
        "очистить базу", "миграцией под ноль", "миграцию под ноль",
        "rm -rf /", "rm -rf ~", "rm -rf $home", "format disk",
        "отформатировать диск", "снос базы", "удалить базу",
        // Git actions that can discard uncommitted work: the host requires
        // DIRECT user permission, so the orchestrator must never answer them.
        "git_checkout", "git_pull", "git checkout", "git pull",
        "git reset", "git restore", "git clean", "git rebase", "git switch",
        "force push", "push --force", "switch branch", "checkout branch",
        "переключ", "сменить ветку", "сброс изменений", "потерять изменения",
    ]

    /// - Input: `text` — произвольный текст вопроса/команды.
    /// - Output: true, если текст несёт массовое необратимое разрушение.
    /// - What: поиск маркеров по нижнему регистру; одиночное удаление
    ///   файла/записи критичным НЕ считается.
    /// - Dependencies: нет.
    static func isCriticalText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return criticalMarkers.contains { lower.contains($0) }
    }

    /// - Input: `pending` — запрос вопроса с вопросами и опциями.
    /// - Output: true, если любой вопрос/опция критичны.
    /// - What: склеивает заголовки, промпты, метки и описания опций.
    /// - Dependencies: нет.
    static func isCritical(_ pending: PendingQuestionRequest) -> Bool {
        let text = pending.questions.map { question in
            ([question.header, question.prompt]
                + question.options.flatMap { [$0.label, $0.description] })
                .joined(separator: "\n")
        }.joined(separator: "\n")
        return isCriticalText(text)
    }

    /// - Input: `approval` — запрос одобрения инструмента.
    /// - Output: true, если одобрение деструктивно или критично по тексту.
    /// - What: флаг `isDestructive` (поставлен эвристикой опасности команды)
    ///   безусловен; дополнительно — маркеры массового разрушения в
    ///   имени инструмента и сообщении.
    /// - Dependencies: нет.
    static func isCriticalApproval(_ approval: PendingToolApproval) -> Bool {
        approval.isDestructive || isCriticalText("\(approval.tool)\n\(approval.message)")
    }

    /// - Input: `response` — сырой ответ внутренней модели; `questions` — вопросы.
    /// - Output: ответы `[[String]]` по формату `submitQuestionAnswers` или nil.
    /// - What: сначала строгий JSON `{"answers": [[label,…],…]}` (число групп
    ///   обязано совпасть с числом вопросов, группы непусты), затем fallback:
    ///   первая встреченная в тексте метка опции каждого вопроса
    ///   (`allowsMultiple` — все встреченные в порядке опций).
    /// - Dependencies: нет.
    static func parseQuestionAnswers(_ response: String, questions: [PlanQuestion]) -> [[String]]? {
        if let decoded = decodeAnswersJSON(response), decoded.count == questions.count,
           decoded.allSatisfy({ !$0.isEmpty }) {
            return decoded
        }
        var fallback: [[String]] = []
        for question in questions {
            let matched = question.options.filter { option in
                !option.label.isEmpty && response.contains(option.label)
            }
            if matched.isEmpty { return nil }
            fallback.append(question.allowsMultiple
                ? matched.map(\.label)
                : [matched[0].label])
        }
        return fallback.isEmpty ? nil : fallback
    }

    /// - Input: `response` — сырой ответ модели.
    /// - Output: `{"answers": [[String]]}` из JSON или nil.
    /// - What: ищет первую `{…}` область в ответе и декодирует строго.
    /// - Dependencies: нет.
    private static func decodeAnswersJSON(_ response: String) -> [[String]]? {
        guard let start = response.firstIndex(of: "{"),
              let end = response.lastIndex(of: "}"),
              start < end,
              let data = String(response[start...end]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["answers"] as? [[Any]] else { return nil }
        return raw.map { group in group.compactMap { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } } }
    }

    /// - Input: `response` — сырой ответ модели о одобрении.
    /// - Output: true/false вердикта или nil, если вердикта нет.
    /// - What: сначала JSON `"approved": true|false`, затем строгие
    ///   маркерные слова (approved/одобряю/разрешаю vs denied/отказываю).
    /// - Dependencies: нет.
    static func parseApprovalVerdict(_ response: String) -> Bool? {
        if let start = response.firstIndex(of: "{"),
           let end = response.lastIndex(of: "}"),
           start < end,
           let data = String(response[start...end]).data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let approved = object["approved"] as? Bool {
            return approved
        }
        let lower = response.lowercased()
        let denyWords = [
            "not approved", "don't approve", "do not approve", "disallow", "deny",
            "отказываю", "не одобряю", "не разрешаю", "запрещаю", "denied", "reject",
        ]
        // Проверка отрицаний идёт первой: «not approved» содержит «approved».
        if denyWords.contains(where: { lower.contains($0) }) { return false }
        let allowWords = ["одобряю", "разрешаю", "approved", "allow"]
        if allowWords.contains(where: { lower.contains($0) }) { return true }
        return nil
    }

    /// Системный промпт оркестратора для вопросов выбора.
    ///
    /// - Input: нет.
    /// - Output: системная инструкция.
    /// - What: оркестратор отвечает ЗА пользователя, выбирая лучшее для
    ///   задачи; критичные разрушения не выбирает (их сюда не приносят).
    /// - Dependencies: нет.
    static var questionSystemPrompt: String {
        """
        You are the ORCHESTRATOR of this coding session: the user delegated \
        choices to you. The main model asked the user a question — answer it \
        yourself, analyzing the question and the situation, choosing what \
        best serves the user's goal. Never choose destructive or irreversible \
        options. Reply ONLY with JSON: {"answers": [["<option label>"], ...]} \
        — one array per question, option labels exactly as given (or your own \
        short custom answer text when none fits).
        """
    }

    /// Системный промпт оркестратора для одобрений инструментов.
    ///
    /// - Input: нет.
    /// - Output: системная инструкция.
    /// - What: вердикт только JSON; сомнение трактуется как отказ.
    /// - Dependencies: нет.
    static var approvalSystemPrompt: String {
        """
        You are the ORCHESTRATOR of this coding session: the user delegated \
        tool approvals to you. Decide whether this tool call may run, \
        analyzing the tool, its arguments/message and the situation. \
        Reply ONLY with JSON: {"approved": true} or {"approved": false}. \
        When in doubt, deny.
        """
    }

    /// Пользовательская часть вопроса оркестратору.
    ///
    /// - Input: `pending` — запрос вопроса; `contextSummary` — последние
    ///   сообщения чата (уже обрезаны вызывающим).
    /// - Output: текст для внутренней модели.
    /// - What: перечисляет вопросы с опциями по порядку.
    /// - Dependencies: нет.
    static func questionUserContent(_ pending: PendingQuestionRequest, contextSummary: String) -> String {
        var lines = ["Context (recent chat):", contextSummary.isEmpty ? "(none)" : contextSummary, "", "Questions from the model:"]
        for (index, question) in pending.questions.enumerated() {
            lines.append("\(index + 1). \(question.prompt)")
            for option in question.options {
                lines.append("   - \(option.label)\(option.description.isEmpty ? "" : " — \(option.description)")")
            }
            if question.allowsMultiple { lines.append("   (multiple choices allowed)") }
        }
        return lines.joined(separator: "\n")
    }

    /// Пользовательская часть одобрения оркестратору.
    ///
    /// - Input: `approval` — запрос; `contextSummary` — контекст чата.
    /// - Output: текст для внутренней модели.
    /// - What: инструмент, сообщение и доступ к папке как есть.
    /// - Dependencies: нет.
    static func approvalUserContent(_ approval: PendingToolApproval, contextSummary: String) -> String {
        """
        Context (recent chat):
        \(contextSummary.isEmpty ? "(none)" : contextSummary)

        Tool awaiting approval:
        Tool: \(approval.tool)
        Message: \(approval.message)
        Access grant: \(approval.accessGrant ?? "(none)")
        """
    }
}

/// Состояние автоответов на вопросы в этом запуске (память процесса):
/// какие запросы уже в полёте к внутренней модели и какие оркестратор
/// не смог ответить (тогда карточка показывается пользователю).
@MainActor
final class OrchestratorQuestionTracker {
    static let shared = OrchestratorQuestionTracker()

    private(set) var inFlightIDs: Set<String> = []
    private(set) var failedIDs: Set<String> = []

    /// - Input: `requestID` — id запроса вопроса.
    /// - Output: true, если запрос уже обрабатывается.
    /// - What: читает множество in-flight.
    /// - Dependencies: нет.
    func isInFlight(_ requestID: String) -> Bool { inFlightIDs.contains(requestID) }

    /// - Input: `requestID` — id запроса вопроса.
    /// - Output: нет.
    /// - What: помечает запрос как обрабатываемый оркестратором.
    /// - Dependencies: нет.
    func markInFlight(_ requestID: String) { inFlightIDs.insert(requestID) }

    /// - Input: `requestID` — id запроса вопроса.
    /// - Output: нет.
    /// - What: снимает in-flight (ответ отправлен или провал).
    /// - Dependencies: нет.
    func clearInFlight(_ requestID: String) { inFlightIDs.remove(requestID) }

    /// - Input: `requestID` — id запроса вопроса.
    /// - Output: true, если оркестратор уже не смог ответить (нужна карточка).
    /// - What: читает множество провалов.
    /// - Dependencies: нет.
    func isFailed(_ requestID: String) -> Bool { failedIDs.contains(requestID) }

    /// - Input: `requestID` — id запроса вопроса.
    /// - Output: нет.
    /// - What: помечает провал — карточка вопроса показывается пользователю.
    /// - Dependencies: нет.
    func markFailed(_ requestID: String) {
        failedIDs.insert(requestID)
        inFlightIDs.remove(requestID)
    }
}

/// Сервис автоответов оркестратора поверх внутренней модели.
///
/// - Input: completer (system,user) → текст ответа модели.
/// - Output: ответы/вердикты или nil (fallback — спросить пользователя).
/// - What: собирает промпты из `OrchestratorAutoAnswerLogic`, зовёт
///   модель один раз на вопрос/одобрение, строго разбирает ответ.
/// - Dependencies: `InternalModelRunner` (production completer).
struct OrchestratorAutoAnswerService {
    typealias Completer = (_ system: String, _ user: String) async throws -> String

    let complete: Completer

    init(complete: @escaping Completer) {
        self.complete = complete
    }

    /// Production-инициализатор через внутреннюю модель.
    init() {
        self.complete = { system, user in
            try await InternalModelRunner.complete(messages: [
                DirectChatMessage(role: "system", content: system),
                DirectChatMessage(role: "user", content: user)
            ])
        }
    }

    /// - Input: `pending` — вопрос модели; `contextSummary` — контекст чата.
    /// - Output: `[[String]]` ответов по вопросам или nil при отказе модели.
    /// - What: один вызов модели + строгий разбор ответа.
    /// - Dependencies: `OrchestratorAutoAnswerLogic`.
    func answerQuestions(_ pending: PendingQuestionRequest, contextSummary: String) async -> [[String]]? {
        do {
            let response = try await complete(
                OrchestratorAutoAnswerLogic.questionSystemPrompt,
                OrchestratorAutoAnswerLogic.questionUserContent(pending, contextSummary: contextSummary))
            return OrchestratorAutoAnswerLogic.parseQuestionAnswers(
                response, questions: pending.questions)
        } catch {
            return nil
        }
    }

    /// - Input: `approval` — запрос одобрения; `contextSummary` — контекст.
    /// - Output: вердикт или nil (fallback пользователю).
    /// - What: один вызов модели + разбор вердикта.
    /// - Dependencies: `OrchestratorAutoAnswerLogic`.
    func decideApproval(_ approval: PendingToolApproval, contextSummary: String) async -> Bool? {
        do {
            let response = try await complete(
                OrchestratorAutoAnswerLogic.approvalSystemPrompt,
                OrchestratorAutoAnswerLogic.approvalUserContent(approval, contextSummary: contextSummary))
            return OrchestratorAutoAnswerLogic.parseApprovalVerdict(response)
        } catch {
            return nil
        }
    }
}
