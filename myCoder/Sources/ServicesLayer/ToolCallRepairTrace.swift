import Foundation

import MyCoderCore
import MyCoderServicesLogging

/// Ремонт вызовов инструментов виден в консоли чата (книга улучшений, п. 2.4).
///
/// Когда блок вызова не разобрался, ход зовёт внутреннюю модель
/// (`WebToolCallRepairLogic`, до 45 с) и роль «Tool calls»
/// (`toolCallRoleRepair`). Раньше эти шаги не оставляли следа и добавляли до
/// минуты к ходу «в никуда». Здесь — чистые решения и строки консоли:
/// ремонтировать ли (ответ, оборванный лимитом вывода, не ремонтируется —
/// блок заведомо неполный), чем кончился ремонт, что сказать модели после
/// таймаута, и счётчик ходов с ремонтом по модели (повод для п. 2.1).

/// Какой шаг ремонта работает.
package enum ToolCallRepairStage: Equatable {
    /// Внутренняя модель переписывает синтаксис блока (`WebToolCallRepairLogic`).
    case internalModel
    /// Роль «Tool calls» превращает объявленное действие в один вызов.
    case toolCallRole

    /// Английский ключ подписи шага (перевод — `LocalizationRuntime+Agent`).
    package var labelKey: String {
        switch self {
        case .internalModel: return "internal model"
        case .toolCallRole: return "Tool calls role"
        }
    }
}

/// Итог одного ремонта.
package enum ToolCallRepairOutcome: Equatable {
    /// Ремонт не нужен: вызовы уже разобраны, проза, роль выключена.
    case notNeeded
    /// Ответ оборван лимитом вывода: ремонт не вызывался.
    case skippedCutByOutputLimit
    /// Ремонт вернул вызовы.
    case repaired([WebToolCall])
    /// Модель ремонта ответила, но вызовов в ответе нет.
    case noCalls
    /// Модель ремонта не ответила за отведённое время.
    case timedOut
    /// Ошибка запроса ремонта (текст — для консоли и журнала маршрута).
    case failed(String)

    /// Вызовы, которые дал ремонт (пусто во всех случаях, кроме `.repaired`).
    package var calls: [WebToolCall] {
        if case .repaired(let calls) = self { return calls }
        return []
    }

    /// Короткая причина неудачи для журнала маршрута; nil — вызовы получены.
    package var failureSummary: String? {
        switch self {
        case .repaired(let calls) where !calls.isEmpty: return nil
        case .timedOut: return "repair timeout"
        case .failed(let message): return message
        case .skippedCutByOutputLimit: return "reply cut by the output limit"
        case .notNeeded, .noCalls, .repaired: return "no tool call returned"
        }
    }
}

/// Решение перед ремонтом.
package enum ToolCallRepairDecision: Equatable {
    /// Ремонтировать нечего.
    case notNeeded
    /// Ответ оборван лимитом вывода: ремонт не зовётся, ход идёт путём
    /// продолжения после обрыва.
    case skipCutByOutputLimit
    /// Звать модель ремонта.
    case attempt
}

/// Host-confirmed identifiers for diagnostics, with no endpoint, key or routing parameters.
package struct ToolCallRepairSource: Hashable, Sendable {
    package let providerID: String
    package let modelID: String

    package init(providerID: String, modelID: String) {
        self.providerID = providerID
        self.modelID = modelID
    }
}

