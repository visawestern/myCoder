import Foundation
import Synchronization

/// Какая тишина сейчас в потоке (книга улучшений, п. 1.3). Три случая
/// различаются, потому что у них разная реакция:
/// - `active` — данные модели идут, статуса нет;
/// - `keepAliveOnly` — сокет жив (приходят `: ping` и пустые кадры), но модель
///   не прислала ни текста, ни вызова: статус «модель молчит», без карточки и
///   без самостоятельного переподключения;
/// - `noData` — нет ни одного байта: статус «нет данных», а после N минут
///   карточка «ждать / переподключить сейчас». Ход не завершается ни в одном
///   из случаев — его прекращает только «Стоп».
package enum StreamSilenceKind: Equatable, Sendable {
    case active
    case keepAliveOnly
    case noData
}

/// Снимок «часов тишины» SSE-потока (книга улучшений, п. 1.3).
package struct StreamSilenceSnapshot: Equatable, Sendable {
    /// Секунды с последнего байта (любой строки, включая keep-alive).
    package let elapsed: TimeInterval
    /// Секунды с последнего прогресса модели (текст, reasoning, вызов, usage).
    /// Не меньше `elapsed`: прогресс без байта невозможен.
    package let progressElapsed: TimeInterval
    package let silenceMinutes: Int

    /// - Input: тишина по байтам, порог карточки, тишина по прогрессу модели
    ///   (nil — считать равной тишине по байтам).
    /// - Output: снимок.
    /// - What: отрицательное время зажимается в 0, порог — не меньше минуты,
    ///   тишина модели — не меньше тишины сокета.
    /// - Dependencies: нет.
    package init(elapsed: TimeInterval, silenceMinutes: Int, progressElapsed: TimeInterval? = nil) {
        let socketSilence = max(0, elapsed)
        self.elapsed = socketSilence
        self.silenceMinutes = max(1, silenceMinutes)
        self.progressElapsed = max(socketSilence, progressElapsed ?? socketSilence)
    }

    /// Вид тишины: полная тишина сокета важнее молчания модели.
    package var kind: StreamSilenceKind {
        if elapsed >= StreamSilenceLogic.statusDelay { return .noData }
        if progressElapsed >= StreamSilenceLogic.statusDelay { return .keepAliveOnly }
        return .active
    }
    /// Показывать строку статуса после 60 секунд тишины (любого вида).
    package var showsStatus: Bool { kind != .active }
    /// Карточка «соединение молчит» — только когда N минут нет ни байта;
    /// живой сокет с одними keep-alive карточку не вызывает.
    package var promptsReconnect: Bool { elapsed >= TimeInterval(silenceMinutes * 60) }
    /// Строка статуса для UI или nil, пока тишина меньше минуты.
    package var statusText: String? {
        switch kind {
        case .active:
            return nil
        case .keepAliveOnly:
            return L.t("Model is silent for %@ — connection alive (keep-alive only)",
                       StreamSilenceLogic.formatElapsed(progressElapsed))
        case .noData:
            return L.t("No data for %@", StreamSilenceLogic.formatElapsed(elapsed))
        }
    }
}

/// Часы сторожа тишины: «сейчас» и шаг ожидания между проверками. В работе —
/// настоящее время и полсекунды; тесты подставляют виртуальное время, чтобы
/// проверять минуты тишины без настоящего ожидания.
package struct StreamSilenceClock: Sendable {
    package let now: @Sendable () -> Date
    package let tick: @Sendable () async throws -> Void

    /// - Input: источник времени и шаг ожидания (бросает при отмене).
    /// - Output: часы.
    /// - What: хранит обе функции.
    /// - Dependencies: нет.
    package init(now: @escaping @Sendable () -> Date,
                 tick: @escaping @Sendable () async throws -> Void) {
        self.now = now
        self.tick = tick
    }

    /// Настоящие часы: системное время и проверка раз в полсекунды.
    package static let live = StreamSilenceClock(
        now: { Date() },
        tick: { try await Task.sleep(nanoseconds: 500_000_000) })
}

