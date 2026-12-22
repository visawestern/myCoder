import Foundation

import MyCoderCore
import MyCoderStorage
/// Когда стриминговое обновление сообщения должно уйти в БД.
///
/// Раньше `MessageStore.update` вызывал `DatabaseBridge.saveMessage` на каждый
/// чанк ответа. Один такой вызов — это INSERT сообщения, DELETE всех его parts,
/// повторная вставка parts, обновление FTS и две строки в лог, синхронно на
/// главном потоке. При десятках чанков в секунду это и есть «прыгающий чат»:
/// вьюшка перестраивается, пока главный поток занят SQLite.
///
/// Промежуточные состояния теперь живут только в памяти; в БД уходит не более
/// одной записи за `interval`, плюс обязательный сброс финального состояния.
package enum StreamingWritePolicy {
    /// Минимальный интервал между записями одного стримингового сообщения.
    package static let interval: TimeInterval = 0.35

    /// - Input: флаги стриминга/финиша, время и время последней записи.
    /// - Output: true, если пора писать в БД.
    /// - What: финал и не-стриминг пишутся сразу, иначе по интервалу политики.
    /// - Dependencies: `StreamingWritePolicy`.
    package static func shouldWriteNow(isStreaming: Bool,
                               isFinished: Bool,
                               now: TimeInterval,
                               lastWrite: TimeInterval?) -> Bool {
        // Финал и любые не-стриминговые правки должны быть в БД сразу.
        if !isStreaming || isFinished { return true }
        guard let lastWrite else { return true }
        return now >= lastWrite + interval
    }
}

/// Коалесцирует записи: хранит последний снимок по паре «чат, id сообщения»,
/// пишет по переднему фронту, а для «хвоста» (если чанки внезапно кончились)
/// планирует один отложенный сброс. И таймер, и синхронные вызовы владельца
/// из MessageStore меняют очереди только на главном акторе.
@MainActor
package final class StreamingMessageWriter {
    package typealias ScheduledFlush = @MainActor @Sendable () -> Void

    private struct WriteKey: Hashable {
        let sessionID: String
        let messageID: String
    }

    private let write: @MainActor (Message, String) -> Void
    private let clock: () -> TimeInterval
    private let schedule: (TimeInterval, @escaping ScheduledFlush) -> Void
    private var pending: [WriteKey: Message] = [:]
    private var lastWrite: [WriteKey: TimeInterval] = [:]
    private var trailingFlushID: UUID?

    package init(write: @escaping @MainActor (Message, String) -> Void,
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         schedule: @escaping (TimeInterval, @escaping ScheduledFlush) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
         }) {
        self.write = write
        self.clock = clock
        self.schedule = schedule
    }

    /// Зарегистрировать новое состояние сообщения.
    /// - Input: `message` — Message, `sessionID` — String
    /// - Output: нет
    /// - What: Зарегистрировать новое состояние сообщения.
    /// - Dependencies: `Message`, `StreamingWritePolicy.shouldWriteNow`, `WriteKey`
    package func note(_ message: Message, sessionID: String) {
        guard !sessionID.isEmpty else { return }
        let key = WriteKey(sessionID: sessionID, messageID: message.id)
        let now = clock()
        let immediate = StreamingWritePolicy.shouldWriteNow(
            isStreaming: message.isStreaming,
            isFinished: message.isFinished,
            now: now,
            lastWrite: lastWrite[key]
        )
        if immediate {
            // A final snapshot (including Stop) replaces only its own
            // pending row; another chat's partial reply still owns its timer.
            pending.removeValue(forKey: key)
            if pending.isEmpty { trailingFlushID = nil }
            writeSnapshot(message, key: key)
        } else {
            pending[key] = message
            scheduleTrailingFlush()
        }
    }

    /// Сообщение удалено/заменено — отложенная запись больше не нужна.
    /// - Input: id сообщения и его исходный чат.
    /// - Output: нет.
    /// - What: отменяет отложенную запись только этого сообщения в этом чате.
    /// - Dependencies: `WriteKey`.
    package func cancel(id: String, sessionID: String) {
        let key = WriteKey(sessionID: sessionID, messageID: id)
        pending.removeValue(forKey: key)
        lastWrite.removeValue(forKey: key)
        if pending.isEmpty { trailingFlushID = nil }
    }

    /// Принудительно сбросить всё перед переключением чата, загрузкой истории
    /// или выходом из приложения.
    /// - Input: нет
    /// - Output: нет
    /// - What: Принудительно сбросить всё перед переключением чата, загрузкой истории или выходом из приложения.
    /// - Dependencies: нет
    package func flushAll() {
        flush(at: clock(), force: true)
    }

    /// - Input: `now` — монотонное время; `force` — игнорировать ли интервал записи.
    /// - Output: нет.
    /// - What: плановый сброс пишет только готовые ключи, явный сброс пишет все.
    /// - Dependencies: `pending`, `trailingFlushID`, `writeSnapshot`.
    private func flush(at now: TimeInterval, force: Bool) {
        trailingFlushID = nil
        for key in Array(pending.keys) {
            guard force || earliestWrite(for: key, fallback: now) <= now else { continue }
            // The synchronous write can publish a failure and trigger an
            // observer. Never replay a copy of a row it cancelled or replaced.
            guard let message = pending.removeValue(forKey: key) else { continue }
            writeSnapshot(message, key: key)
        }
        if pending.isEmpty { trailingFlushID = nil }
        else { scheduleTrailingFlush() }
    }

    /// - Input: ключ снимка и текущее время для нового сообщения.
    /// - Output: первый допустимый момент записи.
    /// - What: рассчитывает интервал отдельно для каждого ключа.
    /// - Dependencies: `lastWrite`, `StreamingWritePolicy.interval`.
    private func earliestWrite(for key: WriteKey, fallback now: TimeInterval) -> TimeInterval {
        lastWrite[key].map { $0 + StreamingWritePolicy.interval } ?? now
    }

    /// - Input: снимок и ключ чата и сообщения.
    /// - Output: нет.
    /// - What: запоминает фактическое начало записи, а не старт всей пачки.
    /// - Dependencies: `lastWrite`, `clock`, `write`.
    private func writeSnapshot(_ message: Message, key: WriteKey) {
        lastWrite[key] = clock()
        write(message, key.sessionID)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: планирует один отложенный сброс для текущей пачки.
    /// - Dependencies: `earliestWrite`, `schedule`, `flush`.
    private func scheduleTrailingFlush() {
        guard trailingFlushID == nil else { return }
        let now = clock()
        guard let deadline = pending.keys.map({ earliestWrite(for: $0, fallback: now) }).min() else { return }
        let id = UUID()
        trailingFlushID = id
        schedule(max(0, deadline - now)) { [weak self] in
            guard let self, self.trailingFlushID == id else { return }
            self.flush(at: self.clock(), force: false)
        }
    }
}
