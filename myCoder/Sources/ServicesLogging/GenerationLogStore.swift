import Foundation

import MyCoderCore
import MyCoderStorage
/// Одна строка консоли генерации: момент и текст события.
package struct GenerationLogEntry: Identifiable, Equatable, Sendable {
    package let id = UUID()
    package var date: Date
    package var text: String
    /// Ключ потоковой строки: подряд идущие события с тем же ключом
    /// (дельты стрима) сливаются в одну строку со счётчиком.
    package var streamKey: String?
    /// Сколько событий слито в эту строку.
    package var repeats = 1
    /// Строка прочитана из файла чата и записана до перезапуска приложения
    /// (книга, п. 7.2) — консоль показывает её с меткой «до перезапуска».
    package var fromPreviousRun = false

    /// - Input: момент, текст, ключ потоковой строки, счётчик слияний и
    ///   признак строки прошлого запуска.
    /// - Output: запись консоли с новым `id`.
    /// - What: открытый в пакете инициализатор (нужен UI и тестам других модулей).
    /// - Dependencies: нет.
    package init(date: Date, text: String, streamKey: String? = nil,
                 repeats: Int = 1, fromPreviousRun: Bool = false) {
        self.date = date
        self.text = text
        self.streamKey = streamKey
        self.repeats = repeats
        self.fromPreviousRun = fromPreviousRun
    }

    /// Текст строки консоли: последнее событие и счётчик, если их несколько.
    package var displayText: String {
        repeats > 1 ? "\(text) ×\(repeats)" : text
    }
}

/// Чистая логика консоли генерации: штамп времени и фильтрация.
/// Вынесена из вью, чтобы покрываться тестами без UI.
package enum GenerationLogLogic {
    /// Штамп в самом простом формате: `14.12 13:24:05.123`
    /// (день.месяц часы:минуты:секунды.миллисекунды).
    ///
    /// - Input: дата события.
    /// - Output: строка-штамп.
    /// - What: один DateFormatter на вызов — консоль не горячий путь.
    /// - Dependencies: нет.
    package static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd.MM HH:mm:ss.SSS"
        return formatter.string(from: date)
    }

    /// Отфильтровать записи по подстроке без учёта регистра.
    ///
    /// - Input: записи сессии и запрос фильтра (пустой = все).
    /// - Output: записи в исходном порядке.
    /// - What: чистая фильтрация по тексту события.
    /// - Dependencies: нет.
    package static func filtered(_ entries: [GenerationLogEntry],
                         query: String) -> [GenerationLogEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return entries }
        return entries.filter {
            $0.text.range(of: needle, options: .caseInsensitive) != nil
        }
    }
}

