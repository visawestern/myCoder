import Foundation

import MyCoderCore
import MyCoderStorage
/// Чистое правило раскрытия спойлеров чата (owner report 2026-12-06).
///
/// - Input: `userValue` — явный выбор пользователя (nil = ещё не трогал);
///   `isActiveDefault` — автоматика стрима для нетронутого спойлера.
/// - Output: итоговое раскрытие.
/// - What: после касания пользователя его выбор побеждает всегда —
///   открытый при генерации спойлер сам не закрывается, закрытый сам
///   не открывается; нетронутый следует за активностью (прежняя
///   директива стрима сохранена), в истории закрыт.
/// - Dependencies: нет (чистая функция).
package enum ChatSpoilerStateLogic {

    /// - Input: `userValue`, `isActiveDefault` — см. документацию типа.
    /// - Output: раскрыт ли спойлер.
    /// - What: `userValue ?? isActiveDefault`.
    /// - Dependencies: нет.
    package static func isExpanded(userValue: Bool?, isActiveDefault: Bool) -> Bool {
        userValue ?? isActiveDefault
    }
}

/// Выборы пользователя по спойлерам чата на время визита.
///
/// - Input: `spoilerID` — стабильный ключ спойлера (сообщение + сегмент).
/// - Output: явный выбор пользователя или nil.
/// - What: хранит только в памяти (как `ToolResultStore`): переживает
///   пересоздание вью при живом идентификаторе сегмента, но не переживает
///   перезапуск приложения; `reset()` при входе в другой чат возвращает
///   все спойлеры в закрытое состояние. Раньше это был `UserDefaults`
///   по одному ключу на сообщение — оттого после перезапуска все
///   спойлеры были открыты, а соседи делили состояние.
/// - Dependencies: нет.
/// Потокобезопасность: словарь под `NSLock` — стор зовётся и из init
/// вью (nonisolated), и с главного потока рендера.
package final class ChatSpoilerStore: @unchecked Sendable {
    package static let shared = ChatSpoilerStore()

    private let lock = NSLock()
    private var storage: [String: Bool] = [:]

    /// Снимок всех выборов (для тестов/диагностики).
    ///
    /// - Input: нет.
    /// - Output: копия словаря выборов под замком.
    /// - What: чтение без раскрытия внутреннего словаря наружу.
    /// - Dependencies: нет.
    package var values: [String: Bool] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    /// - Input: `spoilerID` — ключ спойлера.
    /// - Output: явный выбор пользователя или nil, если не трогал.
    /// - What: читает словарь выборов.
    /// - Dependencies: нет.
    package func userValue(for spoilerID: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return storage[spoilerID]
    }

    /// - Input: `spoilerID`; `isActiveDefault` — автоматика для нетронутого.
    /// - Output: раскрыт ли спойлер (`ChatSpoilerStateLogic`).
    /// - What: делегирует чистому правилу.
    /// - Dependencies: `ChatSpoilerStateLogic`.
    package func isExpanded(spoilerID: String, isActiveDefault: Bool) -> Bool {
        ChatSpoilerStateLogic.isExpanded(
            userValue: values[spoilerID],
            isActiveDefault: isActiveDefault
        )
    }

    /// - Input: `expanded` — новый выбор; `spoilerID` — ключ спойлера.
    /// - Output: нет.
    /// - What: записывает выбор пользователя (последняя запись побеждает).
    /// - Dependencies: нет.
    package func setExpanded(_ expanded: Bool, spoilerID: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[spoilerID] = expanded
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает все выборы (вход в чат: все спойлеры закрыты).
    /// - Dependencies: нет.
    package func reset() {
        lock.lock()
        defer { lock.unlock() }
        storage = [:]
    }
}
