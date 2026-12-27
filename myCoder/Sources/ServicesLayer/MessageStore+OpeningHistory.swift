import Foundation

import MyCoderCore
import MyCoderStorage

/// Отображаемый хвост локальной базы при обновлении удалённой истории.
package struct CachedOpeningHistory: Sendable {
    let messages: [Message]
    let start: Int
    let previousUsers: Int
    let navigator: [UserMessageIndexEntry]

    /// - Input: мост истории и id сессии.
    /// - Output: последний сохранённый снимок либо nil при отсутствии сообщений.
    /// - What: читает lite-части отдельно от UI; ничего не чинит и не пишет в SQLite.
    /// - Dependencies: MessageHistoryBridging, ChatWindowLogic.
    package static func read(for sessionID: String, bridge: any MessageHistoryBridging) -> CachedOpeningHistory? {
        let messages = bridge.loadMessageTail(sessionId: sessionID, take: ChatWindowLogic.initialTail)
        guard !messages.isEmpty else { return nil }
        let start = max(0, bridge.messageCount(sessionId: sessionID) - messages.count)
        return CachedOpeningHistory(
            messages: messages, start: start,
            previousUsers: bridge.userMessageCountBefore(sessionId: sessionID, index: start),
            navigator: bridge.loadNavigatorIndex(sessionId: sessionID))
    }
}

/// Опоздавшая страница не может заменить сохранённый локальный снимок.
package enum CachedOpeningHistorySync {
    /// - Input: упорядоченные id в начале запроса, сейчас и в ответе сервера.
    /// - Output: количество согласованных строк в начале страницы, либо nil.
    /// - What: принимает только однозначный хвост с уникальными id после
    ///   совпадающей непрерывной границы; неизвестный порядок не угадывается.
    /// - Dependencies: Array, Set.
    package static func overlappingPrefixCount(
        original: [String], current: [String], remote: [String]
    ) -> Int? {
        guard original == current, let anchor = current.last,
              Set(current).count == current.count, Set(remote).count == remote.count,
              !remote.contains(where: \.isEmpty),
              let match = remote.firstIndex(of: anchor) else { return nil }
        let count = match + 1
        guard current.suffix(count).elementsEqual(remote.prefix(count)),
              Set(current).isDisjoint(with: remote.dropFirst(count)) else { return nil }
        return count
    }

    /// - Input: строки на старте синхронизации и сейчас.
    /// - Output: true, если их видимый текст и порядок не менялись локально.
    /// - What: гидрация изображений или тулов не считается редактированием текста.
    /// - Dependencies: textParts.
    package static func isUnedited(original: [Message], current: [Message]) -> Bool {
        original.elementsEqual(current) { before, now in
            before.id == now.id && before.content == now.content && before.reasoning == now.reasoning
                && before.reasoningSegments == now.reasoningSegments && before.isFinished == now.isFinished
                && textParts(before.parts, reasoning: false) == textParts(now.parts, reasoning: false)
                && textParts(before.parts, reasoning: true) == textParts(now.parts, reasoning: true)
        }
    }

    /// - Input: сохранённая строка и подтверждённая серверная строка с тем же id.
    /// - Output: точечные исправления текста/рассуждения либо nil.
    /// - What: пустой/укороченный набор частей не удаляет известные локальные части.
    ///   Копия наследует все поля, которые API истории не возвращает, включая
    ///   полноценные инструменты, изображения, вложения, метаданные и дату.
    /// - Dependencies: textParts, replaceTextParts.
    fileprivate static func correcting(_ local: Message, from response: MimoMessageResponse) -> Message? {
        guard response.info?.id == local.id, let remoteParts = response.parts else { return nil }
        switch (local.role, response.info?.role) {
        case (.user, "user"), (.assistant, "assistant"): break
        default: return nil
        }
        var result = local
        let text = remoteParts.compactMap { part -> String? in
            if case .text(let value) = part { return value }
            return nil
        }
        let reasoning = remoteParts.compactMap { part -> String? in
            if case .reasoning(let value) = part { return value }
            return nil
        }
        if replaceTextParts(&result.parts, with: text, reasoning: false) {
            result.content = text.last ?? local.content
        }
        if reasoning.count >= local.reasoningSegments.count,
           replaceTextParts(&result.parts, with: reasoning, reasoning: true) {
            result.reasoning = reasoning.last ?? local.reasoning
            if !local.reasoningSegments.isEmpty { result.reasoningSegments = reasoning }
        }
        guard !isUnedited(original: [local], current: [result]) else { return nil }
        return result
    }

    /// - Input: части строки и тип текста.
    /// - Output: блоки выбранного типа в их исходном порядке.
    /// - What: не загружает или не сравнивает тяжёлые служебные поля.
    /// - Dependencies: MessagePartContent.
    private static func textParts(_ parts: [MessagePartContent], reasoning: Bool) -> [String] {
        parts.compactMap { part in
            switch part {
            case .text(let value) where !reasoning, .reasoning(let value) where reasoning: return value
            default: return nil
            }
        }
    }

    /// - Input: видимые части, непустой серверный набор и его тип.
    /// - Output: true, если набор безопасно вставлен; остальные части не меняются.
    /// - What: неполный набор не обнуляет локальное знание; меняются только
    ///   соответствующие текстовые позиции, новые блоки идут после последней.
    /// - Dependencies: MessagePartContent.
    private static func replaceTextParts(_ parts: inout [MessagePartContent], with values: [String],
                                         reasoning: Bool) -> Bool {
        let slots = parts.indices.filter { index in
            switch parts[index] {
            case .text: return !reasoning
            case .reasoning: return reasoning
            default: return false
            }
        }
        guard !values.isEmpty, values.count >= slots.count,
              !values.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              zip(textParts(parts, reasoning: reasoning), values).allSatisfy({ old, new in
                  old == new || !old.hasPrefix(new)
              }) else { return false }
        for (slot, value) in zip(slots, values) {
            parts[slot] = reasoning ? .reasoning(value) : .text(value)
        }
        let added = values.dropFirst(slots.count).map { reasoning ? MessagePartContent.reasoning($0) : .text($0) }
        parts.insert(contentsOf: added, at: slots.last.map { $0 + 1 } ?? parts.endIndex)
        return true
    }
}

