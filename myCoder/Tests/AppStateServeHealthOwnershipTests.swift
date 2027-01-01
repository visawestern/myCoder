import Foundation
import Synchronization
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Server health results belong to the requesting connection", .serialized)
struct AppStateServeHealthOwnershipTests {
    private final class HealthRoute: Sendable {
        let started = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        let catalogueStarted = Mutex(false)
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
                route.started.withLock { $0 = true }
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
                    route.catalogueStarted.withLock { $0 = true }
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
            let beforeStop = state.notificationService.notifications
            state.stopServe()
            try #require(!AppState.serverConnectionEnabled(defaults: defaults), "Stop did not revoke opt-in")
            // Stop publishes its own disconnect notice in a main-actor task. Leave
            // the old health request blocked until that separate action has settled.
            let stopDeadline = ContinuousClock.now + .seconds(2)
            while state.notificationService.notifications == beforeStop, ContinuousClock.now < stopDeadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            let afterStop = state.notificationService.notifications
            try #require(afterStop.count == beforeStop.count + 1, "Stop must publish one disconnect notice")
            #expect(Array(afterStop.dropFirst()) == beforeStop)
            let notice = try #require(afterStop.first)
            #expect(notice.type == .warning)
            #expect(notice.title == L.t(AppLocalizationKey.locServerDisconnected))
            #expect(notice.message == L.t(AppLocalizationKey.locLocalAgentConnectionLost))
            #expect(notice.action == nil)
            expectedConnected = false
        }
        let beforeCompletion = state.notificationService.notifications
        route.release.signal()
        route.releaseCatalogue.signal()
        await request.value

        var expectedPaths = ["/global/health"]
        if change == .unchanged || change == .replacementDuringCatalogue { expectedPaths.append("/config/providers") }
        if change == .unchanged { expectedPaths.append("/global/config") }
        #expect(state.serverConnected == expectedConnected)
        #expect(route.paths.withLock { $0 } == expectedPaths)
        let afterCompletion = state.notificationService.notifications
        if change == .unchanged {
            #expect(afterCompletion.count == beforeCompletion.count + 1)
            #expect(Array(afterCompletion.dropFirst()) == beforeCompletion)
            let notice = try #require(afterCompletion.first)
            #expect(notice.type == .success)
            #expect(notice.title == L.t(AppLocalizationKey.locServerConnected))
            #expect(notice.message == L.t(AppLocalizationKey.locConnectedLocalAgent))
            #expect(notice.action == nil)
        } else {
            #expect(afterCompletion == beforeCompletion)
        }
    }

    private func waitForRequest(_ arrived: borrowing Mutex<Bool>) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            if arrived.withLock({ $0 }) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(Bool(false), "Fixture never received the expected request")
    }
}
