import Foundation

import MyCoderCore
import MyCoderStorage
/// Параллельный преварм строк рендера (S1f), вынесен из MessageStore.swift
/// ради лимита файла (600 строк, coding-standards).
extension MessageStore {
    package struct PreparedRenderedSeed: Sendable {
        package let messageID: String
        package let pairKey: Int
        package let row: RenderedRowData
    }

    /// - Input: `messages` — загруженное окно, `projectRoot` — корень проекта.
    /// - Output: нет.
    /// - What: строит RenderedRowData вне главного потока и сеет кэш рендера,
    ///   чтобы строки при скролле/открытии не разбирались на главном потоке.
    /// - Dependencies: `prepareRenderedSeeds`, `RenderedMessageStore`.
    package func scheduleRenderedPrewarm(messages: [Message], projectRoot: String?) {
        renderedPrewarmTask?.cancel()
        guard let sessionID = currentSessionID else { return }
        let visitID = partsHydrationVisitID
        // MessageRow hashes an empty root string, not nil, without a project.
        let root = projectRoot ?? ""
        renderedPrewarmTask = Task.detached(priority: .utility) { [weak self] in
            let seeds = MessageStore.prepareRenderedSeeds(messages: messages, projectRoot: root)
            guard !Task.isCancelled, !seeds.isEmpty, let self else { return }
            await MainActor.run {
                guard !Task.isCancelled, self.currentSessionID == sessionID,
                      self.partsHydrationVisitID == visitID, (self.markdownPrewarmProjectRoot ?? "") == root,
                      let cache = self.renderedRows else { return }
                for seed in seeds {
                    cache.row(sessionID: sessionID, pairIndex: seed.pairKey, messageID: seed.messageID,
                              contentHash: seed.row.contentHash) { seed.row }
                }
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

    /// - Input: one immutable feed in display order and the current render root.
    /// - Output: seeds in the same order as the passive feed, suitable for the window cache.
    /// - What: checks the original 120-row candidate set against canonical display identity
    ///   before parsing, so folded or filtered source rows do not do useless work.
    /// - Dependencies: MessageDisplayLogic, ChatPairIndexLogic, RenderedPairBuilder.
    package nonisolated static func prepareRenderedSeeds(
        messages: [Message], projectRoot: String
    ) -> [PreparedRenderedSeed] {
        var candidates: [String: Message] = [:]
        for message in messages.suffix(120)
        where RenderedMessageCacheLogic.shouldCache(isStreaming: message.isStreaming) {
            candidates[message.id] = message
        }
        guard !Task.isCancelled, !candidates.isEmpty else { return [] }

        let displayed = MessageDisplayLogic.messagesForDisplay(messages)
        let keys = ChatPairIndexLogic.prewarmPairKeys(for: displayed, candidateIDs: candidates.keys)
        var seeds: [PreparedRenderedSeed] = []
        seeds.reserveCapacity(candidates.count)
        for message in displayed {
            guard let candidate = candidates[message.id], let key = keys[message.id],
                  RenderedMessageCacheLogic.shouldCache(isStreaming: message.isStreaming) else { continue }
            guard !Task.isCancelled else { return [] }
            let hash = RenderedPairBuilder.contentHash(message: candidate, projectRoot: projectRoot)
            guard hash == RenderedPairBuilder.contentHash(message: message, projectRoot: projectRoot) else { continue }
            let row = RenderedPairBuilder.buildRow(
                message: candidate, projectRoot: projectRoot, imagePaths: nil, contentHash: hash
            )
            seeds.append(PreparedRenderedSeed(messageID: message.id, pairKey: key, row: row))
        }
        return seeds
    }
}
