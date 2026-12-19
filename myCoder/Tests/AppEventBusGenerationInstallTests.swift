import Combine
import Foundation
import Observation
import Synchronization
import Testing
@testable import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("AppEventBus: observable generation owner")
struct AppEventBusGenerationInstallTests {
    @Test("Loading remains observable; cancelled clients stop and new clients do not replay")
    func ownerObservationAndCancellation() {
        let generation = GenerationState()
        let changes = Mutex(0)
        withObservationTracking {
            _ = generation.isLoading
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        var first: [Bool] = []
        let token = generation.loadingChanges.sink { first.append($0) }
        #expect(first.isEmpty)
        generation.isLoading = true
        generation.isLoading = true
        generation.isLoading = false
        #expect(changes.withLock { $0 } == 1)
        #expect(first == [true, false])

        token.cancel()
        generation.isLoading = true
        #expect(first == [true, false])
        var second: [Bool] = []
        let replacement = generation.loadingChanges.sink { second.append($0) }
        #expect(second.isEmpty)
        generation.isLoading = false
        #expect(second == [false])
        replacement.cancel()
    }

    @Test("Install seeds without events; fast transitions, question changes and owners stay distinct")
    func busWiring() async {
        let first = GenerationState()
        let other = GenerationState()
        first.isLoading = true
        let pending = PendingQuestionRequest(requestID: "qa", sessionID: "qa-session", questions: [])
        let questions = CurrentValueSubject<PendingQuestionRequest?, Never>(pending)
        let otherQuestions = CurrentValueSubject<PendingQuestionRequest?, Never>(nil)
        let bus = AppEventBus()
        let otherBus = AppEventBus()
        let notifications = NotificationCenter()
        bus.install(generation: first, initialQuestion: pending,
                    questions: questions.eraseToAnyPublisher(), notifications: notifications)
        // An installation attempt for another owner must not replace or duplicate the first.
        bus.install(generation: other, initialQuestion: nil,
                    questions: otherQuestions.eraseToAnyPublisher(), notifications: notifications)
        otherBus.install(generation: other, initialQuestion: nil,
                         questions: otherQuestions.eraseToAnyPublisher(), notifications: notifications)
        await drainMainQueue()
        #expect(bus.buffered(after: 0).isEmpty)
        #expect(otherBus.buffered(after: 0).isEmpty)

        other.isLoading = true
        otherQuestions.send(pending)
        first.isLoading = false
        first.isLoading = true
        first.isLoading = true
        first.isLoading = false
        questions.send(nil)
        await drainMainQueue()
        let firstEvents = bus.buffered(after: 0)
        #expect(firstEvents.map(\.type) == [
            "generation.stopped", "generation.started", "generation.stopped", "question.resolved",
        ])
        #expect(firstEvents.prefix(3).compactMap { $0.payload["isLoading"] as? Bool } == [false, true, false])
        #expect(firstEvents.last?.payload["requestId"] as? String == "qa")
        #expect(otherBus.buffered(after: 0).map(\.type) == ["generation.started", "question.pending"])
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
