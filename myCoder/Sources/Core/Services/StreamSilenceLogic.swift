import Foundation
import Synchronization

/// Снимок «часов тишины» SSE-потока (книга улучшений, п. 1.3).
package struct StreamSilenceSnapshot: Equatable, Sendable {
    package let elapsed: TimeInterval
    package let silenceMinutes: Int

    package init(elapsed: TimeInterval, silenceMinutes: Int) {
        self.elapsed = max(0, elapsed)
        self.silenceMinutes = max(1, silenceMinutes)
    }

    /// Показывать строку «нет данных 2:15» после 60 секунд тишины.
    package var showsStatus: Bool { elapsed >= StreamSilenceLogic.statusDelay }
    /// Показывать карточку «соединение молчит» после N минут тишины.
    package var promptsReconnect: Bool { elapsed >= TimeInterval(silenceMinutes * 60) }
    /// Строка статуса для UI или nil, пока тишина меньше минуты.
    package var statusText: String? {
        guard showsStatus else { return nil }
        return L.t("No data for %@", StreamSilenceLogic.formatElapsed(elapsed))
    }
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

    /// - Input: момент последнего байта, «сейчас», N минут из настроек.
    /// - Output: снимок с прошедшей тишиной и ограниченным порогом карточки.
    /// - What: порог зажимается в 1…120 минут, отрицательная тишина не считается.
    /// - Dependencies: `StreamSilenceSnapshot`.
    package static func snapshot(lastByte: Date, now: Date, silenceMinutes: Int) -> StreamSilenceSnapshot {
        let minutes = min(max(silenceMinutes, minimumReconnectMinutes), maximumReconnectMinutes)
        return StreamSilenceSnapshot(elapsed: now.timeIntervalSince(lastByte), silenceMinutes: minutes)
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

    /// - Input: как закончился поток.
    /// - Output: причина для консоли.
    /// - What: различает отмену, [DONE], finish_reason и молчаливый EOF.
    /// - Dependencies: нет.
    package static func endReason(done: Bool, finishReason: String?, cancelled: Bool) -> String {
        if cancelled { return "cancelled by user" }
        if done { return "EOF after [DONE]" }
        if let finishReason, !finishReason.isEmpty { return "EOF after finish_reason=\(finishReason)" }
        return "EOF without [DONE] (treated as interrupted stream)"
    }
}
