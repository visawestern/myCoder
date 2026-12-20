import Foundation
import Testing
@testable import MyCoderServices
import MyCoderTestSupport

@Suite("Chat export stays in its requesting window and chat")
struct ChatExportScopeTests {
    @Test("A second panel showing the same chat never copies or saves")
    func sameChatInTwoWindows() throws {
        let first = try #require(ChatExportScope(windowID: UUID(), sessionID: "chat"))
        let second = try #require(ChatExportScope(windowID: UUID(), sessionID: "chat"))
        let bus = NotificationCenter()
        let firstOutput = SendableBox<[ChatExportVariant]>([])
        let secondOutput = SendableBox<[ChatExportVariant]>([])
        let observers = [(first, firstOutput), (second, secondOutput)].map { scope, output in
            bus.addObserver(forName: .exportChat, object: nil, queue: nil) { note in
                guard let variant = scope.variant(for: note) else { return }
                output.mutate { $0.append(variant) }
            }
        }
        defer { observers.forEach(bus.removeObserver) }

        bus.post(second.request(.copyFullJSON))
        bus.post(first.request(.saveJSON))
        bus.post(second.request(.copyResults))
        #expect(firstOutput.value == [.saveJSON])
        #expect(secondOutput.value == [.copyFullJSON, .copyResults])
    }

    @Test("A delayed menu choice, unknown scope or invalid variant cannot select another chat")
    func rejectsWrongOrInvalidRequest() throws {
        let window = UUID()
        let original = try #require(ChatExportScope(windowID: window, sessionID: "old"))
        let current = try #require(ChatExportScope(windowID: window, sessionID: "new"))
        let old = original.request(.saveJSON)
        #expect(original.variant(for: old) == .saveJSON)
        #expect(current.variant(for: old) == nil)
        #expect(original.variant(for: Notification(name: .exportChat, userInfo: ["variant": "saveJSON"])) == nil)
        #expect(original.variant(for: Notification(name: .exportChat, userInfo: ["scope": original])) == nil)
        #expect(ChatExportScope(windowID: nil, sessionID: "old") == nil)
        #expect(ChatExportScope(windowID: window, sessionID: nil) == nil)
        #expect(ChatExportScope(windowID: window, sessionID: "") == nil)
    }

    @Test("A copy indication only belongs to the requester, never a different recipient or route")
    func copyOutcomeIsScoped() throws {
        let window = UUID()
        let first = try #require(ChatExportScope(windowID: window, sessionID: "first"))
        let next = try #require(ChatExportScope(windowID: window, sessionID: "next"))
        let other = try #require(ChatExportScope(windowID: UUID(), sessionID: "first"))
        for succeeded in [true, false] {
            let receipt = first.copyOutcome(succeeded: succeeded)
            #expect(receipt.name == (succeeded ? .copyEntireChatCompleted : .copyEntireChatUnavailable))
            #expect(first.matches(receipt))
            #expect(!other.matches(receipt))
            #expect(!next.matches(receipt))
            #expect(first.variant(for: receipt) == nil)
        }
    }
}
