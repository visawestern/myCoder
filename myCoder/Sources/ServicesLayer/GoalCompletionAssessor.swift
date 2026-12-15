import Foundation

import MyCoderCore
import MyCoderStorage
/// Asks the internal model, acting as devil's advocate, to score every plan
/// item of a finished goal. The host owns the facts (plan, tool evidence);
/// the model only judges. An unparsable answer yields nil — never an
/// invented score and never a fake acceptance.
package struct GoalCompletionAssessor {
    package typealias Completer = (_ system: String, _ user: String) async throws -> String

    package let complete: Completer

    /// - Input: completer (system, user) → model text.
    /// - Output: none.
    /// - What: stores the injected completer (tests script it).
    /// - Dependencies: none.
    package init(complete: @escaping Completer) {
        self.complete = complete
    }

    /// Production assessor over the internal model.
    /// - Input: none.
    /// - Output: production assessor.
    /// - What: wires `InternalModelRunner.complete`.
    /// - Dependencies: `InternalModelRunner`.
    package init() {
        self.complete = { system, user in
            try await InternalModelRunner.complete(messages: [
                DirectChatMessage(role: "system", content: system),
                DirectChatMessage(role: "user", content: user),
            ])
        }
    }

    /// - Input: goal, last assistant answer, host tool evidence, UI language.
    /// - Output: parsed report or nil (model failed or answered garbage).
    /// - What: one model call with the devil's-advocate prompt, then the
    ///   tolerant parse from `GoalCompletionReportLogic`.
    /// - Dependencies: `GoalCompletionReportLogic`, `GoalVerificationPromptBuilder`.
    package func assess(goal: UserGoal,
                lastAssistantText: String,
                toolEvidence: String,
                language: AppLanguage) async -> GoalCompletionReport? {
        let messages = Self.promptMessages(
            goal: goal,
            lastAssistantText: lastAssistantText,
            toolEvidence: toolEvidence,
            language: language
        )
        guard messages.count == 2,
              let system = messages.first?.content,
              let user = messages.last?.content else { return nil }
        // Директива владельца 2026-12-11: ошибка/пустой ответ локальной
        // модели — до 10 повторов; nil только после исчерпания попыток.
        guard let raw = await InternalModelRunner.retrying(
            operation: { try await complete(system, user) },
            accept: { GoalCompletionReportLogic.parse($0) != nil }) else { return nil }
        return GoalCompletionReportLogic.parse(raw)
    }

    /// - Input: goal, last answer, tool evidence, language.
    /// - Output: [system, user] messages for the completion assessment.
    /// - What: strict devil's-advocate instruction demanding per-item scored
    ///   JSON; the user part reuses the verification builder plus host facts.
    /// - Dependencies: `GoalVerificationPromptBuilder`.
    package static func promptMessages(goal: UserGoal,
                               lastAssistantText: String,
                               toolEvidence: String,
                               language: AppLanguage) -> [DirectChatMessage] {
        let system: String
        if language == .russian {
            system = """
            Ты — строгий адвокат дьявола приложения myCoder. Оркестратор считает работу по цели оконченной. \
            Оцени КАЖДЫЙ пункт плана отдельно по фактам: последний ответ модели и раздел исполненных \
            инструментов (факт хоста). quality > 95 — только если пункт реально сделан и работает; \
            обещания («сделаю», «стоит добавить») — не выполнение, ставь низкий quality. \
            Отвечай ТОЛЬКО JSON: {"items":[{"title":"<точный заголовок пункта>","done":true,"quality":96,"defects":["что не так"]}]}
            """
        } else {
            system = """
            You are the strict devil's advocate of myCoder. The orchestrator believes the goal work is finished. \
            Score EVERY plan item separately on the facts: the model's last answer and the executed-tools \
            section (host fact). quality > 95 only when the item is really done and works; \
            promises ("I will", "should add") are NOT completion — score them low. \
            Reply with JSON ONLY: {"items":[{"title":"<exact item title>","done":true,"quality":96,"defects":["what is wrong"]}]}
            """
        }
        var user = GoalVerificationPromptBuilder.verificationUser(
            goal: goal,
            lastAssistantText: boundedAssessmentText(lastAssistantText),
            language: language)
        if !toolEvidence.isEmpty {
            user += "\n\nИСПОЛНЕННЫЕ ИНСТРУМЕНТЫ (факт хоста):\n\(toolEvidence)\n"
        }
        user += language == .russian
            ? "\nОцени каждый пункт плана. Только JSON."
            : "\nScore every plan item. JSON only."
        return [
            DirectChatMessage(role: "system", content: system),
            DirectChatMessage(role: "user", content: user),
        ]
    }

    /// Граница входа в оценку (F-GO-5): гигантский последний ответ не должен
    /// переполнять контекст внутренней модели (ошибка → nil → пауза цели).
    /// Сохраняем начало и конец — финальные утверждения обычно в хвосте.
    /// - Input: текст последнего ответа модели.
    /// - Output: текст не длиннее лимита (голова+хвост с маркером обрезки).
    /// - What: ограничивает вход оценки бюджетом контекста.
    /// - Dependencies: none.
    private static func boundedAssessmentText(_ text: String) -> String {
        let limit = 12_000
        guard text.count > limit else { return text }
        let head = String(text.prefix(8_000))
        let tail = String(text.suffix(4_000))
        return head + "\n…[ответ обрезан для оценки: \(text.count) символов]…\n" + tail
    }
}