/// Окружение одного ремонта: куда писать строки, чей ход, какие часы.
package struct ToolCallRepairContext: Sendable {
    /// Чат, в консоль которого идут строки (nil — только `log`, если задан).
    package let sessionID: String?
    /// Рабочая модель хода, чей ответ ремонтируется (для счётчика).
    package let model: String
    /// Идентификатор хода: несколько ремонтов одного хода считаются одним ходом.
    package let turnID: String
    package let source: ToolCallRepairSource?
    /// Язык строк консоли (nil — текущий язык интерфейса).
    package let language: AppLanguage?
    /// Счётчик ходов с ремонтом по модели.
    package let stats: ToolCallRepairStats
    /// Часы (подменяются в тестах).
    package let now: @Sendable () -> Date
    /// Приёмник строк консоли (консоль окружения; в тестах — свой).
    package let log: @Sendable (String) async -> Void

    package init(sessionID: String?,
                 model: String,
                 turnID: String,
                 source: ToolCallRepairSource? = nil,
                 language: AppLanguage? = nil,
                 stats: ToolCallRepairStats,
                 now: @escaping @Sendable () -> Date = { TurnTimeline.monotonicNow() },
                 log: @escaping @Sendable (String) async -> Void) {
        self.sessionID = sessionID
        self.model = model
        self.turnID = turnID
        self.source = source
        self.language = language
        self.stats = stats
        self.now = now
        self.log = log
    }

    /// - Input: origin observed on the current response only.
    /// - Output: isolated repair context for that response.
    /// - What: never reuses a previous response's attribution.
    /// - Dependencies: ToolCallRepairContext.
    func attributed(to source: ToolCallRepairSource?) -> Self {
        Self(sessionID: sessionID, model: model, turnID: turnID, source: source,
             language: language, stats: stats, now: now, log: log)
    }
}

/// Repair incidence per requested model in this environment. A turn enters
/// the denominator after obtaining its first stream, even if it later fails
/// or is stopped. Retries and repeat repairs keep the same turn identifier.
package actor ToolCallRepairStats {
    package struct Incidence: Equatable, Sendable {
        package let started: Int
        package let repaired: Int
    }

    private enum Cohort: Hashable {
        case requested(String)
        case responding(ToolCallRepairSource)
    }
    private var startedTurns: [Cohort: Set<String>] = [:]
    private var repairedTurns: [Cohort: Set<String>] = [:]

    package init() {}

    /// - Input: requested model and stable turn identifier.
    /// - Output: none.
    /// - What: registers one turn regardless of transport attempts.
    /// - Dependencies: startedTurns.
    package func recordStartedTurn(model: String, turnID: String) {
        startedTurns[.requested(model), default: []].insert(turnID)
    }

    /// - Input: verified response origin and stable turn identifier.
    /// - Output: none.
    /// - What: counts independent responding providers even when their model names match.
    /// - Dependencies: startedTurns.
    package func recordObservedResponse(from source: ToolCallRepairSource, turnID: String) {
        startedTurns[.responding(source), default: []].insert(turnID)
    }

    /// - Input: модель и идентификатор хода.
    /// - Output: сколько разных ходов этой модели уже понадобился ремонт.
    /// - What: repeated repairs count once; direct trace callers also register their turn.
    /// - Dependencies: recordStartedTurn.
    @discardableResult
    package func recordRepair(model: String, turnID: String, source: ToolCallRepairSource? = nil) -> Int {
        let requested = Cohort.requested(model)
        recordStartedTurn(model: model, turnID: turnID)
        repairedTurns[requested, default: []].insert(turnID)
        guard let source else { return repairedTurns[requested]?.count ?? 0 }
        let responding = Cohort.responding(source)
        recordObservedResponse(from: source, turnID: turnID)
        repairedTurns[responding, default: []].insert(turnID)
        return repairedTurns[responding]?.count ?? 0
    }

    /// - Input: модель.
    /// - Output: число ходов с ремонтом (0 — не было).
    /// - What: чтение счётчика без изменения.
    /// - Dependencies: repairedTurns.
    package func turnsWithRepair(model: String) -> Int { repairedTurns[.requested(model)]?.count ?? 0 }

    /// - Input: requested model.
    /// - Output: consistent numerator and denominator under actor isolation.
    /// - What: reads one snapshot without mixing models or environments.
    /// - Dependencies: startedTurns, repairedTurns.
    package func incidence(model: String, source: ToolCallRepairSource? = nil) -> Incidence {
        let cohort = source.map(Cohort.responding) ?? .requested(model)
        return Incidence(started: startedTurns[cohort]?.count ?? 0, repaired: repairedTurns[cohort]?.count ?? 0)
    }
}

