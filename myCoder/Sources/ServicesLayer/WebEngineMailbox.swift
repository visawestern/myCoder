import Foundation
import MyCoderCore
import Synchronization

/// Вызов инструмента, который движок и водитель веб-чата передают друг другу
/// (книга, п. 2.2). `WebToolCall` не `Sendable`, поэтому через границу
/// актора идут имя и аргументы.
package struct WebEngineCall: Sendable, Equatable {
    package let name: String
    package let arguments: [String: String]

    /// - Input: имя инструмента и аргументы.
    /// - Output: вызов.
    /// - What: хранит вызов для пересылки.
    /// - Dependencies: нет.
    package init(name: String, arguments: [String: String]) {
        self.name = name
        self.arguments = arguments
    }
}

/// Шаг веб-чата для движка: принятый ответ страницы и вызовы из него.
package struct WebEngineStep: Sendable, Equatable {
    package let text: String
    package let calls: [NativeToolCall]

    /// - Input: текст ответа и вызовы.
    /// - Output: шаг.
    /// - What: хранит итог шага страницы.
    /// - Dependencies: нет.
    package init(text: String, calls: [NativeToolCall]) {
        self.text = text
        self.calls = calls
    }
}

/// Запрос движка к водителю веб-чата. Водитель отвечает на него в
/// собственном контексте хода: страница, исполнитель и карточки одобрения
/// не покидают его, а через границу идут только значения.
package enum WebEngineRequest: Sendable {
    /// Следующий ответ страницы: nil — ответ на уже отправленное сообщение.
    case step(id: UInt64, message: String?)
    case approve(id: UInt64, call: WebEngineCall, afterExternalRead: Bool)
    case execute(id: UInt64, call: WebEngineCall)
    /// Событие движка без ответа.
    case event(TurnEvent)
}

/// Ответ водителя на запрос движка.
package enum WebEngineReply: Sendable {
    case step(WebEngineStep)
    case verdict(TurnApprovalVerdict)
    case result(String)
    /// Ход остановлен водителем (событие или ошибка уже у него) или отменён.
    case aborted
}

/// Ход веб-чата остановлен водителем: причину знает водитель.
package struct WebTurnAborted: Error, Sendable {}

