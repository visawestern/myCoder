import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage
/// Готовая к вставке страница старых сообщений: всё тяжёлое уже сделано в
/// фоне (чтение базы, декодирование частей, разбор markdown).
/// Все поля — значения `Sendable`-типов (`Message` стал `Sendable`, книга
/// п. 4.2), поэтому conformance обычный, без `@unchecked`.
package struct PreparedOlderPage: Sendable {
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
    package let appTheme: AppTheme?

    package init(fontSize: CGFloat, textColor: Color, projectRoot: String? = nil, codeSettings: CodeDisplaySettings, isLightInterface: Bool,
                 appTheme: AppTheme? = nil) {
        self.fontSize = fontSize
        self.textColor = textColor
        self.projectRoot = projectRoot
        self.codeSettings = codeSettings
        self.isLightInterface = isLightInterface
        self.appTheme = appTheme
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
    package func loadOlderFromDatabaseInBackground(sessionId: String, pageSize: Int,
        ordinaryNavigationReceipt: PassiveVisualHistoryOrdinaryNavigationReceipt? = nil,
        ordinaryNavigationInterval: PassiveVisualHistoryInterval? = nil,
        authorizesPreparedPage: (@MainActor (PreparedOlderPage, [Message], Int?) -> Bool)? = nil,
        beforeVisiblePrepend: (@MainActor () -> Bool)? = nil) async -> Bool {
        guard !isPagingOlder, (ordinaryNavigationReceipt == nil) == (ordinaryNavigationInterval == nil),
              ordinaryNavigationReceipt == nil || authorizesPreparedPage != nil else { return false }
        let before = feeds[sessionId] ?? SessionFeed()
        let knownStart = before.windowStart
        let loadedCount = before.messages.count
        let firstID = before.messages.first?.id
        let existingIDs = Set(before.messages.map(\.id))
        let bridge = dbBridge
        let visit = partsHydrationVisitID
        if authorizesPreparedPage != nil {
            guard beforeVisiblePrepend != nil, canAuthorizeExplicitOlderPage(sessionId: sessionId, visit: visit,
                bridge: bridge, feed: before, pageSize: pageSize, ordinaryReceipt: ordinaryNavigationReceipt) else { return false }
        }
        let profile = currentOlderPageRenderProfile()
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
                profile: profile,
                ordinaryNavigationReceipt: ordinaryNavigationReceipt,
                ordinaryNavigationInterval: ordinaryNavigationInterval
            )
        }.value

        guard var feed = feeds[sessionId],
              feed.windowStart == knownStart,
              feed.messages.count == loadedCount,
              feed.messages.first?.id == firstID else { return false }
        // Explicit passive navigation requires BOTH the actual page receipt
        // and an owned native reservation. A rejected/missing hook must never
        // fall through to the stock anchor or mutate canonical history.
        if let authorizesPreparedPage {
            guard !prepared.fresh.isEmpty, let beforeVisiblePrepend,
                  canAuthorizeExplicitOlderPage(sessionId: sessionId, visit: visit, bridge: bridge,
                    feed: feed, pageSize: pageSize, ordinaryReceipt: ordinaryNavigationReceipt),
                  matchesOrdinaryPreparedReceipt(prepared, receipt: ordinaryNavigationReceipt),
                  authorizesPreparedPage(prepared, feed.messages, feed.windowStart),
                  beforeVisiblePrepend() else { return false }
            // The actual reservation has already been armed exactly once.
            return applyPreparedOlderPage(prepared, to: &feed, sessionId: sessionId, beforeVisiblePrepend: { true })
        }
        return applyPreparedOlderPage(prepared, to: &feed, sessionId: sessionId,
                                      beforeVisiblePrepend: beforeVisiblePrepend)
    }

    /// - Input: the current window's existing prewarm appearance.
    /// - Output: the identical sendable background rendering profile.
    /// - What: capture exactly the previous values before detached local read.
    /// - Dependencies: MessageStore markdown prewarm settings.
    @MainActor
    private func currentOlderPageRenderProfile() -> OlderPageRenderProfile {
        .init(fontSize: markdownPrewarmFontSize, textColor: markdownPrewarmTextColor,
              projectRoot: markdownPrewarmProjectRoot, codeSettings: markdownPrewarmCodeSettings,
              isLightInterface: markdownPrewarmIsLightInterface, appTheme: markdownPrewarmAppTheme)
    }

    /// - Input: explicit local page request and exact current canonical feed.
    /// - Output: true only while this is the same passive, owned visible visit.
    /// - What: only an issued ordinary navigation receipt may verify an
    ///   arbitrary exact resident suffix with one bounded page. The prior
    ///   inline and stock paths retain their original limits.
    /// - Dependencies: bridge, hydration visit, protected history and exact receipt.
    @MainActor
    private func canAuthorizeExplicitOlderPage(sessionId: String, visit: UUID,
                                               bridge: any MessageHistoryBridging, feed: SessionFeed,
                                               pageSize: Int, ordinaryReceipt: PassiveVisualHistoryOrdinaryNavigationReceipt?) -> Bool {
        guard !Task.isCancelled, (1...40).contains(pageSize),
              currentSessionID?.utf8.elementsEqual(sessionId.utf8) == true,
              hasCompletedPassiveLocalHistory(sessionID: sessionId, visitID: visit),
              partsHydrationVisitID == visit, dbBridge === bridge, let start = feed.windowStart,
              !feed.hasNewerMessages, feed.detachedStreaming.isEmpty,
              !hasUnsavedHistoryChanges, protectedHistoryIDs(sessionID: sessionId).isEmpty else { return false }
        let residentCount = feed.messages.count
        if let ordinaryReceipt {
            return residentCount > 0 && pageSize == ordinaryReceipt.rowCount
                && ordinaryReceipt.matchesResidentSuffix(PassiveVisualHistorySource.residentKeys(feed.messages),
                                                         windowStart: start)
        }
        return (1...60).contains(residentCount)
    }

    /// - Input: actual separately prepared local page and optional issued ordinary receipt.
    /// - Output: exact returned prefix identity before the source/native callbacks.
    /// - What: a typed ordinary receipt cannot accept a different row count,
    ///   window start or byte order. The source callback still proves full ownership/epoch.
    /// - Dependencies: opaque receipt and prepared page.
    private func matchesOrdinaryPreparedReceipt(_ prepared: PreparedOlderPage,
                                                 receipt: PassiveVisualHistoryOrdinaryNavigationReceipt?) -> Bool {
        guard let receipt else { return true }
        return prepared.start == receipt.residentWindowStart && prepared.fresh.count == receipt.rowCount
            && zip(prepared.fresh, receipt.predecessorIDs).allSatisfy({ $0.0.id.utf8.elementsEqual($0.1.utf8) })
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
                                sessionId: String, beforeVisiblePrepend: (@MainActor () -> Bool)? = nil) -> Bool {
        guard !page.fresh.isEmpty else {
            feed.windowStart = page.start
            feed.hasMoreMessages = page.hasMore
            feeds[sessionId] = feed
            objectWillChange.send()
            return false
        }
        // Optional direct caller's passive scroll hook belongs only to this
        // applied visible page. Absent/declined keeps the original generic hook.
        if sessionId == visibleKey, beforeVisiblePrepend?() != true { onWillPrependOlder?() }
        objectWillChange.send()
        let restored = feed.restoreDetachedStreaming(in: page.fresh)
        feed.messages = restored + feed.messages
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
        guard !rows.isEmpty, sessionId == currentSessionID, let renderedRows else { return }
        let displayed = MessageDisplayLogic.messagesForDisplay(feedMessages)
        let keys = ChatPairIndexLogic.prewarmPairKeys(for: displayed, candidateIDs: rows.keys)
        // Строка ленты хэширует себя с корнем проекта-строкой (`MessageRow`).
        let root = markdownPrewarmProjectRoot ?? ""
        for message in displayed {
            guard let data = rows[message.id], let key = keys[message.id],
                  RenderedMessageCacheLogic.shouldCache(isStreaming: message.isStreaming) else { continue }
            let hash = RenderedPairBuilder.contentHash(message: message, projectRoot: root)
            guard hash == data.contentHash else { continue }
            renderedRows.row(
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
    package nonisolated static func prepareOlderPage(bridge db: any MessageHistoryBridging,
                                             sessionId: String,
                                             knownStart: Int?,
                                             loadedCount: Int,
                                             existingIDs: Set<String>,
                                             pageSize: Int,
                                             profile: OlderPageRenderProfile,
                                             ordinaryNavigationReceipt: PassiveVisualHistoryOrdinaryNavigationReceipt? = nil,
                                             ordinaryNavigationInterval: PassiveVisualHistoryInterval? = nil) -> PreparedOlderPage {
        let start: Int
        let page: (messages: [Message], hasMore: Bool)
        if ordinaryNavigationReceipt != nil || ordinaryNavigationInterval != nil {
            // An ordinary typed page is read only from its actual exact
            // interval and issued IDs. Denial must not revive the OFFSET lane.
            guard let receipt = ordinaryNavigationReceipt, let interval = ordinaryNavigationInterval,
                  let knownStart, knownStart == receipt.residentWindowStart, pageSize == receipt.rowCount,
                  let local = db as? DatabaseBridge,
                  let direct = local.loadPassiveOrdinaryPredecessorPage(sessionId: sessionId,
                    interval: interval, receipt: receipt) else {
                return PreparedOlderPage(start: knownStart ?? 0, fresh: [], hasMore: false,
                                         olderUserMessageCount: 0, renderedRows: [:])
            }
            start = knownStart
            page = direct
        } else {
            start = knownStart ?? max(0, db.messageCount(sessionId: sessionId) - loadedCount)
            page = db.loadOlderPage(sessionId: sessionId, beforeIndex: start, pageSize: pageSize)
        }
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
            threshold: 0, appThemeOverride: profile.appTheme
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

extension MessageStore {
    /// - Input: ответы сервера в порядке отображения.
    /// - Output: true, если сверху добавлены новые строки.
    /// - What: конвертирует ответы сервера и вставляет их сверху; перенесено
    ///   из `MessageStore+History.swift`, чтобы тот файл оставался ≤ 600 строк.
    /// - Dependencies: `mergeOlderMessages(converted:)`, `message(from:)`.
    @MainActor
    @discardableResult
    package func mergeOlderMessages(from serverMessages: [MimoMessageResponse]) -> Bool {
        mergeOlderMessages(converted: serverMessages.map { Self.message(from: $0) })
    }
}
