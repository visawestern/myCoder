import Foundation
import Synchronization
import Testing
@testable import MyCoderServices

@Suite("Model parameters opens in the window and selection that requested it")
struct ModelParametersOpenScopeTests {
    private final class Recorder: Sendable {
        let opened = Mutex<[String]>([])
    }

    @Test func identicalChatAndModelInTwoWindowsStillOpensOnlyInOrigin() throws {
        let center = NotificationCenter()
        let owner = try #require(scope(window: UUID()))
        let neighbor = try #require(scope(window: UUID()))
        let recorder = Recorder()
        let first = observe(owner, label: "owner", center: center, recorder: recorder)
        let other = observe(neighbor, label: "neighbor", center: center, recorder: recorder)
        defer {
            center.removeObserver(first)
            center.removeObserver(other)
        }

        center.post(owner.request())
        #expect(recorder.opened.withLock { $0 } == ["owner"])

        center.removeObserver(first)
        center.post(owner.request())
        #expect(recorder.opened.withLock { $0 } == ["owner"])

        center.post(neighbor.request())
        #expect(recorder.opened.withLock { $0 } == ["owner", "neighbor"])
    }

    @Test func changedSelectionAndModelRejectTheAlreadyIssuedRequest() throws {
        let window = UUID()
        let original = try #require(scope(window: window, revision: 2))
        let request = original.request()
        let nextChat = try #require(scope(window: window, chat: "other", revision: 3))
        let returnedToChat = try #require(scope(window: window, revision: 4))
        let changedModel = try #require(scope(window: window, revision: 2, model: "other"))

        #expect(!nextChat.matches(request))
        #expect(!returnedToChat.matches(request))
        #expect(!changedModel.matches(request))
        #expect(original.matches(request))
    }

    @Test func unmountedUnscopedAndModelLessRequestsDoNotOpen() throws {
        #expect(scope(window: nil) == nil)
        #expect(scope(window: UUID(), model: nil) == nil)
        #expect(scope(window: UUID(), model: "") == nil)
        let owner = try #require(scope(window: UUID(), chat: nil))
        #expect(!owner.matches(Notification(name: .openModelParameters)))
        #expect(!owner.matches(Notification(name: .openModelParameters, userInfo: ["modelParametersScope": UUID()])))
        let request = owner.request()
        #expect(!owner.matches(Notification(name: .init("different"), userInfo: request.userInfo)))
        #expect(owner.matches(request))
    }

    private func scope(window: UUID?, chat: String? = "shared", revision: UInt64 = 0,
                       model: String? = "model") -> ModelParametersOpenScope? {
        ModelParametersOpenScope(windowID: window, sessionID: chat, selectionEpoch: revision, modelID: model)
    }

    private func observe(_ scope: ModelParametersOpenScope, label: String, center: NotificationCenter,
                         recorder: Recorder) -> any NSObjectProtocol {
        center.addObserver(forName: .openModelParameters, object: nil, queue: nil) { notice in
            guard scope.matches(notice) else { return }
            recorder.opened.withLock { $0.append(label) }
        }
    }
}
