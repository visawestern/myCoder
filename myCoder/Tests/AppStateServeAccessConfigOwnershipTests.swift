import Foundation
import Synchronization
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Serve access config may apply only to its originating connection visit", .serialized)
struct AppStateServeAccessConfigOwnershipTests {
    private final class ConfigRoute: Sendable {
        let arrived = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let requests = Mutex<[String]>([])
    }

    private final class ConfigProtocol: URLProtocol {
        static let routes = Mutex<[String: ConfigRoute]>([:])

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let host = url.host,
                  let route = Self.routes.withLock({ $0[host] }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            route.requests.withLock { $0.append((request.httpMethod ?? "?") + " " + url.path) }
            guard request.httpMethod == "GET", url.path == "/global/config",
                  request.value(forHTTPHeaderField: "Authorization") == nil else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            route.arrived.signal()
            guard route.release.wait(timeout: .now() + 6) == .success,
                  let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            let json = #"{"permission":{"edit":"allow","bash":"ask"}}"#
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    enum VisitChange: CaseIterable, Sendable {
        case unchanged, sameAddressReplacement, clientRoundTrip, defaultsRoundTrip
        case managerRoundTrip, readinessRoundTrip, stopped
    }

    @Test("A held GET cannot change access in a successor visit", arguments: VisitChange.allCases)
    func holdsReplyAcrossOwnerChange(change: VisitChange) async throws {
        let host = "access-config-\(UUID().uuidString.lowercased()).invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ConfigProtocol.self]
        let transport = URLSession(configuration: configuration)
        let route = ConfigRoute()
        _ = ConfigProtocol.routes.withLock { $0.updateValue(route, forKey: host) }
        defer {
            route.release.signal()
            transport.invalidateAndCancel()
            _ = ConfigProtocol.routes.withLock { $0.removeValue(forKey: host) }
        }

        let defaults = TestDefaults("access-config-owner")
        let state = AppState(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let owner = MimoServeClient(host: host, port: 19_397, session: transport)
        let otherClient = MimoServeClient(host: host, port: 19_397, session: transport)
        let manager = MimoServeConnectionManager(client: owner)
        state.mimoClient = owner
        state.serverConnectionManager = manager
        defaults.set(true, forKey: "com.mycoder.serverConnectionEnabled")
        state.serverConnected = true
        try #require(state.accessLevel == .askBeforeChanges)
        let previousPreference = defaults.string(forKey: "com.mycoder.accessLevel")

        let request = Task { @MainActor in await state.syncAccessLevelFromServer() }
        try await waitForConfig(route.arrived)
        switch change {
        case .unchanged:
            break
        case .sameAddressReplacement:
            state.mimoClient = otherClient
        case .clientRoundTrip:
            state.mimoClient = otherClient
            state.mimoClient = owner
        case .defaultsRoundTrip:
            state.defaults = TestDefaults("other-access-config-owner")
            state.defaults = defaults
        case .managerRoundTrip:
            state.serverConnectionManager = MimoServeConnectionManager(client: otherClient)
            state.serverConnectionManager = manager
        case .readinessRoundTrip:
            state.serverConnected = false
            state.serverConnected = true
        case .stopped:
            state.stopServe()
            let deadline = ContinuousClock.now + .seconds(2)
            while AppState.serverConnectionEnabled(defaults: defaults), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(!AppState.serverConnectionEnabled(defaults: defaults))
        }
        route.release.signal()
        await request.value

        #expect(state.accessLevel == (change == .unchanged ? .editAutomatically : .askBeforeChanges))
        #expect(defaults.string(forKey: "com.mycoder.accessLevel") == previousPreference)
        #expect(!state.isSyncingAccessLevel)
        #expect(route.requests.withLock { $0 } == ["GET /global/config"])
    }

    private func waitForConfig(_ arrived: DispatchSemaphore) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            if arrived.wait(timeout: .now()) == .success { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(Bool(false), "Fixture never received GET /global/config")
    }
}
