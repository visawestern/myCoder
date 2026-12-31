import Foundation

import MyCoderCore

/// New host messages before a model iteration. Provenance is specified by the
/// host, not inferred from content such as markup in a user message.
package struct TurnIterationInput: Sendable {
    package let messages: [DirectChatMessage]
    package let firstExternalSource: String?

    package init(messages: [DirectChatMessage] = [], firstExternalSource: String? = nil) {
        self.messages = messages
        self.firstExternalSource = firstExternalSource
    }
}

/// Событие одного хода для подписчика (UI, API-сервер, CLI) — книга, п. 3.1.
package enum TurnEvent: Equatable, Sendable {
    case requestStarted
    case retryWaiting(attempt: Int?, until: Date)
    /// Накопленный видимый текст итерации.
    case text(String)
    /// Временное представление аргументов. Событие не запускает инструмент.
    case toolProgress([StreamingToolCard])
    /// Порция reasoning.
    case reasoning(String)
    /// Вызов одобрен и принят в обработку хостом: карточка появляется до
    /// результата. Это не квитанция физического I/O (кэш/отказ могут не запускать инструмент).
    case toolStarted(tool: String, arguments: [String: String], callID: String)
    /// Результат вызова (или отказ пользователя). Имя инструмента нужно
    /// подписчику (UI) для синхронизации панелей, консоли и статуса.
    case toolFinished(tool: String, callID: String, result: String)
    /// Учёт токенов от провайдера.
    case usage(UsageCapture)
    /// Ход впервые прочитал внешний источник (книга, п. 8.2): дальше
    /// мутирующие вызовы — только с одобрения пользователя.
    case externalSourceRead(source: String)
    /// Служебная строка транспорта (повтор, смена модели, обрыв).
    case notice(String)
    /// Строка только в консоль (диагностика стрима).
    case console(String)
    /// Сырые ответы провайдера (кнопка «Сырой ответ»).
    case rawEvents([String])
    /// Ответ много раз оборван лимитом вывода: пора показать карточку
    /// «поднять лимит?» (книга, п. 1.1).
    case outputLimitWarning
    /// Ход закончен. `nil` — модель не назвала причину.
    case finished(finishReason: String?)
}

/// Решение по вызову инструмента: разрешить или отказать с причиной,
/// которую увидит модель (книга, п. 3.1).
package enum TurnApprovalVerdict: Equatable, Sendable {
    case allow
    case deny(reason: String)
}

/// Одобрение вызовов инструментов (книга, п. 3.1): UI-реализация (карточка в
/// чате) или авто-одобрение в тестах/API.
package protocol TurnApprovalGate: Sendable {
    /// - Input: имя инструмента и нормализованные аргументы.
    /// - Output: разрешение или отказ с причиной для модели.
    /// - What: единственная точка решения об одобрении.
    /// - Dependencies: нет.
    func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict

    /// - Input: the actual tool call, optionally carrying native MCP data.
    /// - Output: the approval verdict for this call.
    /// - What: retains the original arguments for gates that bind the verdict to execution.
    /// - Dependencies: WebToolCall.
    func approve(_ call: WebToolCall) async -> TurnApprovalVerdict

    /// - Input: the actual call and the first external source in the turn.
    /// - Output: the approval verdict for this call.
    /// - What: retains the original arguments without relaxing the post-read gate.
    /// - Dependencies: WebToolCall.
    func approveAfterExternalRead(_ call: WebToolCall, source: String) async -> TurnApprovalVerdict

    /// - Input: the original external-read gate and a same-batch external neighbor.
    /// - Output: the equally protective approval verdict.
    /// - What: supports scoped review without relaxing a new unknown external source.
    /// - Dependencies: WebToolCall.
    func approveAfterExternalRead(_ call: WebToolCall, source: String,
                                  pendingExternalReadInBatch: Bool) async -> TurnApprovalVerdict

    /// - Input: имя мутирующего инструмента, аргументы и первый внешний
    ///   источник, прочитанный ходом (книга, п. 8.2).
    /// - Output: разрешение или отказ с причиной.
    /// - What: одобрение после внешнего чтения; авто-одобрение политикой
    ///   (роль, подагент) здесь не действует.
    /// - Dependencies: нет.
    func approveAfterExternalRead(tool: String, arguments: [String: String], source: String) async -> TurnApprovalVerdict
}

extension TurnApprovalGate {
    /// - Input: the actual call.
    /// - Output: the existing gate verdict for the displayed arguments.
    /// - What: adapts callers that only need the approval's string projection.
    /// - Dependencies: approve(tool:arguments:).
    package func approve(_ call: WebToolCall) async -> TurnApprovalVerdict {
        await approve(tool: call.name, arguments: call.arguments)
    }

