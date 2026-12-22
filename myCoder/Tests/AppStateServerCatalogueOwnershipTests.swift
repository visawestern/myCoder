import Foundation
import Synchronization
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("The server catalogue belongs to the requester", .serialized)
struct AppStateServerCatalogueOwnershipTests {
    private final class PendingCatalogue: Sendable {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let requests = Mutex(0)
    }

    private final class CatalogueProtocol: URLProtocol {
        static let routes = Mutex<[String: PendingCatalogue]>([:])

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let host = url.host,
                  request.httpMethod == "GET", url.path == "/config/providers",
                  let route = Self.routes.withLock({ $0[host] }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            route.requests.withLock { $0 += 1 }
            route.started.signal()
            guard route.release.wait(timeout: .now() + 6) == .success,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "application/json"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            let body = #"{"providers":[{"id":"old-answer","name":"Old answer","models":{}}]}"#
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    enum Change: CaseIterable, Sendable { case unchanged, reconnectSameAddress, disconnect }

    @Test("A late GET cannot overwrite a reconnected or stopped catalogue", arguments: Change.allCases)
    func lateCatalogueAppliesOnlyToOwner(change: Change) async throws {
        let host = "catalogue-owner-\(UUID().uuidString.lowercased()).invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogueProtocol.self]
        let session = URLSession(configuration: configuration)
        let route = PendingCatalogue()
        _ = CatalogueProtocol.routes.withLock { $0.updateValue(route, forKey: host) }
        defer {
            route.release.signal()
            session.invalidateAndCancel()
            _ = CatalogueProtocol.routes.withLock { $0.removeValue(forKey: host) }
        }

        let defaults = TestDefaults("catalogue-owner")
        let state = AppState(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.mimoClient = MimoServeClient(host: host, port: 19_397, session: session)
        state.serverConnected = true
        defaults.set(true, forKey: "com.mycoder.serverConnectionEnabled")
        let request = Task { @MainActor in await state.loadOptedInStartupModelsFromServer() }
        let startDeadline = ContinuousClock.now + .seconds(4)
        var started = false
        while ContinuousClock.now < startDeadline {
            if route.started.wait(timeout: .now()) == .success { started = true; break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(started, "Fixture never received the original request")

        let expected: [String]
        switch change {
        case .unchanged:
            expected = ["old-answer"]
        case .reconnectSameAddress:
            state.mimoClient = MimoServeClient(host: host, port: 19_397, session: session)
            let replacement = MimoProviderResponse(id: "current", name: "Current answer", models: [:])
            state.serverProviders = [replacement]
            ServerProviderCatalogStore.save([replacement], defaults: defaults)
            expected = ["current"]
        case .disconnect:
            state.stopServe()
            let stopDeadline = ContinuousClock.now + .seconds(2)
            while AppState.serverConnectionEnabled(defaults: defaults), ContinuousClock.now < stopDeadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(!AppState.serverConnectionEnabled(defaults: defaults), "Stop did not revoke opt-in")
            expected = []
        }
        route.release.signal()
        await request.value

        #expect(state.serverProviders.map(\.id) == expected)
        #expect(ServerProviderCatalogStore.load(defaults: defaults).map(\.id) == expected)
        #expect(route.requests.withLock { $0 } == 1)
    }
}
