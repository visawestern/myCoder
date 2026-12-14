import Foundation

/// Одна строка консоли генерации: момент и текст события.
struct GenerationLogEntry: Identifiable, Equatable {
    let id = UUID()
    var date: Date
    var text: String
    /// Ключ потоковой строки: подряд идущие события с тем же ключом
    /// (дельты стрима) сливаются в одну строку со счётчиком.
    var streamKey: String?
    /// Сколько событий слито в эту строку.
    var repeats = 1

    /// Текст строки консоли: последнее событие и счётчик, если их несколько.
    var displayText: String {
        repeats > 1 ? "\(text) ×\(repeats)" : text
    }
}

/// Чистая логика консоли генерации: штамп времени и фильтрация.
/// Вынесена из вью, чтобы покрываться тестами без UI.
enum GenerationLogLogic {
    /// Штамп в самом простом формате: `14.12 13:24:05.123`
    /// (день.месяц часы:минуты:секунды.миллисекунды).
    ///
    /// - Input: дата события.
    /// - Output: строка-штамп.
    /// - What: один DateFormatter на вызов — консоль не горячий путь.
    /// - Dependencies: нет.
    static func stamp(_ date: Date) -> String {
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
    static func filtered(_ entries: [GenerationLogEntry],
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
final class GenerationLogStore: ObservableObject {
    static let shared = GenerationLogStore()

    /// Максимум записей на одну сессию.
    let capacity: Int

    @Published private(set) var entriesBySession: [String: [GenerationLogEntry]] = [:]

    init(capacity: Int = 5000) {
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
    func log(sessionID: String, _ text: String, streamKey: String? = nil) {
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

    /// Запись из любого контекста (фоновые замыкания цикла инструментов).
    ///
    /// - Input: id сессии и текст события.
    /// - Output: none.
    /// - What: переход на главный актор и `log`.
    /// - Dependencies: `shared`.
    nonisolated static func record(_ sessionID: String, _ text: String) async {
        await MainActor.run { shared.log(sessionID: sessionID, text) }
    }

    /// Записи одной сессии в хронологическом порядке.
    /// - Input: id сессии.
    /// - Output: записи по порядку.
    /// - What: чтение без копий-фильтров.
    /// - Dependencies: нет.
    func entries(sessionID: String) -> [GenerationLogEntry] {
        entriesBySession[sessionID] ?? []
    }

    /// Сбросить лог одной сессии (кнопка «Сброс» в консоли).
    /// - Input: id сессии.
    /// - Output: none.
    /// - What: пустой лог сессии.
    /// - Dependencies: нет.
    func clear(sessionID: String) {
        entriesBySession[sessionID] = []
    }
}