/// Хранилище логов генерации по сессиям чатов (owner request
/// 2026-12-14: «хакерская консоль» со звёздочки рядом с «Генерация» —
/// каждое действие при генерации пишется сюда с датой и временем).
///
/// Живёт только в памяти; потолок на сессию вытесняет самые старые
/// записи, чтобы длинная генерация не росла без bound.
@MainActor
package final class GenerationLogStore: ObservableObject {

    /// Максимум записей на одну сессию.
    package let capacity: Int

    @Published package private(set) var entriesBySession: [String: [GenerationLogEntry]] = [:]
    /// Временный статус рядом с «Генерация...» (owner 2026-12-15): ошибка
    /// запроса и ближайший повтор. Снимается, как только пошёл ответ.
    @Published package private(set) var statusBySession: [String: String] = [:]
    private enum HistoryLoadState { case pending, settled }
    /// История грузится один раз за запуск. Сброс погашает незавершённую
    /// загрузку, не позволяя позднему результату вернуть очищенные строки.
    private var historyLoads: [String: HistoryLoadState] = [:]

    package init(capacity: Int = 5000) {
        self.capacity = max(1, capacity)
    }

    /// Добавить событие в лог сессии.
    ///
    /// - Input: id сессии чата, текст события и необязательный ключ
    ///   потоковой строки.
    /// - Output: none.
    /// - What: append + вытеснение сверх потолка; событие с тем же
    ///   `streamKey`, что у последней строки, обновляет её счётчик
    ///   вместо новой строки (дельты стрима идут десятками в секунду).
    /// - Dependencies: нет.
    package func log(sessionID: String, _ text: String, streamKey: String? = nil) {
        guard !sessionID.isEmpty else { return }
        if let streamKey,
           let last = entriesBySession[sessionID]?.indices.last,
           entriesBySession[sessionID]?[last].streamKey == streamKey {
            entriesBySession[sessionID]?[last].text = text
            entriesBySession[sessionID]?[last].date = Date()
            entriesBySession[sessionID]?[last].repeats += 1
            return
        }
        // Правка на месте: без копии всего массива сессии на каждое событие.
        entriesBySession[sessionID, default: []].append(
            GenerationLogEntry(date: Date(), text: text, streamKey: streamKey))
        let overflow = (entriesBySession[sessionID]?.count ?? 0) - capacity
        if overflow > 0 {
            entriesBySession[sessionID]?.removeFirst(overflow)
        }
    }

    /// Поставить (или снять, `nil`) временный статус генерации сессии.
    /// - Input: id сессии и текст статуса.
    /// - Output: none.
    /// - What: пустой id игнорируется; повтор того же текста не публикуется.
    /// - Dependencies: нет.
    package func setStatus(sessionID: String, _ text: String?) {
        guard !sessionID.isEmpty, statusBySession[sessionID] != text else { return }
        statusBySession[sessionID] = text
    }

    /// Временный статус генерации сессии.
    /// - Input: id сессии. - Output: текст или nil.
    /// - What: чтение. - Dependencies: нет.
    package func status(sessionID: String) -> String? {
        statusBySession[sessionID]
    }

    /// Записи одной сессии в хронологическом порядке.
    /// - Input: id сессии.
    /// - Output: записи по порядку.
    /// - What: чтение без копий-фильтров.
    /// - Dependencies: нет.
    package func entries(sessionID: String) -> [GenerationLogEntry] {
        entriesBySession[sessionID] ?? []
    }

    /// - Input: id сессии.
    /// - Output: true — историю этой сессии нужно загрузить сейчас; false —
    ///   уже загружена или грузится (или id пустой).
    /// - What: отмечает сессию, чтобы повторное открытие чата не читало файл
    ///   и не дублировало строки.
    /// - Dependencies: нет.
    package func beginHistoryLoad(sessionID: String) -> Bool {
        guard !sessionID.isEmpty, historyLoads[sessionID] == nil else { return false }
        historyLoads[sessionID] = .pending
        return true
    }

    /// - Input: session id and historical rows returned from its suspended read.
    /// - Output: none.
    /// - What: applies the result only while the session still owns the pending load.
    ///   A Clear or a duplicate completion cannot put older lines back.
    /// - Dependencies: insertHistory.
    package func finishHistoryLoad(sessionID: String, _ history: [GenerationLogEntry]) {
        guard historyLoads[sessionID] == .pending else { return }
        historyLoads[sessionID] = .settled
        insertHistory(sessionID: sessionID, history)
    }

    /// - Input: id сессии и строки прошлых запусков в хронологическом порядке.
    /// - Output: none.
    /// - What: ставит историю ПЕРЕД строками текущего запуска; при переполнении
    ///   потолка первыми вытесняются самые старые (исторические) строки.
    /// - Dependencies: `capacity`.
    package func insertHistory(sessionID: String, _ history: [GenerationLogEntry]) {
        guard !sessionID.isEmpty, !history.isEmpty else { return }
        var combined = history + (entriesBySession[sessionID] ?? [])
        let overflow = combined.count - capacity
        if overflow > 0 { combined.removeFirst(overflow) }
        entriesBySession[sessionID] = combined
    }

    /// Сбросить лог одной сессии (кнопка «Сброс» в консоли).
    /// - Input: id сессии.
    /// - Output: none.
    /// - What: очищает видимые строки и погашает незавершённое чтение этого чата.
    /// - Dependencies: historyLoads.
    package func clear(sessionID: String) {
        if historyLoads[sessionID] == .pending { historyLoads[sessionID] = .settled }
        entriesBySession[sessionID] = []
    }
}
