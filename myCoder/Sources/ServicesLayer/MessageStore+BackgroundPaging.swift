import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage
/// Готовая к вставке страница старых сообщений: всё тяжёлое уже сделано в
/// фоне (чтение базы, декодирование частей, разбор markdown).
/// `@unchecked`: снимок собирается целиком в фоновой задаче и дальше только
/// читается на главном потоке при вставке — после создания не мутируется
/// и не разделяется; сами `Message` для страницы свежесозданные копии.
package struct PreparedOlderPage: @unchecked Sendable {
    /// Глобальная позиция первой строки окна до подгрузки.
    package let start: Int
    /// Новые строки (без уже показанных), в порядке отображения.
    package let fresh: [Message]
    /// Остались ли строки ещё старше.
    package let hasMore: Bool
    /// Число вопросов до новой первой строки окна (нумерация навигатора).
    package let olderUserMessageCount: Int
    /// Данные рендера строк по id сообщения (`RenderedPairBuilder.buildRow`).
    package let renderedRows: [String: RenderedRowData]

    package init(start: Int, fresh: [Message], hasMore: Bool, olderUserMessageCount: Int, renderedRows: [String: RenderedRowData]) {
        self.start = start
        self.fresh = fresh
        self.hasMore = hasMore
        self.olderUserMessageCount = olderUserMessageCount
        self.renderedRows = renderedRows
    }
}

/// Профиль рендера markdown, снятый на главном потоке для фоновой работы.
/// Все поля — значения Sendable-типов, поэтому conformance обычный (не @unchecked).
package struct OlderPageRenderProfile: Sendable {
    package let fontSize: CGFloat
    package let textColor: Color
    package let projectRoot: String?
    package let codeSettings: CodeDisplaySettings
    package let isLightInterface: Bool

    package init(fontSize: CGFloat, textColor: Color, projectRoot: String? = nil, codeSettings: CodeDisplaySettings, isLightInterface: Bool) {
        self.fontSize = fontSize
        self.textColor = textColor
        self.projectRoot = projectRoot
        self.codeSettings = codeSettings
        self.isLightInterface = isLightInterface
    }
}

/// P1 (owner 2026-12-12): подгрузка страницы вверх больше не держит главный
/// поток. Раньше чтение базы, декодирование частей и разбор markdown новых
/// строк шли синхронно на главном потоке прямо в тике прокрутки.
extension MessageStore {
    /// Подгрузить одну старую страницу из локальной базы в фоне.
    ///
    /// - Input: id сессии, размер страницы.
    /// - Output: true, если строки добавлены сверху.
    /// - What: в фоне — чтение страницы, ремонт прерванных ходов, счёт
    ///   вопросов, разбор markdown и сборка данных рендера; на главном
    ///   потоке — только вставка и засев кэша рендера. Если окно за время
    ///   чтения изменилось (смена чата, срез, вставка), результат
    ///   выбрасывается — следующий тик прокрутки попросит страницу заново.
    /// - Dependencies: `MessageHistoryBridging`, `InterruptedTurnRepairLogic`,
    ///   `MarkdownAttributedStringBuilder`, `RenderedPairBuilder`,
    ///   `RenderedMessageStore`.
    @MainActor
    @discardableResult
    package func loadOlderFromDatabaseInBackground(sessionId: String, pageSize: Int) async -> Bool {
        guard !isPagingOlder else { return false }
        let before = feeds[sessionId] ?? SessionFeed()
        let knownStart = before.windowStart
        let loadedCount = before.messages.count
        let firstID = before.messages.first?.id
        let existingIDs = Set(before.messages.map(\.id))
        let bridge = OlderPageBridgeBox(bridge: dbBridge)
        let profile = OlderPageRenderProfile(
            fontSize: markdownPrewarmFontSize,
            textColor: markdownPrewarmTextColor,
            projectRoot: markdownPrewarmProjectRoot,
            codeSettings: markdownPrewarmCodeSettings,
            isLightInterface: markdownPrewarmIsLightInterface
        )
        isPagingOlder = true
        defer { isPagingOlder = false }

        let prepared = await Task.detached(priority: .userInitiated) {
            MessageStore.prepareOlderPage(
                bridge: bridge,
                sessionId: sessionId,
                knownStart: knownStart,
                loadedCount: loadedCount,
                existingIDs: existingIDs,
                pageSize: pageSize,
                profile: profile
            )
        }.value

        guard var feed = feeds[sessionId],
              feed.windowStart == knownStart,
              feed.messages.count == loadedCount,
              feed.messages.first?.id == firstID else { return false }
        return applyPreparedOlderPage(prepared, to: &feed, sessionId: sessionId)
    }

