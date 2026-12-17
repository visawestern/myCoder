import Foundation
import Synchronization

import MyCoderCore

/// Причина досрочного выхода из одного сетевого запроса стрима.
package enum StreamInterruption: Error {
    case reconnectRequested
}

/// Общее состояние читателя SSE и сторожевых часов тишины одного запроса.
/// Изменяемое состояние защищено `Mutex` (книга, п. 4.2), а не ручным NSLock.
package final class StreamAttemptBox: Sendable {
    private struct State {
        var accumulator = DirectChatStreamAccumulator()
        var activity = Date()
        var prompted = false
        var reconnect = false
    }

    private let state = Mutex(State())

    /// Принять строку; любая строка (включая `: ping`) = признак жизни.
    /// - Input: строка SSE и размер контекста.
    /// - Output: обновление видимого текста или nil.
    /// - What: под замком обновляет время активности и копит ответ.
    /// - Dependencies: `DirectChatStreamAccumulator`, `Mutex`.
    func ingest(_ line: String, contextBytes: Int) -> DirectChatStreamUpdate? {
        state.withLock { state in
            state.activity = Date()
            return state.accumulator.ingest(line, contextBytes: contextBytes)
        }
    }

    /// - Input: нет.
    /// - Output: момент последней принятой строки.
    /// - What: читает время активности под замком.
    /// - Dependencies: `Mutex`.
    var lastActivity: Date {
        state.withLock { $0.activity }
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
