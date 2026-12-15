import Foundation
import CoreGraphics

import MyCoderCore
import MyCoderStorage
/// Окно ленты чата в памяти (W1, owner 2026-12-12, «как в Telegram»).
///
/// Чат открывается хвостом, старые страницы подгружаются заранее, пока
/// пользователь крутит вверх, а при возврате к низу голова ленты снова
/// срезается до `MessageStore.maxVisible`. Вставка страницы сверху не двигает
/// видимые строки: мост скролла компенсирует прирост высоты документа
/// синхронно, до отрисовки (`ChatScrollBridge.armPrependAnchor`).
package enum ChatWindowLogic {
    /// Сколько последних сообщений грузится при открытии чата.
    package static let initialTail = 60
    /// Размер одной подгружаемой страницы из локальной базы.
    package static let pageSize = 40
    /// Размер страницы при поиске цели навигатора или фокуса.
    package static let seekPageSize = 200
    /// Предел страниц при поиске цели: защита от бесконечного цикла.
    package static let seekPageLimit = 200
    /// Подгрузка начинается, когда до верха меньше стольких экранов.
    package static let prefetchScreens: CGFloat = 1.5
    /// Не чаще одной публикации изменений стрима на кадр (~30 к/с).
    package static let streamingPublishInterval: TimeInterval = 1.0 / 30.0

    /// Хвост страницы сервера, который попадёт в ленту при открытии чата.
    ///
    /// - Input: сообщения сервера в порядке времени.
    /// - Output: не больше `initialTail` последних.
    /// - What: сервер, проигнорировавший limit, мог отдать весь чат, и он
    ///   целиком сливался в ленту на главном потоке (owner 2026-12-13:
    ///   открытие за 20 секунд); лента берёт только последнее окно.
    /// - Dependencies: нет.
    package static func openingTail<T>(_ items: [T]) -> [T] {
        Array(items.suffix(initialTail))
    }

    /// Пора ли подгрузить старую страницу при прокрутке.
    ///
    /// - Input: offset и высота вьюпорта, флаги ленты.
    /// - Output: true — грузить страницу сейчас.
    /// - What: грузим только когда лента не следует за низом (читатель ушёл
    ///   вверх) и до верха осталось меньше `prefetchScreens` экранов, чтобы
    ///   страница успела встать до того, как верх покажется.
    /// - Dependencies: нет.
    package static func shouldLoadOlder(offsetY: CGFloat,
                                viewportHeight: CGFloat,
                                hasMore: Bool,
                                isLoading: Bool,
                                isFollowing: Bool) -> Bool {
        guard hasMore, !isLoading, !isFollowing, viewportHeight > 0 else { return false }
        return offsetY < viewportHeight * prefetchScreens
    }

    /// Пора ли подгрузить страницу по колесу, когда ленте некуда крутиться.
    ///
    /// - Input: дельта колеса (плюс — к началу чата), offset, вьюпорт, флаги.
    /// - Output: true — грузить страницу.
    /// - What: короткий хвост целиком помещается в окно, offset не меняется
    ///   и снимок скролла не приходит; жест вверх у верха — сам сигнал.
    /// - Dependencies: нет.
    package static func shouldLoadOlderOnWheel(deltaY: CGFloat,
                                       offsetY: CGFloat,
                                       viewportHeight: CGFloat,
                                       hasMore: Bool,
                                       isLoading: Bool) -> Bool {
        guard deltaY > 0, hasMore, !isLoading, viewportHeight > 0 else { return false }
        return offsetY < viewportHeight * prefetchScreens
    }

    /// Публиковать изменение стрима сейчас или отложить до следующего кадра.
    ///
    /// - Input: время последней публикации и текущее время.
    /// - Output: true — публиковать сразу.
    /// - What: дельты стрима приходят десятками в секунду; перерисовка чаще
    ///   кадра не видна глазу, но съедает главный поток (S2).
    /// - Dependencies: нет.
    package static func shouldPublishStreamingNow(lastPublish: TimeInterval, now: TimeInterval) -> Bool {
        now - lastPublish >= streamingPublishInterval
    }
}