/// Чистые решения и строки консоли ремонта плюс обёртка, которая их пишет.
package enum ToolCallRepairTrace {

    /// Подсказка модели после таймаута ремонта (язык протокола — английский).
    package static let timeoutHint = """
    The automatic repair of your last tool call timed out, so nothing was executed. \
    Re-emit the COMPLETE call as one valid ```tool block: {"name": "<tool>", "args": { ... }} \
    and nothing else in that block.
    """

    /// - Input: хочет ли шаг ремонтировать ответ и `finish_reason` ответа.
    /// - Output: решение — пропустить, пропустить из-за обрыва или звать модель.
    /// - What: обрыв лимитом вывода (`length`/`max_tokens`) — ремонта нет:
    ///   блок заведомо неполный, его продолжает путь обрыва по лимиту.
    /// - Dependencies: `TruncatedResponseLogic.isCutByOutputLimit`.
    package static func decision(wantsRepair: Bool, finishReason: String?) -> ToolCallRepairDecision {
        guard wantsRepair else { return .notNeeded }
        if TruncatedResponseLogic.isCutByOutputLimit(finishReason: finishReason) {
            return .skipCutByOutputLimit
        }
        return .attempt
    }

    /// - Input: ошибка запроса ремонта.
    /// - Output: true — запрос оборван по времени.
    /// - What: `URLError.timedOut` (URLSession) и его NSError-форма.
    /// - Dependencies: Foundation.
    package static func isTimeout(_ error: Error) -> Bool {
        if let urlError = error as? URLError { return urlError.code == .timedOut }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut
    }

    /// - Input: ошибка запроса ремонта.
    /// - Output: `.timedOut` для таймаута, иначе `.failed` с коротким текстом.
    /// - What: классификация для консоли и подсказки модели.
    /// - Dependencies: `isTimeout`, `ChatConsoleLog.shortError`.
    package static func outcome(for error: Error) -> ToolCallRepairOutcome {
        if isTimeout(error) { return .timedOut }
        if error is CancellationError { return .failed("cancelled") }
        return .failed(ChatConsoleLog.shortError(error))
    }

    /// - Input: был ли таймаут ремонта и подсказка о битом блоке (если есть).
    /// - Output: сообщение модели для продолжения хода; nil — подсказки нет.
    /// - What: подсказка о битом блоке важнее; без неё таймаут ремонта всё
    ///   равно не заканчивает ход молча — модель просят повторить вызов.
    /// - Dependencies: `timeoutHint`.
    package static func continuationHint(repairTimedOut: Bool, malformedFeedback: String?) -> String? {
        if let malformedFeedback { return malformedFeedback }
        return repairTimedOut ? timeoutHint : nil
    }

    /// - Input: шаг и язык. - Output: «🛠 repair started: internal model …».
    /// - What: строка консоли на старт ремонта.
    /// - Dependencies: `format`.
    package static func startLine(stage: ToolCallRepairStage, language: AppLanguage) -> String {
        format("🛠 repair started: %@ — the tool call in the reply could not be parsed",
               language, [label(stage, language)])
    }

    /// - Input: шаг и язык. - Output: строка о пропуске ремонта.
    /// - What: ремонт не зовётся, потому что ответ оборван лимитом вывода.
    /// - Dependencies: `format`.
    package static func skipLine(stage: ToolCallRepairStage, language: AppLanguage) -> String {
        format("🛠 repair skipped: %@ — the reply was cut by the output limit, the block is incomplete",
               language, [label(stage, language)])
    }

    /// - Input: шаг, итог, длительность, таймаут шага, модель, число ходов
    ///   модели с ремонтом и язык.
    /// - Output: строка консоли с итогом и длительностью ремонта.
    /// - What: для таймаута строка содержит «repair timeout N s».
    /// - Dependencies: `format`, `seconds`.
    package static func resultLine(stage: ToolCallRepairStage,
                                   outcome: ToolCallRepairOutcome,
                                   duration: TimeInterval,
                                   timeout: TimeInterval,
                                   model: String,
                                   turnsWithRepair: Int,
                                   startedTurns: Int? = nil,
                                   source: ToolCallRepairSource? = nil,
                                   language: AppLanguage) -> String {
        let name = label(stage, language)
        let spent = seconds(duration)
        let head: String
        switch outcome {
        case .repaired(let calls) where !calls.isEmpty:
            head = format("🛠 repair done: %@ → %@ call(s) in %@ s", language, [name, String(calls.count), spent])
        case .timedOut:
            head = format("🛠 %@: repair timeout %@ s (spent %@ s) — the turn continues with a hint to the model",
                          language, [name, String(Int(timeout.rounded())), spent])
                + (stage == .internalModel ? format(" · limit per internal request", language, []) : "")
        case .failed(let message):
            head = format("🛠 repair failed: %@ in %@ s: %@", language, [name, spent, message])
        case .notNeeded, .skippedCutByOutputLimit, .noCalls, .repaired:
            head = format("🛠 repair done: %@ → no calls in %@ s", language, [name, spent])
        }
        let counts = startedTurns.map { "\(turnsWithRepair)/\($0)" } ?? String(turnsWithRepair)
        if let source {
            return head + format(" · turns with repair by responding provider/model %@: %@",
                                 language, ["\(source.providerID)/\(source.modelID)", counts])
        }
        return head + format(" · turns with repair by requested model %@: %@", language, [model, counts])
    }

    /// Ремонт со строками консоли на старт, итог и длительность.
    ///
    /// - Input: шаг, хочет ли он ремонтировать, `finish_reason`, таймаут
    ///   шага (для строки), окружение и сам ремонт.
    /// - Output: итог ремонта (`.notNeeded`/`.skippedCutByOutputLimit` —
    ///   `operation` не вызывалась).
    /// - What: решение `decision`; при пропуске из-за обрыва — одна строка;
    ///   при ремонте — строка старта, затем итог с длительностью и счётчиком.
    /// - Dependencies: `decision`, `ToolCallRepairStats`, строки консоли.
    package static func run(stage: ToolCallRepairStage,
                            wantsRepair: Bool,
                            finishReason: String?,
                            timeout: TimeInterval,
                            context: ToolCallRepairContext,
                            operation: () async -> ToolCallRepairOutcome) async -> ToolCallRepairOutcome {
        let language = context.language ?? LocalizationRuntime.currentLanguage
        switch decision(wantsRepair: wantsRepair, finishReason: finishReason) {
        case .notNeeded:
            return .notNeeded
        case .skipCutByOutputLimit:
            await context.log(skipLine(stage: stage, language: language))
            return .skippedCutByOutputLimit
        case .attempt:
            await context.log(startLine(stage: stage, language: language))
            let startedAt = context.now()
            // Stop may arrive while the console is accepting the start line.
            // Leave no accounting await between the cancellation check and the attempt.
            let stoppedBeforeAttempt = Task.isCancelled
            let outcome = stoppedBeforeAttempt ? Self.outcome(for: CancellationError()) : await operation()
            let duration = max(0, context.now().timeIntervalSince(startedAt))
            if !stoppedBeforeAttempt {
                await context.stats.recordRepair(model: context.model, turnID: context.turnID, source: context.source)
            }
            let counts = await context.stats.incidence(model: context.model, source: context.source)
            await context.log(resultLine(
                stage: stage, outcome: outcome, duration: duration, timeout: timeout,
                model: context.model, turnsWithRepair: counts.repaired, startedTurns: counts.started,
                source: context.source, language: language))
            return outcome
        }
    }

    /// - Input: секунды. - Output: «12.3».
    /// - What: одна цифра после точки, как в строках «← reply».
    /// - Dependencies: Foundation.
    package static func seconds(_ value: TimeInterval) -> String {
        String(format: "%.1f", value)
    }

    /// - Input: шаг и язык. - Output: подпись шага на этом языке.
    /// - What: перевод ключа шага.
    /// - Dependencies: `LocalizationRuntime.t`.
    private static func label(_ stage: ToolCallRepairStage, _ language: AppLanguage) -> String {
        LocalizationRuntime.t(stage.labelKey, language: language)
    }

    /// - Input: английский ключ-формат, язык, аргументы.
    /// - Output: отформатированная строка на этом языке.
    /// - What: явный язык — строки не зависят от глобального языка в тестах.
    /// - Dependencies: `LocalizationRuntime.t`.
    private static func format(_ key: String, _ language: AppLanguage, _ args: [CVarArg]) -> String {
        String(format: LocalizationRuntime.t(key, language: language), arguments: args)
    }
}