/// Сигнал «переподключить сейчас» из карточки тишины (п. 1.3): UI просит
/// текущий стрим прервать ожидание и открыть соединение заново. Потокобезопасен
/// через `Mutex` (книга, п. 4.2) и не держит ссылку на вью.
package final class StreamReconnectSignal: Sendable {
    private let requested = Mutex(false)

    package init() {}

    /// - Input: нет.
    /// - Output: нет.
    /// - What: ставит запрос переподключения; его заберёт сторож тишины.
    /// - Dependencies: `Mutex`.
    package func request() {
        requested.withLock { $0 = true }
    }

    /// - Input: нет.
    /// - Output: true, если запрос был (флаг сбрасывается).
    /// - What: одноразовое чтение запроса.
    /// - Dependencies: `Mutex`.
    package func consume() -> Bool {
        requested.withLock { value in
            let current = value
            value = false
            return current
        }
    }
}

/// Решения вокруг тишины в SSE (п. 1.3). Таймаут на модель не вводится:
/// соединение не рвём по расписанию, только показываем статус и карточку.
package enum StreamSilenceLogic {
    /// Порог показа строки статуса.
    package static let statusDelay: TimeInterval = 60
    /// Минимум для настройки порога карточки.
    package static let minimumReconnectMinutes = 1
    package static let maximumReconnectMinutes = 120

    /// - Input: момент последнего байта, момент последнего прогресса модели
    ///   (nil — тот же, что у байта), «сейчас», N минут из настроек.
    /// - Output: снимок с прошедшей тишиной и ограниченным порогом карточки.
    /// - What: порог зажимается в 1…120 минут, отрицательная тишина не считается.
    /// - Dependencies: `StreamSilenceSnapshot`.
    package static func snapshot(lastByte: Date, lastProgress: Date? = nil,
                                 now: Date, silenceMinutes: Int) -> StreamSilenceSnapshot {
        let minutes = min(max(silenceMinutes, minimumReconnectMinutes), maximumReconnectMinutes)
        return StreamSilenceSnapshot(
            elapsed: now.timeIntervalSince(lastByte), silenceMinutes: minutes,
            progressElapsed: now.timeIntervalSince(lastProgress ?? lastByte))
    }

    /// - Input: строка SSE.
    /// - Output: true для keep-alive комментария (`: ping`).
    /// - What: комментарии SSE начинаются с «:» и означают, что соединение живо.
    /// - Dependencies: нет.
    package static func isKeepAlive(line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(":")
    }

    /// - Input: секунды тишины.
    /// - Output: «2:15» или «1:02:15».
    /// - What: форматирует длительность для строки статуса; отрицательное — 0.
    /// - Dependencies: нет.
    package static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// - Input: как закончился поток: [DONE], finish_reason, отмена, запрос
    ///   «переподключить сейчас», ошибка сокета (nil — обычный EOF).
    /// - Output: причина для консоли.
    /// - What: различает отмену, [DONE], finish_reason, ручное переподключение,
    ///   потерю сокета и молчаливый EOF.
    /// - Dependencies: нет.
    package static func endReason(done: Bool, finishReason: String?, cancelled: Bool,
                                  reconnectRequested: Bool = false,
                                  socketError: String? = nil) -> String {
        if cancelled { return "cancelled by user" }
        if done { return "EOF after [DONE]" }
        if let finish = StreamFinishDiagnostic(providerValue: finishReason) {
            return "EOF after finish_reason=\(finish.rawValue)"
        }
        if reconnectRequested { return "reconnect requested by user (socket was still open)" }
        if let socketError { return "connection lost: \(socketError) (treated as interrupted stream)" }
        return "EOF without [DONE] (treated as interrupted stream)"
    }
}