    /// Вставить подготовленную страницу в окно.
    ///
    /// - Input: страница, окно (inout), id сессии.
    /// - Output: true, если строки добавлены.
    /// - What: та же мутация, что у синхронного `loadOlderFromDatabase`:
    ///   якорь моста взводится в том же проходе, что и вставка; затем кэш
    ///   рендера засевается готовыми строками — первая раскладка их не
    ///   разбирает.
    /// - Dependencies: `onWillPrependOlder`, `seedRenderedRows`.
    @MainActor
    package func applyPreparedOlderPage(_ page: PreparedOlderPage,
                                to feed: inout SessionFeed,
                                sessionId: String) -> Bool {
        guard !page.fresh.isEmpty else {
            feed.windowStart = page.start
            feed.hasMoreMessages = page.hasMore
            feeds[sessionId] = feed
            objectWillChange.send()
            return false
        }
        if sessionId == visibleKey { onWillPrependOlder?() }
        objectWillChange.send()
        feed.messages = page.fresh + feed.messages
        feed.windowStart = max(0, page.start - page.fresh.count)
        feed.hasMoreMessages = page.hasMore
        feed.olderUserMessageCount = page.olderUserMessageCount
        feeds[sessionId] = feed
        seedRenderedRows(page.renderedRows, feedMessages: feed.messages, sessionId: sessionId)
        return true
    }

    /// Положить готовые данные рендера строк в кэш.
    ///
    /// - Input: данные по id, все строки окна, id сессии.
    /// - Output: нет.
    /// - What: ключи пар считаются так же, как у ленты
    ///   (`ChatFeedRenderLogic` → `pairKeys`), хэш — как у строки (с корнем
    ///   проекта); промах
    ///   из-за расхождения безвреден: строка просто соберётся сама.
    /// - Dependencies: `ChatPairIndexLogic`, `MessageDisplayLogic`,
    ///   `RenderedPairBuilder`, `RenderedMessageStore`.
    @MainActor
    package func seedRenderedRows(_ rows: [String: RenderedRowData],
                          feedMessages: [Message],
                          sessionId: String) {
        guard !rows.isEmpty, sessionId == currentSessionID else { return }
        let displayed = MessageDisplayLogic.messagesForDisplay(feedMessages)
        let keys = ChatPairIndexLogic.pairKeys(for: displayed)
        // Строка ленты хэширует себя с корнем проекта-строкой (`MessageRow`).
        let root = markdownPrewarmProjectRoot ?? ""
        for message in displayed {
            guard let data = rows[message.id], let key = keys[message.id],
                  RenderedMessageCacheLogic.shouldCache(isStreaming: message.isStreaming) else { continue }
            let hash = RenderedPairBuilder.contentHash(message: message, projectRoot: root)
            guard hash == data.contentHash else { continue }
            RenderedMessageStore.shared.row(
                sessionID: sessionId,
                pairIndex: key,
                messageID: message.id,
                contentHash: hash
            ) { data }
        }
    }

