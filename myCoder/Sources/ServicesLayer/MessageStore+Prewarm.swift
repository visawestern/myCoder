import Foundation

import MyCoderCore
import MyCoderStorage
/// Параллельный преварм строк рендера (S1f), вынесен из MessageStore.swift
/// ради лимита файла (600 строк, coding-standards).
extension MessageStore {

    /// - Input: `messages` — загруженное окно, `projectRoot` — корень проекта.
    /// - Output: нет.
    /// - What: строит RenderedRowData вне главного потока и сеет кэш рендера,
    ///   чтобы строки при скролле/открытии не разбирались на главном потоке.
    /// - Dependencies: `prewarmRenderedRows`, `seedRenderedRows`.
    package func scheduleRenderedPrewarm(messages: [Message], projectRoot: String?) {
        renderedPrewarmTask?.cancel()
        let sessionID = currentSessionID
        renderedPrewarmTask = Task.detached(priority: .utility) { [weak self] in
            // Строка ленты считает хэш с корнем-строкой ("" без проекта):
            // с nil хэш не совпадал и засев молча пропускал все строки.
            let rows = MessageStore.prewarmRenderedRows(
                messages: messages,
                projectRoot: projectRoot ?? "")
            guard !Task.isCancelled, let self, let sessionID else { return }
            await MainActor.run {
                self.seedRenderedRows(rows, feedMessages: messages, sessionId: sessionID)
            }
        }
    }

    /// Корень проекта для ключа кэша markdown — так же, как его передаёт
    /// строка ленты (`MessageRowView`: пустой корень → nil). Иначе засев
    /// с "" и показ с nil дают разные ключи и прогрев пропадает.
    ///
    /// - Input: корень профиля прогрева.
    /// - Output: nil для пустого или отсутствующего корня, иначе корень.
    /// - What: нормализация ключа кэша.
    /// - Dependencies: нет.
    package nonisolated static func markdownCacheRoot(_ root: String?) -> String? {
        guard let root, !root.isEmpty else { return nil }
        return root
    }

    /// - Input: загруженные сообщения и корень проекта.
    /// - Output: готовые данные рендера по id сообщений (только нестримящие, хвост окна).
    /// - What: чистая параллельная подготовка строк: `RenderedPairBuilder.buildRow`
    ///   вне главного потока; вызывающий сеет результат в кэш рендера.
    /// - Dependencies: `RenderedPairBuilder`, `RenderedMessageCacheLogic`.
    package nonisolated static func prewarmRenderedRows(
        messages: [Message], projectRoot: String?
    ) -> [String: RenderedRowData] {
        var rows: [String: RenderedRowData] = [:]
        for message in messages.suffix(120)
        where RenderedMessageCacheLogic.shouldCache(isStreaming: message.isStreaming) {
            rows[message.id] = RenderedPairBuilder.buildRow(
                message: message,
                projectRoot: projectRoot
            )
        }
        return rows
    }
}