    /// - Input: the actual call and first external source.
    /// - Output: the existing post-read gate verdict.
    /// - What: adapts callers that only need the approval's string projection.
    /// - Dependencies: approveAfterExternalRead(tool:arguments:source:).
    package func approveAfterExternalRead(_ call: WebToolCall, source: String) async -> TurnApprovalVerdict {
        await approveAfterExternalRead(tool: call.name, arguments: call.arguments, source: source)
    }

    /// - Input: an external-read gate and the optional same-batch provenance bit.
    /// - Output: the existing gate verdict for adapters without scoped review.
    /// - What: default forwarding never gives a new permission.
    /// - Dependencies: approveAfterExternalRead(_:source:).
    package func approveAfterExternalRead(_ call: WebToolCall, source: String,
                                          pendingExternalReadInBatch: Bool) async -> TurnApprovalVerdict {
        await approveAfterExternalRead(call, source: source)
    }

    /// - Input: инструмент, аргументы, внешний источник.
    /// - Output: отказ.
    /// - What: шлюз без пользователя (авто-одобрение) мутацию после
    ///   внешнего чтения не пропускает — спросить некого (книга, п. 8.2).
    /// - Dependencies: нет.
    package func approveAfterExternalRead(tool: String, arguments: [String: String], source: String) async -> TurnApprovalVerdict {
        .deny(reason: "user approval required: \(tool) was not executed — this turn read an external source (\(source)), so changes need the user's explicit approval. Report the intended change instead.")
    }
}

/// Исполнение инструментов (книга, п. 3.1): настоящий
/// `ProjectWebToolExecutor` или фейк в тестах.
package struct TurnToolExecution: Equatable, Sendable {
    package enum Disposition: Sendable, Equatable {
        case observed, repeatBlocked, cachedReplay, denied, cancelled
    }
    package let text: String
    package let repeatBlocked: Bool
    package let disposition: Disposition
    /// Host-only observation from this actual dispatch; nil for a replay/refusal.
    package let physicalReadObservation: OrdinaryPhysicalLocalReadObservation?
    /// Independent actual local I/O failure; never a replay or approval refusal.
    package let physicalReadFailureObservation: OrdinaryPhysicalLocalReadFailureObservation?
    /// True only for the host returning an already recorded result without
    /// physical dispatch. Does not itself justify ending a turn.
    package let cachedReplay: Bool

    /// - Input: tool result and host-only repeat-block/cached-replay receipts.
    /// - Output: typed outcome, defaulting to an ordinary tool result.
    /// - What: keeps model/tool text from deciding whether the engine stops.
    /// - Dependencies: none.
    package init(text: String, repeatBlocked: Bool = false, cachedReplay: Bool = false,
                 physicalReadObservation: OrdinaryPhysicalLocalReadObservation? = nil,
                 physicalReadFailureObservation: OrdinaryPhysicalLocalReadFailureObservation? = nil) {
        self.text = text
        self.repeatBlocked = repeatBlocked
        self.cachedReplay = cachedReplay
        disposition = repeatBlocked ? .repeatBlocked : (cachedReplay ? .cachedReplay : .observed)
        // Conflicting physical outcome observations are not authoritative.
        let admitted = disposition == .observed
        self.physicalReadObservation = admitted && physicalReadFailureObservation == nil ? physicalReadObservation : nil
        self.physicalReadFailureObservation = admitted && physicalReadObservation == nil ? physicalReadFailureObservation : nil
    }

    /// - Input: explicit host-typed disposition at a known admission/result boundary.
    /// - Output: compatibility repeat flags and distinct cancelled/denied evidence.
    /// - What: never infers execution or cancellation from provider-controlled strings.
    /// - Dependencies: Disposition.
    package init(text: String, disposition: Disposition) {
        self.text = text
        self.disposition = disposition
        physicalReadObservation = nil
        physicalReadFailureObservation = nil
        repeatBlocked = disposition == .repeatBlocked
        cachedReplay = disposition == .cachedReplay
    }

    package var mayHaveResultProvenance: Bool {
        disposition == .observed || disposition == .cachedReplay
    }
}