    /// Фоновая подготовка страницы (без обращения к главному потоку).
    ///
    /// - Input: мост базы, id сессии, известное начало окна, число строк
    ///   окна, их id, размер страницы, профиль рендера.
    /// - Output: готовая страница.
    /// - What: читает страницу и счётчики из базы, чинит прерванные ходы,
    ///   прогревает кэш markdown для всех текстов страницы и собирает
    ///   данные рендера строк.
    /// - Dependencies: `MessageHistoryBridging`, `InterruptedTurnRepairLogic`,
    ///   `MarkdownMediaSegmentLogic`, `MarkdownAttributedStringBuilder`,
    ///   `RenderedPairBuilder`.
    package static func prepareOlderPage(bridge: OlderPageBridgeBox,
                                             sessionId: String,
                                             knownStart: Int?,
                                             loadedCount: Int,
                                             existingIDs: Set<String>,
                                             pageSize: Int,
                                             profile: OlderPageRenderProfile) -> PreparedOlderPage {
        let db = bridge.bridge
        let start = knownStart ?? max(0, db.messageCount(sessionId: sessionId) - loadedCount)
        let page = db.loadOlderPage(sessionId: sessionId, beforeIndex: start, pageSize: pageSize)
        let fresh = InterruptedTurnRepairLogic.repaired(
            page.messages.filter { !existingIDs.contains($0.id) }
        )
        guard !fresh.isEmpty else {
            return PreparedOlderPage(start: start, fresh: [], hasMore: page.hasMore,
                                     olderUserMessageCount: 0, renderedRows: [:])
        }
        let newStart = max(0, start - fresh.count)
        let olderUsers = db.userMessageCountBefore(sessionId: sessionId, index: newStart)

        let proseTexts = MarkdownMediaSegmentLogic.proseTexts(
            from: fresh.filter { !$0.isStreaming }.map(\.content)
        )
        MarkdownAttributedStringBuilder.prewarm(
            texts: proseTexts,
            fontSize: profile.fontSize,
            textColor: profile.textColor,
            projectRoot: MessageStore.markdownCacheRoot(profile.projectRoot),
            codeSettings: profile.codeSettings,
            isLightInterface: profile.isLightInterface,
            threshold: 0
        )
        var rows: [String: RenderedRowData] = [:]
        for message in fresh where RenderedMessageCacheLogic.shouldCache(isStreaming: message.isStreaming) {
            rows[message.id] = RenderedPairBuilder.buildRow(
                message: message,
                projectRoot: profile.projectRoot ?? ""
            )
        }
        return PreparedOlderPage(start: start, fresh: fresh, hasMore: page.hasMore,
                                 olderUserMessageCount: olderUsers, renderedRows: rows)
    }
}

/// Мост базы для фоновой задачи. `DatabaseBridge` уже работает из разных
/// потоков (см. его заголовок); тестовые мосты читаются только в тестах.
/// Ссылка на мост пересекает границу потоков под локом: создание — на
/// главном потоке, чтение — в фоновой задаче.
package struct OlderPageBridgeBox: @unchecked Sendable {
    private let lock = NSLock()
    private let storedBridge: MessageHistoryBridging

    package var bridge: MessageHistoryBridging {
        lock.lock()
        defer { lock.unlock() }
        return storedBridge
    }

    package init(bridge: MessageHistoryBridging) {
        storedBridge = bridge
    }
}

/// Передача значения из фоновой задачи подгрузки на главный поток. Значение
/// не разделяется: фон его создаёт и отдаёт, дальше читает только главный.
/// Хранение под локом делает пересечение границы явным и безопасным,
/// даже если вызывающий код начнёт читать значение с обеих сторон.
package struct OlderPageTransfer<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let storedValue: Value

    package var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    package init(value: Value) {
        storedValue = value
    }

    @MainActor
    @discardableResult
    /// - Input: ответы сервера.
    /// - Output: true, если добавлены новые строки.
    /// - What: конвертирует сообщения и вставляет их сверху.
    /// - Dependencies: `mergeOlderMessages(converted:)`, `Message`.
    package func mergeOlderMessages(from serverMessages: [MimoMessageResponse]) -> Bool {
        mergeOlderMessages(converted: serverMessages.map { Self.message(from: $0) })
    }
}
