import Foundation
import Synchronization
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Server health results belong to the requesting connection", .serialized)
struct AppStateServeHealthOwnershipTests {
    private final class HealthRoute: Sendable {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let catalogueStarted = DispatchSemaphore(value: 0)
        let releaseCatalogue = DispatchSemaphore(value: 0)
        let paths = Mutex<[String]>([])
        let fails: Bool
        let holdCatalogue: Bool
        init(fails: Bool, holdCatalogue: Bool) {
            self.fails = fails
            self.holdCatalogue = holdCatalogue
        }
    }

    private final class HealthProtocol: URLProtocol {
        static let routes = Mutex<[String: HealthRoute]>([:])

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let host = url.host, request.httpMethod == "GET",
                  let route = Self.routes.withLock({ $0[host] }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            route.paths.withLock { $0.append(url.path) }
            let body: String
            switch url.path {
            case "/global/health":
                route.started.signal()
                guard route.release.wait(timeout: .now() + 6) == .success else {
                    client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                    return
                }
                if route.fails {
                    client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                    return
                }
                body = #"{"healthy":true,"version":"fixture"}"#
            case "/config/providers":
                if route.holdCatalogue {
                    route.catalogueStarted.signal()
                    guard route.releaseCatalogue.wait(timeout: .now() + 6) == .success else {
                        client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                        return
                    }
                }
                body = #"{"providers":[]}"#
            case "/global/config": body = "{}"
            default:
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "application/json"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    enum Change: CaseIterable, Sendable {
        case unchanged, manualReplacement, failedManualReplacement, stoppedManual, startupReplacement
        case replacementDuringCatalogue
    }

    @Test("A finished health request cannot restore or clear another connection", arguments: Change.allCases)
    func healthCompletionFollowsItsOwner(change: Change) async throws {
        let host = "health-owner-\(UUID().uuidString.lowercased()).invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HealthProtocol.self]
        let session = URLSession(configuration: configuration)
        let route = HealthRoute(fails: change == .failedManualReplacement,
                                holdCatalogue: change == .replacementDuringCatalogue)
        _ = HealthProtocol.routes.withLock { $0.updateValue(route, forKey: host) }
        defer {
            route.release.signal()
            route.releaseCatalogue.signal()
            session.invalidateAndCancel()
            _ = HealthProtocol.routes.withLock { $0.removeValue(forKey: host) }
        }

        let defaults = TestDefaults("health-owner")
        let state = AppState(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        if change == .startupReplacement {
            let client = MimoServeClient(host: host, port: 19_397, session: session)
            state.mimoClient = client
            state.serverConnectionManager = MimoServeConnectionManager(client: client)
            defaults.set(true, forKey: "com.mycoder.serverConnectionEnabled")
        }
        let request = Task { @MainActor in
            if change == .startupReplacement {
                await state.connectToServer()
            } else {
                await state.connectToServeUsingSession(hostname: host, port: 19_397, session: session)
            }
        }
        try await waitForRequest(route.started)
        if change == .replacementDuringCatalogue {
            route.release.signal()
            try await waitForRequest(route.catalogueStarted)
        }

        let expectedConnected: Bool
        switch change {
        case .unchanged:
            expectedConnected = true
        case .manualReplacement, .startupReplacement, .failedManualReplacement, .replacementDuringCatalogue:
            state.mimoClient = MimoServeClient(host: host, port: 19_397, session: session)
            // Stop an old failure from clearing B and an old success from marking B ready.
            expectedConnected = change == .failedManualReplacement || change == .replacementDuringCatalogue
            state.serverConnected = expectedConnected
        case .stoppedManual:
            state.stopServe()
            let stopDeadline = ContinuousClock.now + .seconds(2)
            while AppState.serverConnectionEnabled(defaults: defaults), ContinuousClock.now < stopDeadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(!AppState.serverConnectionEnabled(defaults: defaults), "Stop did not revoke opt-in")
            expectedConnected = false
        }
        let notifications = state.notificationService.notifications.count
        route.release.signal()
        route.releaseCatalogue.signal()
        await request.value

        var expectedPaths = ["/global/health"]
        if change == .unchanged || change == .replacementDuringCatalogue { expectedPaths.append("/config/providers") }
        if change == .unchanged { expectedPaths.append("/global/config") }
        #expect(state.serverConnected == expectedConnected)
        #expect(route.paths.withLock { $0 } == expectedPaths)
        #expect(state.notificationService.notifications.count == notifications + (change == .unchanged ? 1 : 0))
    }

    private func waitForRequest(_ arrived: DispatchSemaphore) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            if arrived.wait(timeout: .now()) == .success { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(Bool(false), "Fixture never received the expected request")
    }
}
