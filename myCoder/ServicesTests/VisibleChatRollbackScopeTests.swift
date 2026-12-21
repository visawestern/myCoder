import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices

/// Private in-memory notifications only. Acceptance recorded below is not execution.
@MainActor
struct VisibleChatRollbackScopeTests {
    @MainActor
    private final class Recorder {
        var accepted: [String] = []
    }

    @Test func onlyOriginReceivesRollbackEvenWhenBothWindowsShowTheSameChat() throws {
        let center = NotificationCenter()
        let windowA = UUID()
        let owner = try #require(ChatMessageActionScope(windowID: windowA, sessionID: "chat-one"))
        let other = try #require(ChatMessageActionScope(windowID: UUID(), sessionID: "chat-one"))
        let movedToDifferentChat = try #require(
            ChatMessageActionScope(windowID: windowA, sessionID: "chat-two"))
        let first = Recorder()
        let second = Recorder()
        let stale = Recorder()

        let firstToken = record(center, owner: owner, recorder: first)
        let secondToken = record(center, owner: other, recorder: second)
        let staleToken = record(center, owner: movedToDifferentChat, recorder: stale)
        defer {
            for token in [firstToken, secondToken, staleToken] { center.removeObserver(token) }
        }

        let payload = try #require(owner.request(.visibleChatRollbackRequested, messageID: "message"))
        center.post(payload)
        #expect(first.accepted == ["chat-one/message"])
        #expect(second.accepted.isEmpty)
        #expect(stale.accepted.isEmpty)

        center.removeObserver(firstToken)
        center.post(payload)
        #expect(first.accepted == ["chat-one/message"])
        #expect(second.accepted.isEmpty)
        #expect(stale.accepted.isEmpty)
    }

    @Test func legacyAndMissingScopeAreNotVisibleRollbackRequests() throws {
        let owner = try #require(ChatMessageActionScope(windowID: UUID(), sessionID: "captured-chat"))
        let legacy = Notification(name: .rollbackRequested, userInfo: ["messageId": "message"])
        #expect(owner.visibleRollbackTarget(in: legacy) == nil)
        #expect(owner.request(.rollbackRequested, messageID: "message") == nil)
        let unscoped = Notification(name: .visibleChatRollbackRequested, userInfo: ["messageId": "message"])
        #expect(owner.visibleRollbackTarget(in: unscoped) == nil)
        #expect(owner.request(.visibleChatRollbackRequested, messageID: "") == nil)

        let scoped = try #require(owner.request(.visibleChatRollbackRequested, messageID: "message"))
        var unexpectedLegacyFields = scoped.userInfo ?? [:]
        unexpectedLegacyFields["chatId"] = "foreign-chat"
        let targeted = Notification(name: scoped.name, userInfo: unexpectedLegacyFields)
        #expect(owner.visibleRollbackTarget(in: targeted)?.sessionID == "captured-chat")
    }

    private func record(_ center: NotificationCenter, owner: ChatMessageActionScope,
                        recorder: Recorder) -> any NSObjectProtocol {
        center.addObserver(forName: .visibleChatRollbackRequested, object: nil, queue: nil) { notification in
            guard let target = owner.visibleRollbackTarget(in: notification) else { return }
            MainActor.assumeIsolated {
                recorder.accepted.append(target.sessionID + "/" + target.messageID)
            }
        }
    }
}
