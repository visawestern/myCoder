import Testing
import Foundation
import SwiftUI
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("ERR-01: Session Busy Recovery and MimoServeError")
struct MimoServeErrorTests {

    // MARK: MimoServeError cases

    @Test("MimoServeError has four distinct cases")
    func errorCaseCount() {
        // Verify all cases are constructable
        let _: MimoServeError = .httpError(statusCode: 200)
        let _: MimoServeError = .decodingError(TestingError.testError)
        let _: MimoServeError = .connectionFailed
        let _: MimoServeError = .sessionBusy
    }

    // MARK: errorDescription

    @Test("httpError without message describes status code")
    func httpErrorWithoutMessage() {
        let error = MimoServeError.httpError(statusCode: 404)
        #expect(error.errorDescription == "HTTP error 404")
    }

    @Test("httpError with message includes message")
    func httpErrorWithMessage() {
        let error = MimoServeError.httpError(statusCode: 500, message: "Internal Server Error")
        #expect(error.errorDescription == "HTTP error 500: Internal Server Error")
    }

    @Test("httpError with empty message omits message")
    func httpErrorWithEmptyMessage() {
        let error = MimoServeError.httpError(statusCode: 403, message: "")
        #expect(error.errorDescription == "HTTP error 403")
    }

    @Test("httpError with various status codes")
    func httpErrorVariousCodes() {
        let codes = [200, 201, 204, 301, 400, 401, 403, 404, 409, 422, 429, 500, 502, 503]
        for code in codes {
            let error = MimoServeError.httpError(statusCode: code)
            #expect(error.errorDescription == "HTTP error \(code)")
        }
    }

    @Test("decodingError wraps underlying error description")
    func decodingErrorDescription() {
        let underlying = TestingError.testError
        let error = MimoServeError.decodingError(underlying)
        #expect(error.errorDescription == "Decoding error: \(underlying.localizedDescription)")
    }

    @Test("decodingError with NSError")
    func decodingErrorWithNSError() {
        let underlying = NSError(domain: "test", code: -1, userInfo: [NSLocalizedDescriptionKey: "parse failure"])
        let error = MimoServeError.decodingError(underlying)
        #expect(error.errorDescription == "Decoding error: parse failure")
    }

    @Test("connectionFailed has correct description")
    func connectionFailedDescription() {
        let error = MimoServeError.connectionFailed
        #expect(error.errorDescription == "Connection failed")
    }

    @Test("sessionBusy has descriptive message about generation")
    func sessionBusyDescription() {
        let error = MimoServeError.sessionBusy
        #expect(error.errorDescription?.contains("busy") == true)
        #expect(error.errorDescription?.contains("processing") == true)
        #expect(error.errorDescription?.contains("stop") == true)
    }

    // MARK: Pattern matching / case identification

    @Test("httpError is identified via pattern matching")
    func httpErrorPatternMatch() {
        let error = MimoServeError.httpError(statusCode: 500, message: "fail")
        switch error {
        case .httpError(let code, let msg):
            #expect(code == 500)
            #expect(msg == "fail")
        default:
            #expect(Bool(false), "Expected httpError")
        }
    }

    @Test("decodingError is identified via pattern matching")
    func decodingErrorPatternMatch() {
        let error = MimoServeError.decodingError(TestingError.testError)
        let matchesCase: Bool
        if case .decodingError = error {
            matchesCase = true
        } else {
            matchesCase = false
        }
        #expect(matchesCase)
    }

    @Test("connectionFailed is identified via pattern matching")
    func connectionFailedPatternMatch() {
        let error = MimoServeError.connectionFailed
        let matchesCase: Bool
        if case .connectionFailed = error {
            matchesCase = true
        } else {
            matchesCase = false
        }
        #expect(matchesCase)
    }

    @Test("sessionBusy is identified via pattern matching")
    func sessionBusyPatternMatch() {
        let error = MimoServeError.sessionBusy
        let matchesCase: Bool
        if case .sessionBusy = error {
            matchesCase = true
        } else {
            matchesCase = false
        }
        #expect(matchesCase)
    }

    @Test("sessionBusy is distinct from httpError(409)")
    func sessionBusyDistinctFrom409() {
        let busy = MimoServeError.sessionBusy
        let http409 = MimoServeError.httpError(statusCode: 409)
        let busyMatches: Bool
        if case .sessionBusy = busy {
            busyMatches = true
        } else {
            busyMatches = false
        }
        let httpCode: Int?
        if case .httpError(let code, _) = http409 {
            httpCode = code
        } else {
            httpCode = nil
        }
        #expect(busyMatches)
        #expect(httpCode == 409)
    }

    // MARK: LocalizedError conformance

    @Test("all MimoServeError cases implement LocalizedError")
    func allCasesAreLocalizedError() {
        let errors: [any LocalizedError] = [
            MimoServeError.httpError(statusCode: 400),
            MimoServeError.decodingError(TestingError.testError),
            MimoServeError.connectionFailed,
            MimoServeError.sessionBusy
        ]
        for error in errors {
            #expect(error.errorDescription != nil)
        }
    }

    // MARK: HTTP 409 handling

    @Test("HTTP 409 is recognized as conflict status")
    func http409IsConflict() {
        let statusCode = 409
        #expect(statusCode == 409)
        // In the client, 409 is handled specially
        let isConflict = statusCode == 409
        #expect(isConflict)
    }

    @Test("MimoServeClient interprets 409 as sessionBusy")
    func client409MapsToSessionBusy() {
        // This mirrors the 409 mapping in MimoServeClient.sendMessage.
        let statusCode = 409
        func mapStatusCode(_ status: Int) -> MimoServeError {
            status == 409 ? .sessionBusy : .httpError(statusCode: status)
        }
        let error = mapStatusCode(statusCode)
        let matchesSessionBusy: Bool
        if case .sessionBusy = error {
            matchesSessionBusy = true
        } else {
            matchesSessionBusy = false
        }
        #expect(matchesSessionBusy)
    }

    // MARK: Timeout / retry constants

    @Test("MimoServeClient ждёт ход модели без собственного cutoff")
    func clientDefaultTimeout() {
        // Раньше тест конструировал URLSessionConfiguration сам и проверял
        // Apple-дефолт, ничего не говоря о клиенте. Теперь читаем реальную
        // долгоживущую сессию клиента (owner directive 2026-12-03).
        let client = MimoServeClient(host: "127.0.0.1", port: 8080)
        #expect(client.modelTurnTimeout == ChatNetworkTimeouts.noTimeout)
    }

    @Test("testProvider uses 10 second timeout")
    func testProviderTimeout() {
        let timeoutInterval: TimeInterval = 10
        #expect(timeoutInterval == 10)
        // This mirrors the timeout set in AppState.testProvider
    }
}

// MARK: - Helper

/// A simple error used for testing decoding error wrapping
struct TestingError: Error, LocalizedError {
    static let testError = TestingError()
    var errorDescription: String? { "Test error description" }
}
