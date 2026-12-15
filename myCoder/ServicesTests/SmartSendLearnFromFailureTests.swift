import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие SmartSend.learnFromFailure — классификация ошибок по тексту.
@MainActor
@Suite("SmartSend.learnFromFailure — обучение на ошибках")
struct SmartSendLearnFromFailureTests {

    private func endpoint() -> ChatAPIEndpoint {
        ChatAPIEndpoint(url: "https://api.example.com/chat", method: "POST",
                        headers: ["Content-Type": "application/json"],
                        bodyTemplate: #"{"message":"{{message}}"}"#,
                        isStreaming: false, contentType: "application/json",
                        authLocation: nil, authToken: nil)
    }

    private func attempt(error: String?) -> SendAttempt {
        SendAttempt(method: "directAPI", success: false, duration: 1,
                    error: error, response: nil, confidence: 0)
    }

    @Test("learnFromFailure: без ошибки → nil")
    func noError() {
        #expect(SmartSend.learnFromFailure(attempt: attempt(error: nil), endpoint: endpoint()) == nil)
    }

    @Test("learnFromFailure: 401/unauthorized → токен")
    func unauthorized() {
        let u = SmartSend.learnFromFailure(attempt: attempt(error: "HTTP 401 Unauthorized"), endpoint: endpoint())
        #expect(u?.reason.contains("Token expired") == true)
        #expect(u?.confidence == 0.8)
    }

    @Test("learnFromFailure: 403/forbidden → CSRF")
    func forbidden() {
        let u = SmartSend.learnFromFailure(attempt: attempt(error: "403 Forbidden"), endpoint: endpoint())
        #expect(u?.reason == "CSRF token expired")
        #expect(u?.confidence == 0.7)
    }

    @Test("learnFromFailure: 429/too many requests → лимит")
    func rateLimited() {
        let u = SmartSend.learnFromFailure(attempt: attempt(error: "HTTP 429 Too Many Requests"), endpoint: endpoint())
        #expect(u?.reason == "Rate limited - add delay")
        #expect(u?.confidence == 0.9)
    }

    @Test("learnFromFailure: 404/not found → эндпоинт изменился")
    func notFound() {
        let u = SmartSend.learnFromFailure(attempt: attempt(error: "404 Not Found"), endpoint: endpoint())
        #expect(u?.reason == "Endpoint changed")
        #expect(u?.confidence == 0.6)
    }

    @Test("learnFromFailure: 500/internal server error → серверный сбой")
    func serverError() {
        let u = SmartSend.learnFromFailure(attempt: attempt(error: "HTTP 500 Internal Server Error"), endpoint: endpoint())
        #expect(u?.reason == "Server error - try different endpoint")
        #expect(u?.confidence == 0.5)
    }

    @Test("learnFromFailure: network/timeout → сеть")
    func network() {
        let u = SmartSend.learnFromFailure(attempt: attempt(error: "network unreachable"), endpoint: endpoint())
        #expect(u?.reason == "Network error - check connectivity")
        #expect(u?.confidence == 0.4)
        let t = SmartSend.learnFromFailure(attempt: attempt(error: "connection timeout"), endpoint: endpoint())
        #expect(t != nil)
    }

    @Test("learnFromFailure: неизвестная ошибка → nil")
    func unknown() {
        #expect(SmartSend.learnFromFailure(attempt: attempt(error: "weird error"), endpoint: endpoint()) == nil)
    }
}
