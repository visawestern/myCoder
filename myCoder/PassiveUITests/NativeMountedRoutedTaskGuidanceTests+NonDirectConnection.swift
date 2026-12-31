#if DEBUG
import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// Catch every request on the injected session. Only a held synthetic
/// unsuccessful health response is accepted, never a real Serve endpoint.
private final class MountedNonDirectHealthWire: URLProtocol {
    struct State: Sendable {
        var port = 0
        var entered = false
        var release = false
        var expired = false
        var requests = 0
        var unexpected = 0
    }

    static let state = SendableBox(State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let valid = request.httpMethod == "GET" && request.url?.scheme == "http"
            && request.url?.host == "127.0.0.1" && request.url?.port == Self.state.value.port
            && request.url?.path == "/global/health"
        Self.state.mutate { state in
            state.requests += 1
            if valid { state.entered = true }
            else { state.unexpected += 1 }
        }
        guard valid, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let deadline = Date().addingTimeInterval(8)
        while !Self.state.value.release, Date() < deadline { Thread.sleep(forTimeInterval: 0.002) }
        guard Self.state.value.release else {
            Self.state.mutate { $0.expired = true }
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"healthy":false,"version":"synthetic"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension NativeMountedRoutedTaskGuidanceTests {
    /// Actual private AppState, exact capture path and replacement/stop
    /// readiness; no positive foreground interaction and no provider POST.
    @Test("Mounted local Serve reader capture rejects unverified same-port replacement and synchronous Stop",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_NONDIRECT_CONNECTION"] == "1"))
    func mountedNonDirectConnectionReadiness() async throws {
        try requireNonDirectConnectionPrivateHome()
        try await withMountedRoutedFixture(language: .english, agentMode: .plan, rolesUseTools: true) {
            panel, state, _, defaults, _, _, _ in
            try await exerciseNonDirectConnectionReadiness(panel: panel, state: state, defaults: defaults)
        }
    }

    private func requireNonDirectConnectionPrivateHome() throws {
        let env = ProcessInfo.processInfo.environment
        try #require(TestRunDetector.isRunningTests && env["MIMO_TEST_MODE"] == "1")
        let scratch = try #require(env["MYCODER_TEST_TMP"])
        let home = try #require(env["CFFIXED_USER_HOME"])
        try #require(scratch.hasPrefix("/") && home.hasPrefix("/"))
        let scratchParts = Self.nonDirectCanonical(URL(fileURLWithPath: scratch, isDirectory: true))
        let declared = Self.nonDirectCanonical(URL(fileURLWithPath: home, isDirectory: true))
        let actual = Self.nonDirectCanonical(FileManager.default.homeDirectoryForCurrentUser)
        let roots = ["/private/tmp", "/private/var/folders"].map {
            Self.nonDirectCanonical(URL(fileURLWithPath: $0, isDirectory: true))
        }
        try #require(roots.contains { scratchParts.count > $0.count && scratchParts.starts(with: $0) })
        try #require(actual == declared && actual.count > scratchParts.count && actual.starts(with: scratchParts))
        try #require(Self.nonDirectCanonical(ProjectDatabaseManager.defaultHomeDirectory)
            == scratchParts + ["mycoder-tests", "default-home"])
    }

    private static func nonDirectCanonical(_ url: URL) -> [String] {
        var parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        if parts.starts(with: ["/", "tmp"]) || parts.starts(with: ["/", "var", "folders"]) {
            parts.insert("private", at: 1)
        }
        return parts
    }

    private func exerciseNonDirectConnectionReadiness(panel: ChatPanelView, state: AppState,
        defaults: TestDefaults) async throws {
        try #require(state.customProviders.isEmpty && state.serverProviders.isEmpty && !state.serverConnected)
        let port = 48765
        let providerID = "synthetic-mounted-serve"
        let modelID = "synthetic-plan-reader"
        let provider = MimoProviderResponse(id: providerID, name: "Synthetic",
            models: [modelID: .init(id: modelID)])
        let assignment = ModelAssignment(providerID: providerID, modelID: modelID)
        let routing = ModelRoutingConfiguration(mode: .perRole, assignments: [.planning: assignment], rolesUseTools: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MountedNonDirectHealthWire.self]
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        MountedNonDirectHealthWire.state.set(.init(port: port))
        defer {
            MountedNonDirectHealthWire.state.mutate { $0.release = true }
            session.invalidateAndCancel()
        }
        // Synthetic initial owner is ready. No actual initial health/network.
        state.serverHost = "127.0.0.1"
        state.serverPort = port
        state.mimoClient = MimoServeClient(host: "127.0.0.1", port: port, session: session)
        state.serverProviders = [provider]
        defaults.set(true, forKey: "com.mycoder.serverConnectionEnabled")
        state.serverConnected = true
        let old = try #require(panel.capturePerRoleRoutes(routing, agentMode: .plan)?
            .nonDirectReaderTarget(for: .planning))
        #expect(old.connectionCurrent())
        #expect(MountedNonDirectHealthWire.state.value.requests == 0)

        // Actual same-address replacement, held before health readiness.
        let connect = Task { @MainActor in
            await state.connectToServeUsingSession(hostname: "127.0.0.1", port: port, session: session)
        }
        for _ in 0..<200 {
            if MountedNonDirectHealthWire.state.value.entered { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let observed = MountedNonDirectHealthWire.state.value.entered
        if observed {
            #expect(!old.connectionCurrent() && !state.serverConnected)
            #expect(panel.capturePerRoleRoutes(routing, agentMode: .plan)?.nonDirectReaderTarget(for: .planning) == nil)
        }
        MountedNonDirectHealthWire.state.mutate { $0.release = true }
        await connect.value
        try #require(observed)
        #expect(!state.serverConnected && !MountedNonDirectHealthWire.state.value.expired)

        // Second synthetic initial ready state, actual synchronous Stop.
        state.serverProviders = [provider]
        state.serverConnected = true
        let next = try #require(panel.capturePerRoleRoutes(routing, agentMode: .plan)?
            .nonDirectReaderTarget(for: .planning))
        #expect(next.connectionCurrent())
        state.stopServe()
        #expect(!state.serverConnected && !AppState.serverConnectionEnabled(defaults: defaults))
        #expect(!next.connectionCurrent())
        #expect(panel.capturePerRoleRoutes(routing, agentMode: .plan)?.nonDirectReaderTarget(for: .planning) == nil)
        for _ in 0..<80 {
            if state.serverProviders.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(state.serverProviders.isEmpty)
        let wire = MountedNonDirectHealthWire.state.value
        #expect(wire.requests == 1 && wire.unexpected == 0 && !wire.expired)
    }
}
#endif
