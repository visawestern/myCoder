import Foundation
import MyCoderCore

private enum MessageUpdateSlot {
    case rendered(Int)
    case detached(Int)

    var isDetached: Bool {
        if case .detached = self { return true }
        return false
    }
}

private struct MessageUpdateOrigin {
    let sessionID: String
    let slot: MessageUpdateSlot
    let id: String
    let timestamp: Date
    let role: MessageRole
    let wasStreaming: Bool

    init(sessionID: String, slot: MessageUpdateSlot, message: Message) {
        self.sessionID = sessionID
        self.slot = slot
        id = message.id
        timestamp = message.timestamp
        role = message.role
        wasStreaming = message.isStreaming
    }
}

extension MessageStore {
    /// - Input: the requested message ID and its mutation.
    /// - Output: no result; only the same row in the original chat is updated or queued.
    /// - What: keeps the original publication schedule, but discards offsets invalidated by synchronous observers.
    /// - Dependencies: `publishChange`, `findCurrentMessageUpdate`, `StreamingMessageWriter`.
    package func update(id: String, mutate: (inout Message) -> Void) {
        guard let origin = captureMessageUpdate(id: id) else { return }
        let notifiedSynchronously: Bool
        if origin.sessionID != visibleKey {
            notifiedSynchronously = false
        } else if origin.slot.isDetached {
            objectWillChange.send()
            notifiedSynchronously = true
        } else {
            notifiedSynchronously = publishChange(coalescing: origin.wasStreaming)
        }

        // A synchronous subscriber can move, remove or replace the row.
        // Background and coalesced/deferred updates keep the indexed path.
        guard let slot = notifiedSynchronously ? findCurrentMessageUpdate(origin) : origin.slot else { return }
        let updated: Message
        let key = origin.sessionID
        switch slot {
        case .rendered(let index):
            mutate(&feeds[key]!.messages[index])
            updated = feeds[key]!.messages[index]
        case .detached(let index):
            mutate(&feeds[key]!.detachedStreaming[index])
            updated = feeds[key]!.detachedStreaming[index]
        }
        if !key.isEmpty { streamingWriter.note(updated, sessionID: key) }
        if origin.slot.isDetached || slot.isDetached || origin.wasStreaming != updated.isStreaming {
            refreshStreamingSessions()
        }
    }

    /// - Input: message ID before publishing any changes.
    /// - Output: the existing row's chat, lane, and immutable identity, if present.
    /// - What: uses the existing visible/background search before trying the detached streams.
    /// - Dependencies: `locateFeedMessage`, `feeds`.
    private func captureMessageUpdate(id: String) -> MessageUpdateOrigin? {
        if let (key, index) = locateFeedMessage(id: id), let message = feeds[key]?.messages[index] {
            return MessageUpdateOrigin(sessionID: key, slot: .rendered(index), message: message)
        }
        for (key, feed) in feeds {
            if let index = feed.detachedStreaming.firstIndex(where: { $0.id == id }) {
                return MessageUpdateOrigin(sessionID: key, slot: .detached(index), message: feed.detachedStreaming[index])
            }
        }
        return nil
    }

    /// - Input: the row identity from before notification.
    /// - Output: a unique matching slot in its original chat, even after a lane move.
    /// - What: reads only the captured chat and rejects ambiguous matches.
    ///   This is logical identity, not an incarnation token: recreation with the identical tuple is indistinguishable.
    /// - Dependencies: `feeds`, `MessageUpdateOrigin`.
    private func findCurrentMessageUpdate(_ origin: MessageUpdateOrigin) -> MessageUpdateSlot? {
        guard let feed = feeds[origin.sessionID] else { return nil }
        var match: MessageUpdateSlot?
        for (index, message) in feed.messages.enumerated() where message.id == origin.id {
            guard match == nil, message.timestamp == origin.timestamp, message.role == origin.role else { return nil }
            match = .rendered(index)
        }
        for (index, message) in feed.detachedStreaming.enumerated() where message.id == origin.id {
            guard match == nil, message.timestamp == origin.timestamp, message.role == origin.role else { return nil }
            match = .detached(index)
        }
        return match
    }
}
