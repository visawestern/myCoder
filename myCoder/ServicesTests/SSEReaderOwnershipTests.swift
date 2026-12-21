import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("SSE reader callbacks retain their generation")
struct SSEReaderOwnershipTests {
    @Test func lateFrameCannotBorrowReplacementHandlerInSameSession() {
        let client = SSEClient()
        let phases = TurnPhaseCenter()
        let first = phases.begin(sessionID: "same-chat", assistantID: "same-answer")
        var seen: [String] = []
        let oldDelivery = client.beginReaderDelivery { type, payload in
            guard phases.isActive(first), payload["properties"]?["sessionID"] == "same-chat" else { return }
            seen.append("old:\(type)")
        }

        oldDelivery(frame("message.part.delta"))
        let second = phases.begin(sessionID: "same-chat", assistantID: "same-answer")
        let receive: SSEClient.EventHandler = { type, payload in
            guard phases.isActive(second), payload["properties"]?["sessionID"] == "same-chat" else { return }
            seen.append("new:\(type)")
        }
        client.onEvent = receive
        let newDelivery = client.beginReaderDelivery(onEvent: receive)
        oldDelivery(frame("session.idle"))
        newDelivery(frame("question.asked"))
        client.onEvent = { _, _ in Issue.record("Active reader must retain its original handler") }
        newDelivery(frame("message.part.delta"))

        #expect(seen == ["old:message.part.delta", "new:question.asked", "new:message.part.delta"])
    }

    @Test func disconnectRevokesQueuedDeliveryWithoutSpendingTheNextReader() {
        let client = SSEClient()
        var seen: [String] = []
        let oldDelivery = client.beginReaderDelivery { type, _ in seen.append("old:\(type)") }
        client.disconnect()

        oldDelivery(frame("session.idle"))
        let newDelivery = client.beginReaderDelivery { type, _ in seen.append("new:\(type)") }
        oldDelivery(frame("session.idle"))
        newDelivery(frame("question.replied"))

        #expect(seen == ["new:question.replied"])
    }

    private func frame(_ type: String) -> String {
        #"{"payload":{"type":"\#(type)","properties":{"sessionID":"same-chat"}}}"#
    }
}