package protocol TurnToolExecuting {
    /// - Input: вызов инструмента.
    /// - Output: текст результата (ошибка — тоже результат).
    /// - What: единая точка исполнения для движка.
    /// - Dependencies: `WebToolCall`.
    func execute(_ call: WebToolCall) async -> String

    /// - Input: call already admitted by the existing approval gate.
    /// - Output: ordinary result or typed host repeat-block status.
    /// - What: optional compatibility port for repeat-aware local runtime.
    /// - Dependencies: TurnToolExecution.
    func executeOutcome(_ call: WebToolCall) async -> TurnToolExecution

    /// - Input: вызов инструмента.
    /// - Output: true, если его можно исполнять одновременно с соседними.
    /// - What: по умолчанию нет (безопасно); прямой исполнитель разрешает
    ///   только независимые чтения.
    /// - Dependencies: нет.
    func canRunInParallel(_ call: WebToolCall) async -> Bool

    /// - Input: вызов инструмента.
    /// - Output: метка внешнего источника, если вывод вызова — недоверенные
    ///   данные (книга, п. 8.2); nil — вывод доверенный.
    /// - What: решает, «заражает» ли вызов ход: после такого чтения
    ///   мутирующие вызовы идут только через `approveAfterExternalRead`.
    /// - Dependencies: нет.
    func externalSource(of call: WebToolCall) async -> String?
}

extension TurnToolExecuting {
    /// - Input: call admitted by the existing gate.
    /// - Output: ordinary result for executors without typed repeat evidence.
    /// - What: preserves legacy executor behavior regardless of returned text.
    /// - Dependencies: execute.
    package func executeOutcome(_ call: WebToolCall) async -> TurnToolExecution {
        TurnToolExecution(text: await execute(call))
    }

    /// - Input: вызов.
    /// - Output: false по умолчанию.
    /// - What: консервативно исполняем последовательно, если исполнитель не
    ///   доказал, что вызов независим.
    /// - Dependencies: нет.
    package func canRunInParallel(_ call: WebToolCall) async -> Bool { false }

    /// - Input: вызов.
    /// - Output: метка сетевого источника или MCP; nil для остальных.
    /// - What: исполнитель без корня проекта не знает его границу — внешними
    ///   считает только веб, браузер, поиск и MCP. Исполнитель проекта
    ///   добавляет чтение файлов вне корня.
    /// - Dependencies: `UntrustedToolOutput.source`.
    package func externalSource(of call: WebToolCall) async -> String? {
        UntrustedToolOutput.source(for: call, projectRoot: "")
    }
}

/// Ремонт текстового вызова инструмента (книга, п. 2.1, 2.4): внутренняя
/// модель или роль «Tool calls» превращает битый блок или объявленное
/// действие в настоящий вызов. Только для текстового протокола.
package protocol TurnToolCallRepairing {
    /// - Input: none; the first transport stream for the turn was obtained.
    /// - Output: none.
    /// - What: lets a repair adapter register one eligible turn independently of repairs.
    /// - Dependencies: none.
    func turnStarted() async

    /// - Input: verified response origin for this round.
    /// - Output: none.
    /// - What: counts one observed turn for the actual responding provider and model.
    /// - Dependencies: none.
    func observedResponse(from source: ToolCallRepairSource) async

    /// - Input: text, status, history and optional verified response origin.
    /// - Output: the existing repair result.
    /// - What: adds attribution only; an unknown origin uses the existing requested-model diagnostic.
    /// - Dependencies: none.
    func repair(response: String, finishReason: String?, conversation: [DirectChatMessage],
                source: ToolCallRepairSource?) async -> (calls: [WebToolCall], timedOut: Bool)

    /// - Input: текст ответа модели, причина конца и переписка хода.
    /// - Output: вызовы ремонта и признак таймаута, если результата нет.
    /// - What: единственная точка ремонта для движка.
    /// - Dependencies: нет.
    func repair(response: String, finishReason: String?,
                conversation: [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool)
}

extension TurnToolCallRepairing {
    /// - Input: none.
    /// - Output: none.
    /// - What: ordinary repair adapters need not collect incidence statistics.
    /// - Dependencies: none.
    package func turnStarted() async {}

    /// - Input: verified response origin.
    /// - Output: none.
    /// - What: ordinary repair adapters need not collect actual-source statistics.
    /// - Dependencies: none.
    package func observedResponse(from source: ToolCallRepairSource) async {}

    /// - Input: text, status, history and optional verified response origin.
    /// - Output: the existing repair result.
    /// - What: does not change ordinary repair adapters or their behavior.
    /// - Dependencies: repair.
    package func repair(response: String, finishReason: String?, conversation: [DirectChatMessage],
                        source: ToolCallRepairSource?) async -> (calls: [WebToolCall], timedOut: Bool) {
        await repair(response: response, finishReason: finishReason, conversation: conversation)
    }
}