extension MessageStore: SessionHistoryOpeningFeed {
    package var hasOpeningHistoryRows: Bool { !messages.isEmpty }

    /// - Input: серверная страница, исходная лента и сессия текущего открытия.
    /// - Output: true при согласованной странице; база сообщений не меняется.
    /// - What: исправляет существующие строки по id, вставляет лишь однозначный
    ///   новый хвост. Любая несогласованность или локальная правка отменяет слияние.
    /// - Dependencies: CachedOpeningHistorySync, UserMessageIndexLogic, scheduleMarkdownPrewarm.
    @MainActor
    package func refreshCachedOpeningHistory(from remote: [MimoMessageResponse], original: [Message],
                                             sessionID: String) -> Bool {
        guard sessionID == currentSessionID, unacknowledgedHistoryIDs(sessionID: sessionID).isEmpty,
              var feed = feeds[sessionID], feed.detachedStreaming.isEmpty,
              !feed.hasNewerMessages, !feed.messages.contains(where: \.isStreaming),
              CachedOpeningHistorySync.isUnedited(original: original, current: feed.messages) else { return false }
        let remoteIDs = remote.compactMap { $0.info?.id }
        guard remoteIDs.count == remote.count,
              let overlap = CachedOpeningHistorySync.overlappingPrefixCount(
                original: original.map(\.id), current: feed.messages.map(\.id), remote: remoteIDs) else { return false }
        var changed: [Message] = []
        for (index, response) in zip(feed.messages.indices.suffix(overlap), remote.prefix(overlap)) {
            if let correction = CachedOpeningHistorySync.correcting(feed.messages[index], from: response) {
                feed.messages[index] = correction
                changed.append(correction)
            }
        }
        let appended = remote.dropFirst(overlap).map { Self.message(from: $0) }
        let hasMore = feed.hasMoreMessages || remote.count == ChatWindowLogic.initialTail
        if !appended.isEmpty { feed.windowStart = nil }
        guard !changed.isEmpty || !appended.isEmpty || hasMore != feed.hasMoreMessages else { return true }
        feed.messages.append(contentsOf: appended)
        // A changed remote-history projection is no longer the original local feed proof.
        feed.passiveLocalHistoryCompletion = nil
        feed.hasMoreMessages = hasMore
        feed.historyLimit = max(feed.messages.count, ChatWindowLogic.initialTail)
        feed.navigatorIndex = UserMessageIndexLogic.merging(messages: feed.messages, into: feed.navigatorIndex)
        objectWillChange.send()
        feeds[sessionID] = feed
        scheduleMarkdownPrewarm(for: changed + appended)
        return true
    }

    /// - Input: нет.
    /// - Output: предыдущая загрузка отменена, её id больше не принимается.
    /// - What: старый ответ не меняет ленту или индикатор нового открытия.
    /// - Dependencies: Task.
    @MainActor
    package func cancelOpeningHistory() {
        guard openingHistoryID != nil else { return }
        openingHistoryID = nil
        openingHistory?.cancel()
        openingHistory = nil
        loadingSessionID = nil
    }

    /// - Input: id текущей сессии, её локальный снимок.
    /// - Output: true, если сохранённый хвост стал видимым.
    /// - What: публикует только для пустой ленты; не замещает живой ответ,
    ///   который мог появиться, пока SQLite читался в фоне.
    /// - Dependencies: SessionFeed, UserMessageIndexLogic, scheduleMarkdownPrewarm.
    @MainActor
    @discardableResult
    package func displayCachedOpeningHistory(_ cached: CachedOpeningHistory, sessionID: String) -> Bool {
        guard sessionID == currentSessionID else { return false }
        var feed = feeds[sessionID] ?? SessionFeed()
        guard feed.messages.isEmpty, feed.detachedStreaming.isEmpty, !feed.hasNewerMessages else { return false }
        objectWillChange.send()
        feed.messages = cached.messages
        // This is a server opening's temporary projection, not a completed local opening.
        feed.passiveLocalHistoryCompletion = nil
        feed.windowStart = cached.start
        feed.hasMoreMessages = cached.start > 0
        feed.olderUserMessageCount = cached.previousUsers
        feed.navigatorIndex = UserMessageIndexLogic.merging(messages: cached.messages, into: cached.navigator)
        feeds[sessionID] = feed
        scheduleMarkdownPrewarm(for: cached.messages)
        return true
    }
}
