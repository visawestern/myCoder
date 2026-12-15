import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Round 97 error handling regressions")
struct ErrorHandlingRound97Tests {
    @Test("empty Serve response array becomes actionable empty-response failure")
    func emptyResponseArrayFailsClosed() {
        let message = ServeResponseFeedbackLogic.failureMessage(
            responseCount: 0,
            text: nil,
            reasoning: nil,
            hasToolActivity: false
        )
        #expect(message == ProviderResponseValidationLogic.emptyCompletionMessage)
    }

    @Test("raw Serve transport failure is classified as connection loss")
    func rawTransportFailureIsConnectionLoss() {
        #expect(ServeTransportFailureLogic.isConnectionFailure(URLError(.cannotConnectToHost)))
    }

    @Test("Serve disconnect state is route-scoped and does not poison direct routes")
    func disconnectClassificationIsRouteScoped() {
        let error = URLError(.networkConnectionLost)
        #expect(ServeTransportFailureLogic.shouldMarkServerDisconnected(isServeRoute: true, error: error))
        #expect(!ServeTransportFailureLogic.shouldMarkServerDisconnected(isServeRoute: false, error: error))
    }

    @Test("Stop (URLError.cancelled) — отмена, а не обрыв связи с Serve")
    func cancellationIsNotDisconnect() {
        // P4 (ревью 2026-12-13): Stop помечал Serve отключённым.
        #expect(ServeTransportFailureLogic.isCancellation(URLError(.cancelled)))
        #expect(ServeTransportFailureLogic.isCancellation(CancellationError()))
        #expect(!ServeTransportFailureLogic.isConnectionFailure(URLError(.cancelled)))
        #expect(!ServeTransportFailureLogic.shouldMarkServerDisconnected(isServeRoute: true, error: URLError(.cancelled)))
        #expect(!ServeTransportFailureLogic.isCancellation(URLError(.networkConnectionLost)))
    }
}
