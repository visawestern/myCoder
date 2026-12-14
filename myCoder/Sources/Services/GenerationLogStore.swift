import Foundation

/// Одна строка консоли генерации: момент и текст события.
struct GenerationLogEntry: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    let text: String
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
    /// - Input: id сессии чата и текст события.
    /// - Output: none.
    /// - What: append + вытеснение сверх потолка.
    /// - Dependencies: нет.
    func log(sessionID: String, _ text: String) {
        guard !sessionID.isEmpty else { return }
        var entries = entriesBySession[sessionID] ?? []
        entries.append(GenerationLogEntry(date: Date(), text: text))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        entriesBySession[sessionID] = entries
    }

    /// Записи одной сессии в хронологическом порядке.
    func entries(sessionID: String) -> [GenerationLogEntry] {
        entriesBySession[sessionID] ?? []
    }

    /// Сбросить лог одной сессии (кнопка «Сброс» в консоли).
    func clear(sessionID: String) {
        entriesBySession[sessionID] = []
    }
}
