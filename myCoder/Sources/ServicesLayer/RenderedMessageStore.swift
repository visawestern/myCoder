import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage
/// A single visible text fragment needs no retained hash table. Multiple
/// fragments keep the existing dictionary's lookup and duplicate-key behavior.
package enum RenderedSegmentIndex: Sendable {
    case single(text: String, segments: [MarkdownMediaSegment])
    case mapped([String: [MarkdownMediaSegment]])

    /// - Input: exact cleaned display text.
    /// - Output: the same cached segments as a String-keyed dictionary.
    /// - What: a singleton lookup uses String equality, without a hash table.
    /// - Dependencies: String equality and Dictionary.
    package subscript(text: String) -> [MarkdownMediaSegment]? {
        switch self {
        case .single(let cachedText, let segments):
            return cachedText == text ? segments : nil
        case .mapped(let values):
            return values[text]
        }
    }
}

/// Данные рендера ОДНОЙ строки чата (одно сообщение): разобранные один
/// раз сегменты markdown, сегменты контента и inline-пути картинок.
/// Раньше всё это пересчитывалось на каждый body-eval строки.
package struct RenderedRowData: Sendable {
    /// Хэш контента строки: для инвалидации при изменении сообщения.
    package let contentHash: Int
    /// Очищенные отображаемые тексты в порядке частей (`MessageContentSanitizerLogic.displayTexts`).
    /// Строка берёт их отсюда (кэш), а не пересчитывает regex-чистку на каждый body-pass (S1d).
    package let displayTexts: [String]
    /// Разбиение текстов на прозу/код/картинки — по каждому очищенному
    /// текстовому фрагменту (ключ — сам текст), чтобы пузыри сообщения
    /// сохраняли свою группировку.
    package let segmentsByText: RenderedSegmentIndex
    /// Сегменты контента (tool-calls, reasoning, approvals, текст).
    package let contentSegments: [MessageContentSegment]
    /// Инлайн-пути картинок из текста.
    package let inlineImagePaths: [String]

    package init(contentHash: Int, displayTexts: [String], segmentsByText: [String: [MarkdownMediaSegment]], contentSegments: [MessageContentSegment], inlineImagePaths: [String]) {
        self.init(contentHash: contentHash, displayTexts: displayTexts, segmentsByText: .mapped(segmentsByText),
                  contentSegments: contentSegments, inlineImagePaths: inlineImagePaths)
    }

    /// - Input: exact pre-parsed display-row data and compact segment index.
    /// - Output: immutable cached row.
    /// - What: stores the existing payloads; does not allocate a singleton map.
    /// - Dependencies: RenderedSegmentIndex.
    init(contentHash: Int, displayTexts: [String], segmentsByText: RenderedSegmentIndex,
         contentSegments: [MessageContentSegment], inlineImagePaths: [String]) {
        self.contentHash = contentHash
        self.displayTexts = displayTexts
        self.segmentsByText = segmentsByText
        self.contentSegments = contentSegments
        self.inlineImagePaths = inlineImagePaths
    }
}

/// Запись кэша пары (вопрос + ответ): строки этой пары. У вопроса и его
/// ответов общий номер пары, поэтому они разделяют одну запись, а
/// лимиты кэша работают ровно в парах, как их считает пользователь.
package struct RenderedPairRecord: Sendable {
    package var rows: [RenderedCacheID: RenderedRowData] = [:]

    package init(rows: [RenderedCacheID: RenderedRowData] = [:]) {
        self.rows = rows
    }
}

