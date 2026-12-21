import Foundation
import Testing
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
import MyCoderUI

@MainActor
@Suite("Retry status follows the exact ending generation")
struct AppGenerationRetryCleanupTests {
    @Test(arguments: [false, true])
    func endingTurnClearsOnlyItsOwnRetryStatus(replaceDuringFinish: Bool) {
        let defaults = TestDefaults("retry-cleanup-owner")
        let app = AppState(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()),
                           environment: AppEnvironment(internalModelDefaults: defaults))
        let phases = app.environment.turnPhases
        let chat = "synthetic-retry-chat"
        let status = app.environment.console.store
        let old = app.beginGeneration(sessionID: chat, assistantID: "same")
        status.setStatus(sessionID: chat, "old retry")
        var successor: TurnPhaseCenter.Turn?
        if replaceDuringFinish {
            let observing = phases.observeTerminal(for: old) { _ in
                successor = app.beginGeneration(sessionID: chat, assistantID: "same")
                status.setStatus(sessionID: chat, "new retry")
            }
            #expect(observing)
        }

        // The terminal phase was observed, but a replaced attempt no longer
        // authorizes the caller to write to the shared assistant row.
        #expect(app.endGeneration(old) == !replaceDuringFinish)
        #expect(status.status(sessionID: chat) == (replaceDuringFinish ? "new retry" : nil))
        #expect(!phases.isActive(old))
        if let successor {
            #expect(phases.isActive(successor))
        } else {
            #expect(!replaceDuringFinish)
        }
    }
}
