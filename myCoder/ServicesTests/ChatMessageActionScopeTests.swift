import Foundation
import Testing
@testable import MyCoderServices

@Suite("Chat row actions stay in the originating window and chat")
struct ChatMessageActionScopeTests {
    @Test(arguments: [Notification.Name.editMessage, .resendMessage, .retryMessage])
    func duplicateMessageIDsDoNotCrossWindowsOrChatChanges(action: Notification.Name) throws {
        let windowA = UUID()
        let a = try #require(ChatMessageActionScope(windowID: windowA, sessionID: "same-chat"))
        let b = try #require(ChatMessageActionScope(windowID: UUID(), sessionID: "same-chat"))
        let later = try #require(ChatMessageActionScope(windowID: windowA, sessionID: "different-chat"))
        let aRequest = try #require(a.request(action, messageID: "same-message"))
        let bRequest = try #require(b.request(action, messageID: "same-message"))

        #expect(a.messageID(in: aRequest, expecting: action) == "same-message")
        #expect(b.messageID(in: aRequest, expecting: action) == nil)
        #expect(later.messageID(in: aRequest, expecting: action) == nil)
        #expect(b.messageID(in: bRequest, expecting: action) == "same-message")
        #expect(a.messageID(in: bRequest, expecting: action) == nil)
        let differentAction: Notification.Name = action == .editMessage ? .retryMessage : .editMessage
        #expect(a.messageID(in: aRequest, expecting: differentAction) == nil)
    }

    @Test func missingOwnerAndLegacyBroadcastAreRejected() throws {
        #expect(ChatMessageActionScope(windowID: nil, sessionID: "chat") == nil)
        #expect(ChatMessageActionScope(windowID: UUID(), sessionID: nil) == nil)
        #expect(ChatMessageActionScope(windowID: UUID(), sessionID: "") == nil)
        let owner = try #require(ChatMessageActionScope(windowID: UUID(), sessionID: "chat"))
        let broadcast = Notification(name: .editMessage, userInfo: ["messageId": "message"])
        #expect(owner.messageID(in: broadcast, expecting: .editMessage) == nil)
        #expect(owner.request(.editMessage, messageID: "") == nil)
        #expect(owner.request(Notification.Name("unrecognized"), messageID: "message") == nil)
    }
}
