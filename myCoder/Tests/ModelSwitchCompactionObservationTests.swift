import Observation
import Synchronization
import Testing
@testable import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Наблюдаемое состояние сжатия при смене модели")
struct ModelSwitchCompactionObservationTests {
    @Test("Читатель получает создание уведомления и изменение его фазы")
    func noticesInvalidateTheirReadersOnly() {
        // Use the actual state owner without AppState's eager standard-settings
        // load, a database, or any UI/network startup.
        let generation = GenerationState()
        let changes = Mutex(0)
        let initial = withObservationTracking {
            generation.modelSwitchCompactionNotice
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        #expect(initial == nil)

        generation.isLoading = true
        #expect(changes.withLock { $0 } == 0)

        let notice = ModelSwitchCompactionNotice(
            previousModel: "fixture-large", newModel: "fixture-small",
            usedTokens: 90_000, limitTokens: 32_000, phase: .pending,
            alternatives: [], summaryMessageID: nil, noticeMessageID: nil,
            error: nil, sessionID: "fixture-chat"
        )
        generation.modelSwitchCompactionNotice = notice
        #expect(generation.modelSwitchCompactionNotice == notice)
        #expect(changes.withLock { $0 } == 1)

        let previousPhase = withObservationTracking {
            generation.modelSwitchCompactionNotice?.phase
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        #expect(previousPhase == .pending)

        generation.modelSwitchCompactionNotice?.phase = .running
        #expect(generation.modelSwitchCompactionNotice?.phase == .running)
        #expect(changes.withLock { $0 } == 2)
    }
}