/// RAM-кэш отрендеренных пар сообщений. Живёт только в памяти программы,
/// на диск не пишет, чистится при выходе. Лимиты — `RenderedMessageCacheLogic`:
/// 100 пар на чат, 500 глобально, LRU-вытеснение (самый старый чат
/// выгружается первым при глобальном переполнении).
///
/// Вход: `row(...)` — строка (чат, номер пары, messageID, хэш, билдер).
/// Выход: данные рендера; счётчики hits/misses/inserts/evictions.
/// Зависимости: `RenderedMessageCacheLogic`, `RenderedPairRecord`.
@MainActor
package final class RenderedMessageStore {

    package struct Stats: Equatable {
        package var hits = 0
        package var misses = 0
        package var inserts = 0
        package var evictions = 0
    }

    /// Logical occupancy of one chat's reconstructible display-row cache.
    /// Counts only retained records and displayTexts UTF-8 payload lengths,
    /// including repeated text independently. Not allocated memory, unique
    /// bytes, other cache layers, or any persisted/engine/tool data.
    package struct Occupancy: Equatable, Sendable {
        package let pairs: Int
        package let rows: Int
        package let displayTextUTF8Bytes: Int
    }

    private(set) var stats = Stats()
    private var state = RenderedCacheState()
    private var records: [RenderedMessageKey: RenderedPairRecord] = [:]

    /// - Input: none.
    /// - Output: an empty reconstructible row cache owned by the caller.
    /// - What: uses the same default state, counters and pair limits.
    /// - Dependencies: Stats, RenderedCacheState.
    package init() {}

    /// Общее число пар в кэше (для диагностики и тестов).
    package var totalPairs: Int { state.totalPairs }

    /// - Input: exact sessionID in this store.
    /// - Output: numeric receipt of its currently retained display rows.
    /// - What: reads records directly, without building rows, touching LRU,
    ///   changing hit/miss counters or inspecting any other cache payload.
    /// - Dependencies: records, Occupancy.
    package func occupancy(sessionID: String) -> Occupancy {
        var pairs = 0
        var rows = 0
        var bytes = 0
        for (key, record) in records where key.sessionID.utf8.elementsEqual(sessionID.utf8) {
            pairs += 1
            rows += record.rows.count
            for row in record.rows.values {
                for text in row.displayTexts {
                    bytes += text.utf8.count
                }
            }
        }
        return Occupancy(pairs: pairs, rows: rows, displayTextUTF8Bytes: bytes)
    }

    /// Достать/собрать данные рендера строки. Если строка уже в кэше с
    /// тем же `contentHash` — возвращается из памяти (build не вызывается);
    /// иначе данные строятся замыканием и сохраняются. Вставка пары
    /// триггерит эвикцию по лимитам 100/500.
    ///
    /// Вход: `sessionID`, `pairIndex`, `messageID`, `contentHash`,
    /// `build` — замыкание, собирающее данные (вызывается только при
    /// промахе).
    /// Выход: `RenderedRowData`.
    /// Зависимости: `RenderedMessageCacheLogic`.
    @discardableResult
    /// - Input: `sessionID` — String, `pairIndex` — Int, `messageID` — String, `contentHash` — Int, `build` — () -> RenderedRowData
    /// - Output: RenderedRowData
    /// - What: Достать/собрать данные рендера строки. Если строка уже в кэше с тем же `contentHash` — возвращается из памяти (build не вызывается); иначе данные строятся замыканием и сохраняются. Вставка пары триггерит эвикцию по лимитам 100/500.
    /// - Dependencies: `RenderedRowData`, `RenderedMessageKey`, `RenderedMessageCacheLogic.insert`, `RenderedPairRecord`, `RenderedMessageCacheLogic.recordAccess`
    package func row(
        sessionID: String,
        pairIndex: Int,
        messageID: String,
        contentHash: Int,
        build: () -> RenderedRowData
    ) -> RenderedRowData {
        let key = RenderedMessageKey(sessionID: sessionID, pairIndex: pairIndex)

        // Вставляем пару только когда её ещё нет: для существующей пары
        // insert не имеет смысла (пара уже учтена в лимитах).
        if records[key] == nil {
            let (nextState, evicted) = RenderedMessageCacheLogic.insert(
                sessionID: sessionID,
                pairIndex: pairIndex,
                state: state
            )
            state = nextState
            // Вытесненные пары освобождаем из памяти.
            for victim in evicted {
                records.removeValue(forKey: victim)
                stats.evictions += 1
            }
            records[key] = RenderedPairRecord()
            stats.inserts += 1
        }

        // Любое обращение к чату делает его «свежим» (LRU): и попадание,
        // и промах, чтобы горячий чат не вытеснялся при глобальном
        // переполнении.
        state = RenderedMessageCacheLogic.recordAccess(
            sessionID: sessionID,
            state: state
        )

        guard var record = records[key] else { return build() }
        let rowKey = RenderedCacheID(messageID)
        if let existing = record.rows[rowKey], existing.contentHash == contentHash {
            stats.hits += 1
            return existing
        }
        let built = build()
        record.rows[rowKey] = built
        records[key] = record
        stats.misses += 1
        return built
    }

    /// - Input: сообщение строки, ключ пары, корень проекта и кэш путей окна.
    /// - Output: готовая строка; при попадании разбор markdown не запускается.
    /// - What: использует один корень для поиска и для построения строки.
    /// - Dependencies: `RenderedPairBuilder`, `row(sessionID:pairIndex:messageID:contentHash:build:)`.
    package func row(for message: Message, at key: RenderedMessageKey, projectRoot: String,
                     imagePaths: ChatImagePathExtractionCache) -> RenderedRowData {
        let hash = RenderedPairBuilder.contentHash(message: message, projectRoot: projectRoot)
        return row(sessionID: key.sessionID, pairIndex: key.pairIndex, messageID: message.id, contentHash: hash) {
            RenderedPairBuilder.buildRow(message: message, projectRoot: projectRoot, imagePaths: imagePaths, contentHash: hash)
        }
    }

    /// Достать запись пары целиком (для диагностики и тестов). Считает
    /// попадание/промах и отмечает обращение к чату (LRU).
    ///
    /// Вход: `key`.
    /// Выход: запись или nil.
    /// Зависимости: `RenderedMessageCacheLogic`.
    /// - Input: `key` — RenderedMessageKey
    /// - Output: RenderedPairRecord?
    /// - What: Достать запись пары целиком (для диагностики и тестов). Считает попадание/промах и отмечает обращение к чату (LRU).
    /// - Dependencies: `RenderedMessageKey`, `RenderedPairRecord`, `RenderedMessageCacheLogic.recordAccess`
    package func record(for key: RenderedMessageKey) -> RenderedPairRecord? {
        guard let value = records[key] else {
            stats.misses += 1
            return nil
        }
        stats.hits += 1
        state = RenderedMessageCacheLogic.recordAccess(
            sessionID: key.sessionID,
            state: state
        )
        return value
    }

    /// - Input: one exact chat ID and already-admitted exact derived row IDs.
    /// - Output: number of reconstructible rows removed from this store.
    /// - What: keeps sibling rows and does not refresh LRU or change counters.
    ///   Retires a pair only after its final row and exact state entry agree.
    ///   No canonical message, disk, tool, or model-context data is affected.
    /// - Dependencies: RenderedCacheID, RenderedMessageCacheLogic.removePair.
    package func removeReconstructibleRows(sessionID: String, messageIDs: Set<RenderedCacheID>) -> Int {
        guard !messageIDs.isEmpty else { return 0 }
        let keys = records.keys.filter { $0.sessionID.utf8.elementsEqual(sessionID.utf8) }
        var removed = 0
        for key in keys {
            guard var record = records[key] else { continue }
            let previousCount = record.rows.count
            for id in messageIDs {
                record.rows.removeValue(forKey: id)
            }
            let count = previousCount - record.rows.count
            guard count > 0 else { continue }
            if record.rows.isEmpty {
                let retirement = RenderedMessageCacheLogic.removePair(key: key, state: state)
                guard retirement.removed else { continue }
                state = retirement.state
                records.removeValue(forKey: key)
            } else {
                records[key] = record
            }
            removed += count
        }
        return removed
    }

    /// Удалить все записи чата (например, при удалении чата).
    ///
    /// Вход: `sessionID`.
    /// Выход: нет.
    /// Зависимости: `RenderedMessageCacheLogic`.
    /// - Input: `sessionID` — String
    /// - Output: нет
    /// - What: Удалить все записи чата (например, при удалении чата).
    /// - Dependencies: `RenderedMessageCacheLogic.removeChat`
    package func removeChat(sessionID: String) {
        let (nextState, removed) = RenderedMessageCacheLogic.removeChat(
            sessionID: sessionID,
            state: state
        )
        state = nextState
        for key in removed {
            records.removeValue(forKey: key)
        }
    }

    /// Полностью очистить кэш (тесты/выход).
    /// - Input: нет
    /// - Output: нет
    /// - What: Полностью очистить кэш (тесты/выход).
    /// - Dependencies: `RenderedCacheState`, `Stats`
    package func reset() {
        state = RenderedCacheState()
        records = [:]
        stats = Stats()
    }
}
