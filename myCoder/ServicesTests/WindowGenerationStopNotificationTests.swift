import Foundation
import Synchronization
import Testing
@testable import MyCoderServices

@Suite("Generation Stop respects mounted window ownership")
struct WindowGenerationStopNotificationTests {
    private final class Owner: Sendable {
        let chatID: String
        init(chatID: String) { self.chatID = chatID }
    }

    @Test func sameChatInTwoWindowsStopsOnlyTheTargetUntilExplicitQuit() {
        let a = Owner(chatID: "same-chat")
        let b = Owner(chatID: "same-chat")
        #expect(a.chatID == b.chatID)
        let center = NotificationCenter()
        let deliveries = Mutex<[String]>([])
        let observer = center.addObserver(forName: nil, object: nil, queue: nil) { note in
            let first = WindowGenerationStopNotification.reaches(note, owner: a)
            let second = WindowGenerationStopNotification.reaches(note, owner: b)
            deliveries.withLock { values in
                if first { values.append("A") }
                if second { values.append("B") }
            }
        }
        defer { center.removeObserver(observer) }

        WindowGenerationStopNotification.post(to: a, center: center)
        #expect(deliveries.withLock { $0 } == ["A"])
        WindowGenerationStopNotification.post(to: b, center: center)
        #expect(deliveries.withLock { $0 } == ["A", "B"])

        center.post(name: WindowGenerationStopNotification.name, object: nil)
        center.post(name: WindowGenerationStopNotification.name, object: "same-chat")
        center.post(name: .stopGeneration, object: a)
        #expect(deliveries.withLock { $0 } == ["A", "B"])

        center.post(name: .stopGeneration, object: nil)
        #expect(deliveries.withLock { $0 } == ["A", "B", "A", "B"])
    }
}