/// Почтовый ящик между движком хода (актор) и водителем веб-чата
/// (книга, п. 2.2). Каждый запрос ждёт ровно один ответ; закрытие ящика
/// отвечает всем ждущим `.aborted`, поэтому отмена хода не подвешивает
/// движок.
package final class WebEngineMailbox: Sendable {
    private struct State {
        var nextID: UInt64 = 0
        var waiting: [UInt64: CheckedContinuation<WebEngineReply, Never>] = [:]
        var closed = false
    }

    private let state = Mutex(State())
    /// Запросы и события движка по порядку; читает водитель.
    package let requests: AsyncStream<WebEngineRequest>
    private let input: AsyncStream<WebEngineRequest>.Continuation

    /// - Input: нет.
    /// - Output: пустой открытый ящик.
    /// - What: создаёт поток запросов без ограничения буфера.
    /// - Dependencies: `AsyncStream.makeStream`.
    package init() {
        (requests, input) = AsyncStream.makeStream(of: WebEngineRequest.self, bufferingPolicy: .unbounded)
    }

    /// - Input: построитель запроса по его номеру.
    /// - Output: ответ водителя или `.aborted`, если ящик закрыт.
    /// - What: регистрирует ожидание и отправляет запрос водителю.
    /// - Dependencies: `Mutex`, `AsyncStream`.
    package func ask(_ make: (UInt64) -> WebEngineRequest) async -> WebEngineReply {
        await withCheckedContinuation { continuation in
            let id = state.withLock { state -> UInt64? in
                guard !state.closed else { return nil }
                state.nextID += 1
                state.waiting[state.nextID] = continuation
                return state.nextID
            }
            guard let id else {
                continuation.resume(returning: .aborted)
                return
            }
            if case .terminated = input.yield(make(id)) {
                complete(id, with: .aborted)
            }
        }
    }

    /// - Input: событие движка.
    /// - Output: нет.
    /// - What: передаёт событие водителю без ожидания ответа.
    /// - Dependencies: `AsyncStream`.
    package func post(_ event: TurnEvent) {
        input.yield(.event(event))
    }

    /// - Input: номер запроса и ответ.
    /// - Output: нет.
    /// - What: отвечает ждущему запросу ровно один раз.
    /// - Dependencies: `Mutex`.
    package func complete(_ id: UInt64, with reply: WebEngineReply) {
        let continuation = state.withLock { $0.waiting.removeValue(forKey: id) }
        continuation?.resume(returning: reply)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: движок закончил: водитель дочитает очередь и выйдет из цикла.
    /// - Dependencies: `AsyncStream`.
    package func finish() {
        input.finish()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: закрывает ящик и отвечает всем ждущим `.aborted` (отмена хода).
    /// - Dependencies: `Mutex`, `AsyncStream`.
    package func close() {
        let waiting = state.withLock { state -> [CheckedContinuation<WebEngineReply, Never>] in
            state.closed = true
            let all = Array(state.waiting.values)
            state.waiting.removeAll()
            return all
        }
        input.finish()
        for continuation in waiting { continuation.resume(returning: .aborted) }
    }

    /// - Input: ящик, модель и предел шагов.
    /// - Output: нет.
    /// - What: прогоняет ход веб-чата общим `TurnEngine` поверх адаптеров
    ///   ящика и закрывает очередь, когда движок закончил или остановлен.
    /// - Dependencies: `TurnEngine`, `WebEngineTransport`, `WebEngineExecutor`,
    ///   `WebEngineApprovalGate`.
    package static func runEngine(mailbox: WebEngineMailbox, model: String, maxIterations: Int) async {
        let engine = TurnEngine(transport: WebEngineTransport(mailbox: mailbox),
                                executor: WebEngineExecutor(mailbox: mailbox),
                                approvals: WebEngineApprovalGate(mailbox: mailbox))
        do {
            try await engine.run(TurnRequest(messages: [], model: model, toolMessageStyle: .text),
                                 maxIterations: maxIterations) { event in
                mailbox.post(event)
            }
        } catch {
            // Причину остановки (событие, ошибку страницы, отмену) водитель
            // уже знает сам; здесь только строка в журнал.
            AppLog.append("[WebChatDriver] turn engine stopped: \(error)")
        }
        mailbox.finish()
    }
}

/// Транспорт веб-чата для движка: первый шаг — ответ на сообщение, которое
/// водитель уже отправил; дальше — отправка последнего сообщения движка
/// (результаты инструментов, просьба переписать вызов, подсказка) в ту же
/// беседу. Историю держит страница.
package final class WebEngineTransport: ChatTransport, Sendable {
    private let mailbox: WebEngineMailbox
    private let isFirst = Mutex(true)

    /// - Input: ящик хода.
    /// - Output: транспорт.
    /// - What: связывает движок с водителем.
    /// - Dependencies: нет.
    package init(mailbox: WebEngineMailbox) {
        self.mailbox = mailbox
    }

    /// - Input: запрос шага движка.
    /// - Output: поток: текст ответа, вызовы, конец ответа `stop`.
    /// - What: просит у водителя следующий ответ страницы.
    /// - Dependencies: `WebEngineMailbox.ask`.
    package func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        let first = isFirst.withLock { value -> Bool in
            defer { value = false }
            return value
        }
        let message = first ? nil : (request.messages.last(where: { $0.role == "user" })?.content ?? "")
        guard case .step(let step) = await mailbox.ask({ .step(id: $0, message: message) }) else {
            throw WebTurnAborted()
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(.text(step.text))
            for call in step.calls { continuation.yield(.toolCall(call)) }
            continuation.yield(.finish(reason: "stop"))
            continuation.finish()
        }
    }
}

/// Исполнитель веб-чата для движка: исполняет водитель в своём контексте.
package struct WebEngineExecutor: TurnToolExecuting, Sendable {
    let mailbox: WebEngineMailbox

    /// - Input: вызов инструмента.
    /// - Output: результат от водителя или отказ, если ход остановлен.
    /// - What: пересылает вызов водителю.
    /// - Dependencies: `WebEngineMailbox.ask`.
    package func execute(_ call: WebToolCall) async -> String {
        let request = WebEngineCall(name: call.name, arguments: call.arguments)
        guard case .result(let result) = await mailbox.ask({ .execute(id: $0, call: request) }) else {
            return "error: \(call.name) was not executed — the turn was stopped."
        }
        return result
    }
}

/// Гейт одобрений веб-чата для движка: карточки, граница проекта и
/// проверка вызова — у водителя.
package struct WebEngineApprovalGate: TurnApprovalGate, Sendable {
    let mailbox: WebEngineMailbox

    /// - Input: имя инструмента и аргументы.
    /// - Output: вердикт водителя.
    /// - What: обычный путь одобрения.
    /// - Dependencies: `verdict(tool:arguments:afterExternalRead:)`.
    package func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
        await verdict(tool: tool, arguments: arguments, afterExternalRead: false)
    }

    /// - Input: имя инструмента, аргументы, внешний источник хода.
    /// - Output: вердикт водителя.
    /// - What: мутация после внешнего чтения идёт на карточку водителя
    ///   (книга, п. 8.2), а не отклоняется молча.
    /// - Dependencies: `verdict(tool:arguments:afterExternalRead:)`.
    package func approveAfterExternalRead(tool: String, arguments: [String: String],
                                          source: String) async -> TurnApprovalVerdict {
        await verdict(tool: tool, arguments: arguments, afterExternalRead: true)
    }

    /// - Input: имя, аргументы и признак внешнего чтения.
    /// - Output: вердикт водителя или отказ, если ход остановлен.
    /// - What: пересылает решение водителю.
    /// - Dependencies: `WebEngineMailbox.ask`.
    private func verdict(tool: String, arguments: [String: String], afterExternalRead: Bool) async -> TurnApprovalVerdict {
        let call = WebEngineCall(name: tool, arguments: arguments)
        guard case .verdict(let verdict) = await mailbox.ask({
            .approve(id: $0, call: call, afterExternalRead: afterExternalRead)
        }) else {
            return .deny(reason: "\(tool) was not executed — the turn was stopped.")
        }
        return verdict
    }
}
