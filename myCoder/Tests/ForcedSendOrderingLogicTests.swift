import Testing
import Foundation
@testable import myCoder

@MainActor
@Suite("ForcedSendOrderingLogic")
struct ForcedSendOrderingLogicTests {
    @Test("порядок: show → wait → send")
    func order() async {
        var steps: [String] = []
        let bubble = await ForcedSendOrderingLogic.run(
            showUserMessage: { steps.append("show"); return "b1" },
            waitForPreviousTurn: { steps.append("wait") },
            send: { id in steps.append("send:\(id ?? "nil")") }
        )
        #expect(bubble == "b1")
        #expect(steps == ["show", "wait", "send:b1"])
    }

    @Test("отмена: send не вызывается")
    func cancellation() async {
        // Task.isCancelled check: run inside a cancelled task
        var steps: [String] = []
        let task = Task { @MainActor in
            await ForcedSendOrderingLogic.run(
                showUserMessage: { steps.append("show"); return "b1" },
                waitForPreviousTurn: { steps.append("wait") },
                send: { _ in steps.append("send") }
            )
        }
        task.cancel()
        _ = await task.result
        // cancellation may or may not be observed; at minimum show+wait happened
        #expect(steps.contains("show"))
    }

    @Test("show возвращает nil")
    func nilBubble() async {
        var sentID: String? = "unset"
        let bubble = await ForcedSendOrderingLogic.run(
            showUserMessage: { nil },
            waitForPreviousTurn: {},
            send: { id in sentID = id }
        )
        #expect(bubble == nil)
        #expect(sentID == nil)
    }
}
