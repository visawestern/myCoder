import Foundation
import Synchronization

import MyCoderCore

/// Причина досрочного выхода из одного сетевого запроса стрима.
package enum StreamInterruption: Error {
    case reconnectRequested
}

/// Ответ провайдера с кодом не 2xx: код и тело (заголовок Retry-After уже
/// дописан в тело меткой). Разбирает его основной цикл стримера.
package struct StreamHTTPFailure: Sendable {
    package let status: Int
    package let body: String
    /// Safe evidence captured before the Retry-After marker is added to body.
    var diagnosticFailure: OrdinaryAttemptDiagnostics.Failure? = nil
}

/// Общее состояние читателя SSE и сторожевых часов тишины одного запроса.
/// Изменяемое состояние защищено `Mutex` (книга, п. 4.2), а не ручным NSLock.
///
/// Двое часов (п. 1.3): `activity` — последний байт любой строки (keep-alive
/// тоже), `progress` — последний прогресс модели (текст, reasoning, вызов,
/// usage, [DONE]). Так сторож отличает «сокет жив, модель молчит» от «нет ни
/// байта». Отсчёт идёт с момента создания бокса, то есть и до заголовков ответа.
package final class StreamAttemptBox: Sendable {
    // Keep the Objective-C weak storage at a stable heap address when the
    // surrounding Swift value is moved into or destroyed by Mutex. This
    // reference never owns the URLSessionDataTask; all access stays locked.
    private final class NetworkTaskReference {
        weak var value: URLSessionDataTask?
    }

    private struct State {
        var accumulator: DirectChatStreamAccumulator
        var activity: Date
        var progress: Date
        var prompted = false
        var reconnect = false
        var responded = false
        var receivedLine = false
        let networkTask = NetworkTaskReference()
        var sampledBytes: Int64 = 0
        var bytesAtLine: Int64 = 0
        var httpFailure: StreamHTTPFailure?
    }

    private let state: Mutex<State>
    private let now: @Sendable () -> Date

    /// - Input: источник времени (в тестах — виртуальные часы).
    /// - Output: бокс с часами, запущенными с текущего момента.
    /// - What: начинает отсчёт тишины с начала запроса.
    /// - Dependencies: `Mutex`.
    init(now: @escaping @Sendable () -> Date = { Date() }, recordUsageEvents: Bool = false) {
        let start = now()
        self.now = now
        self.state = Mutex(State(accumulator: DirectChatStreamAccumulator(recordUsageEvents: recordUsageEvents),
                                 activity: start, progress: start))
    }

    /// Принять строку; любая строка (включая `: ping`) = признак жизни сокета,
    /// а прогресс модели — только строка, которая изменила ответ.
    /// - Input: строка SSE и размер контекста.
    /// - Output: обновление видимого текста или nil.
    /// - What: под замком обновляет оба времени активности и копит ответ.
    /// - Dependencies: `DirectChatStreamAccumulator`, `Mutex`.
    func ingest(_ line: String, contextBytes: Int) -> DirectChatStreamUpdate? {
        let moment = now()
        return state.withLock { state in
            state.activity = moment
            state.receivedLine = true
            // Снимок на границе строки, не на каждом байте потока.
            state.bytesAtLine = state.networkTask.value?.countOfBytesReceived ?? 0
            state.sampledBytes = max(state.sampledBytes, state.bytesAtLine)
            let update = state.accumulator.ingest(line, contextBytes: contextBytes)
            if update != nil { state.progress = moment }
            return update
        }
    }

    /// - Input: нет.
    /// - Output: время последней замеченной активности соединения.
    /// - What: читает время активности под замком.
    /// - Dependencies: `Mutex`.
    var lastReceivedAt: Date? {
        state.withLock { $0.responded || $0.receivedLine ? $0.activity : nil }
    }

    /// - Input: момент наблюдения и порог карточки в минутах.
    /// - Output: согласованный снимок часов одной попытки.
    /// - What: HTTP-заголовки подтверждают соединение, но до первой полной
    ///   строки SSE или пока ползут её фрагменты ещё нет оснований утверждать keep-alive.
    /// - Dependencies: StreamSilenceLogic, Mutex.
    func silenceSnapshot(at moment: Date, minutes: Int) -> StreamSilenceSnapshot {
        state.withLock { state in
            let received = state.networkTask.value?.countOfBytesReceived ?? 0
            if received > state.sampledBytes {
                state.sampledBytes = received
                state.activity = max(state.activity, moment)
            }
            // Байты после последней строки — не готовое событие модели и не
            // доказательство keep-alive. Настоящие часы прогресса не сдвигаем.
            let waitingForLine = !state.receivedLine || received > state.bytesAtLine
            return StreamSilenceLogic.snapshot(
                lastByte: state.activity, lastProgress: waitingForLine ? nil : state.progress,
                now: moment, silenceMinutes: minutes)
        }
    }

    /// - Input: задача потока (если получена от URLSession).
    /// - Output: нет.
    /// - What: заголовки подтверждают соединение; системный счётчик задачи
    ///   позволяет сторожу замечать и фрагменты до первой или следующей строки.
    /// - Dependencies: `Mutex`.
    func markResponded(task: URLSessionDataTask? = nil) {
        let moment = now()
        state.withLock { state in
            state.networkTask.value = task
            state.responded = true
            state.activity = moment
        }
    }

    /// - Input: нет.
    /// - Output: true, если провайдер успел ответить заголовками.
    /// - What: отличает «соединение не открылось» от «оборвался открытый поток».
    /// - Dependencies: `Mutex`.
    var responded: Bool {
        state.withLock { $0.responded }
    }

    /// - Input: код и тело ответа не 2xx.
    /// - Output: нет.
    /// - What: сохраняет отказ провайдера для основного цикла.
    /// - Dependencies: `Mutex`.
    func recordHTTPFailure(_ failure: StreamHTTPFailure) {
        state.withLock { $0.httpFailure = failure }
    }

    /// - Input: нет.
    /// - Output: отказ провайдера или nil.
    /// - What: читает сохранённый отказ под замком.
    /// - Dependencies: `Mutex`.
    var httpFailure: StreamHTTPFailure? {
        state.withLock { $0.httpFailure }
    }

    /// Первый вызов после N минут тишины возвращает true (карточка один раз).
    /// - Input: нет.
    /// - Output: true в первый раз, дальше false.
    /// - What: не даёт показывать карточку каждые полсекунды.
    /// - Dependencies: `Mutex`.
    func markPrompted() -> Bool {
        state.withLock { state in
            if state.prompted { return false }
            state.prompted = true
            return true
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: помечает, что пользователь нажал «переподключить сейчас».
    /// - Dependencies: `Mutex`.
    func requestReconnect() {
        state.withLock { $0.reconnect = true }
    }

    /// - Input: нет.
    /// - Output: true, если было нажатие «переподключить сейчас».
    /// - What: читает флаг под замком.
    /// - Dependencies: `Mutex`.
    var reconnectRequested: Bool {
        state.withLock { $0.reconnect }
    }

    /// - Input: нет.
    /// - Output: true, если пришла хотя бы одна data-строка.
    /// - What: проксирует состояние аккумулятора.
    /// - Dependencies: `Mutex`.
    var sawDataLine: Bool {
        state.withLock { $0.accumulator.sawDataLine }
    }

    /// - Input: this completed HTTP read only.
    /// - Output: its plain JSON or recent usage frames at their original positions.
    /// - What: defer parsing until outside the lock and keep each dispatch separate.
    /// - Dependencies: DirectChatStreamAccumulator's bounded usage index.
    var usageFrames: (plain: String?, events: [(number: Int, payload: String)]) {
        state.withLock { state in
            let stream = state.accumulator
            guard stream.sawDataLine else { return (stream.rawText, []) }
            return (nil, stream.usageEventIndexes.map { ($0 + 1, stream.rawEvents[$0]) })
        }
    }

    /// - Input: no parameters.
    /// - Output: last exact usage report and plain JSON only when no SSE was seen.
    /// - What: supplies physical-attempt telemetry without reusing UsageCapture estimates.
    /// - Dependencies: Mutex, DirectChatStreamAccumulator.
    var ordinaryDiagnosticEvidence: (usage: OrdinaryAttemptDiagnostics.Usage, plain: String?) {
        state.withLock { state in
            let stream = state.accumulator
            return (stream.ordinaryDiagnosticUsage, stream.sawDataLine ? nil : stream.rawText)
        }
    }

    /// - Input: нет.
    /// - Output: true, если провайдер прислал [DONE].
    /// - What: проксирует состояние аккумулятора.
    /// - Dependencies: `Mutex`.
    var sawDone: Bool {
        state.withLock { $0.accumulator.sawDone }
    }

    /// - Input: нет.
    /// - Output: последний finish_reason или nil.
    /// - What: проксирует состояние аккумулятора.
    /// - Dependencies: `Mutex`.
    var finishReason: String? {
        state.withLock { $0.accumulator.finishReason }
    }

    /// - Input: нет.
    /// - Output: ошибка, присланная внутри потока, или nil.
    /// - What: проксирует состояние аккумулятора.
    /// - Dependencies: `Mutex`.
    var streamError: String? {
        state.withLock { $0.accumulator.streamError }
    }

    /// - Input: нет.
    /// - Output: true, если ответ пуст (ни текста, ни reasoning, ни вызовов).
    /// - What: проксирует состояние аккумулятора.
    /// - Dependencies: `Mutex`.
    var isEmpty: Bool {
        state.withLock { $0.accumulator.isEmpty }
    }

    /// - Input: размер контекста для оценки usage.
    /// - Output: разобранный ответ или nil, если тело не SSE-совместимо.
    /// - What: провайдер проигнорировал stream:true и прислал один JSON.
    /// - Dependencies: `DirectChatStreamAccumulator.fallbackResult`.
    func fallbackResult(contextBytes: Int) -> DirectChatResult? {
        state.withLock { $0.accumulator.fallbackResult(contextBytes: contextBytes) }
    }

    /// - Input: нет.
    /// - Output: итог этого сетевого ответа.
    /// - What: отдаёт накопленное под замком.
    /// - Dependencies: `DirectChatStreamAccumulator.result`.
    func result() -> DirectChatResult {
        state.withLock { $0.accumulator.result() }
    }
}
