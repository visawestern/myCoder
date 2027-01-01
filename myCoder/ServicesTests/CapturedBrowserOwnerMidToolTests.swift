import Darwin
import Foundation
import Network
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Actual IPv4 loopback REST receipt, with a deterministic held response.
/// No standalone AntiBrowser, provider, shell, profile, or visible window.
final class CapturedBrowserFenceLoopback: Sendable {
    struct Receipt: Sendable {
        let path: String
        let body: Data
    }

    private struct State: Sendable {
        var port: Int?
        var failed = false
        var paths: [Receipt] = []
        var held: NWConnection?
        var heldReply: Data?
        var released = false
        var refusals = 0
        var connections: [NWConnection] = []
    }

    private static let marker = "OWNED_BROWSER_FENCE_FIXTURE"
    private static let target = "https://example.invalid/owned-fence-fixture"
    private static let key = "owned-browser-fence-fixture"
    private static let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2r7sAAAAASUVORK5CYII="
    private let heldPath: String
    private let redirectsNavigation: Bool
    private let listener: NWListener
    private let queue = DispatchQueue(label: "mycoder-owned-browser-fence-" + UUID().uuidString)
    private let state = SendableBox(State())
    private static let delimiter = Data("\r\n\r\n".utf8)

    init(heldPath: String, redirectsNavigation: Bool = false) throws {
        self.heldPath = heldPath
        self.redirectsNavigation = redirectsNavigation
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.acceptLocalOnly = true
        params.includePeerToPeer = false
        listener = try NWListener(using: params, on: .any)
    }

    var hasHeldResponse: Bool { state.value.held != nil }
    var receipts: [Receipt] { state.value.paths }
    var refusals: Int { state.value.refusals }
    static var expectedMarker: String { marker }
    static var expectedTarget: String { target }
    static var expectedKey: String { key }

    func start() async throws -> Int {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.state.mutate { $0.port = self.listener.port.map { Int($0.rawValue) } }
            case .failed, .cancelled: self.state.mutate { $0.failed = true }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.state.mutate { $0.connections.append(connection) }
            connection.start(queue: self.queue)
            self.read(connection, prefix: Data())
            self.queue.asyncAfter(deadline: .now() + 12) { connection.cancel() }
        }
        listener.start(queue: queue)
        for _ in 0..<200 {
            let snapshot = state.value
            if let port = snapshot.port, port > 0 { return port }
            if snapshot.failed { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        stop()
        throw CancellationError()
    }

    func release() {
        let held = state.update { status -> (NWConnection, Data)? in
            status.released = true
            defer { status.held = nil; status.heldReply = nil }
            guard let connection = status.held, let reply = status.heldReply else { return nil }
            return (connection, reply)
        }
        if let held { sendFixtureReply(held.0, body: held.1, path: heldPath) }
    }

    func stop() {
        listener.cancel()
        let connections = state.update { status -> [NWConnection] in
            status.failed = true
            status.held = nil
            status.heldReply = nil
            defer { status.connections.removeAll() }
            return status.connections
        }
        for connection in connections { connection.cancel() }
    }

    private func read(_ connection: NWConnection, prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] bytes, _, complete, error in
            guard let self else { connection.cancel(); return }
            var data = prefix
            if let bytes { data.append(bytes) }
            guard error == nil, data.count <= 1_048_576 else { self.refuse(connection); return }
            guard let split = data.range(of: Self.delimiter) else {
                if complete { self.refuse(connection) } else { self.read(connection, prefix: data) }
                return
            }
            guard let head = String(data: data[..<split.lowerBound], encoding: .utf8),
                  let line = head.components(separatedBy: "\r\n").first else { self.refuse(connection); return }
            let request = line.split(separator: " ")
            guard request.count == 3, ["POST", "GET"].contains(String(request[0])) else { self.refuse(connection); return }
            let fields = head.components(separatedBy: "\r\n")
            let contentLengths = fields.filter { $0.lowercased().hasPrefix("content-length:") }
            let length: Int
            if contentLengths.isEmpty && request[0] == "GET" { length = 0 }
            else if contentLengths.count == 1,
                    let n = Int(String(contentLengths[0].dropFirst("content-length:".count)).trimmingCharacters(in: .whitespaces)),
                    n <= 1_048_576, n > 0 || (n == 0 && request[0] == "GET") { length = n }
            else { self.refuse(connection); return }
            let body = Data(data[split.upperBound...])
            if body.count < length && !complete { self.read(connection, prefix: data); return }
            guard body.count == length else { self.refuse(connection); return }
            self.handle(connection, method: String(request[0]), path: String(request[1]), body: body)
        }
    }

    private func handle(_ connection: NWConnection, method: String, path: String, body: Data) {
        let reply: [String: Any]
        if redirectsNavigation && path == "/redirect-target" && method == "GET" && body.isEmpty {
            // Only a followed 302 can reach this local endpoint. Never forward
            // or connect anywhere else, even when the old client follows it.
            reply = ["ok": true, "text": "UNEXPECTED_LOCAL_REDIRECT_TARGET"]
        } else if method == "GET" && path == "/tabs" {
            reply = ["tabs": [["key": Self.key, "active": true]]]
        } else {
            guard method == "POST", let args = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  args["tab_key"] as? String == Self.key || path == "/act/click" else {
                refuse(connection)
                return
            }
            switch path {
            case "/page/navigate":
                guard args["url"] as? String == Self.target else { refuse(connection); return }
                reply = ["ok": true]
            case "/page/state": reply = ["ready": "complete", "url": Self.target]
            case "/page/text": reply = ["text": Self.marker]
            case "/page/evaluate":
                if (args["script"] as? String)?.contains("const disabled") == true {
                    reply = ["result": ["kind": "ok", "x": 10.0, "y": 20.0]]
                } else {
                    reply = ["result": Self.marker]
                }
            case "/act/click": reply = ["ok": true]
            case "/page/screenshot": reply = ["data": Self.png, "css_width": 1, "css_height": 1]
            default: refuse(connection); return
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: reply) else { refuse(connection); return }
        let hold = state.update { status -> Bool in
            status.paths.append(.init(path: path, body: body))
            guard path == heldPath, !status.released, status.held == nil else { return false }
            status.held = connection
            status.heldReply = data
            return true
        }
        if !hold { sendFixtureReply(connection, body: data, path: path) }
    }

    private func sendFixtureReply(_ connection: NWConnection, body: Data, path: String) {
        if redirectsNavigation && path == "/page/navigate", let port = state.value.port {
            send(connection, body: body, status: "302 Found",
                 location: "http://127.0.0.1:\(port)/redirect-target")
        } else {
            send(connection, body: body)
        }
    }

    private func refuse(_ connection: NWConnection) {
        state.mutate { $0.refusals += 1 }
        send(connection, body: Data(#"{"error":"fixture_refusal"}"#.utf8), status: "400 Bad Request")
    }

    private func send(_ connection: NWConnection, body: Data, status: String = "200 OK",
                      location: String? = nil) {
        let redirect = location.map { "Location: " + $0 + "\r\n" } ?? ""
        var response = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n\(redirect)Connection: close\r\n\r\n".utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

@MainActor
@Suite("Captured browser owner — physical local REST substep boundary", .serialized)
struct CapturedBrowserOwnerMidToolTests {
    enum Step: Sendable, CaseIterable, Equatable {
        case plainRead, selectorRead, script, click, screenshotAfterRead
        case navigatePost, clickEvaluate, clickActiveTabs

        var arguments: [String: String] {
            var args = ["url": CapturedBrowserFenceLoopback.expectedTarget]
            switch self {
            case .plainRead, .navigatePost: break
            case .selectorRead: args["selector"] = "main"
            case .script: args["script"] = "document.title"
            case .click, .clickEvaluate, .clickActiveTabs: args["click"] = "button.fixture"
            case .screenshotAfterRead: args["screenshot"] = "true"
            }
            return args
        }

        var heldPath: String {
            switch self {
            case .navigatePost: return "/page/navigate"
            case .clickEvaluate: return "/page/evaluate"
            case .clickActiveTabs: return "/tabs"
            case .screenshotAfterRead: return "/page/text"
            default: return "/page/state"
            }
        }

        var admittedPrefix: [String] {
            let paths = completedPaths
            guard let index = paths.firstIndex(of: heldPath) else { return [] }
            return Array(paths[...index])
        }

        var completedPaths: [String] {
            var paths = ["/page/navigate", "/page/state"]
            switch self {
            case .click, .clickEvaluate, .clickActiveTabs:
                paths += ["/page/evaluate", "/tabs", "/act/click", "/page/text"]
            case .script, .selectorRead: paths.append("/page/evaluate")
            case .screenshotAfterRead: paths += ["/page/text", "/page/screenshot"]
            case .plainRead, .navigatePost: paths.append("/page/text")
            }
            return paths
        }
    }

    @MainActor private final class Owner {
        var current = true
    }

    private func scratch() throws -> URL {
        let raw = try #require(ProcessInfo.processInfo.environment["MYCODER_TEST_TMP"])
        try #require(raw.hasPrefix("/") && !raw.utf8.contains(0))
        let components = raw.split(separator: "/")
        try #require(!components.isEmpty && !components.contains(".") && !components.contains(".."))
        let canonicalInput = "/" + components.joined(separator: "/")
        let spelling = canonicalInput.hasPrefix("/tmp/") || canonicalInput.hasPrefix("/var/folders/")
            ? "/private" + canonicalInput : canonicalInput
        try #require(spelling.hasPrefix("/private/tmp/") || spelling.hasPrefix("/private/var/folders/"))
        let root = URL(fileURLWithPath: spelling, isDirectory: true)
        let resolved = root.path.withCString { realpath($0, nil) }
        let pointer = try #require(resolved)
        defer { free(pointer) }
        try #require(String(cString: pointer) == spelling && getuid() != 0 && geteuid() == getuid())
        var info = stat()
        let status = root.path.withCString { lstat($0, &info) }
        let directory = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        let privateMode = info.st_mode & mode_t(0o7777) == mode_t(0o700)
        try #require(status == 0 && directory && privateMode)
        try #require(info.st_uid == geteuid())
        return root
    }

    private func scenario(_ step: Step, revoke: Bool, reconfigure: Bool = false,
                          redirect: Bool = false) async throws {
        let root = try scratch()
        let server = try CapturedBrowserFenceLoopback(heldPath: step.heldPath, redirectsNavigation: redirect)
        let port = try await server.start()
        defer { server.stop() }
        let owner = Owner()
        let decision = HarnessDecision(intent: .research, profile: .standard, modules: [], instructions: [],
            usesPlannerInstructions: false, source: .planner, reason: "synthetic browser owner", isGeneral: false,
            tools: [.browserFetch])
        let contract = TurnToolContract(decision: decision, message: "Read synthetic page", route:
            .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "fixture"),
            agentMode: .build, profile: nil, size: .large, goal: false, all: false,
            plannerUnavailable: false, mcpTools: [])
        let fence = CapturedToolExecutionFence(boundary: .init(contract: contract), mode: .build,
            isCurrent: { owner.current })
        let bridge = AntiBrowserAutomationBridge(tabKey: CapturedBrowserFenceLoopback.expectedKey,
                                                apiPort: port, profileDir: nil)
        bridge.engineBootstrap = nil
        var configured = ProjectWebToolExecutor(projectRoot: root.path, sessionId: "fixture", messageId: "assistant",
            accessLevel: .fullAccess, homeDirectory: root,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        configured.bridge = bridge
        configured.capturedExecutionFence = fence
        let executor = configured
        let planItem = PlanEvidenceItem(id: "owned-page", title: "Read owned-fence-fixture", status: "in_progress")
        let ledger = executor.services.evidence
        ledger.synchronize(sessionID: executor.evidenceKey, items: [planItem])
        try #require(ledger.windows(sessionID: executor.evidenceKey).count == 1)
        let call = WebToolCall(name: "browser_fetch", arguments: step.arguments)
        // The real captured dispatch path performs the immutable membership check.
        // Synthetic previously authorized access; test owner fence, never user login.
        let task = Task { @MainActor in await executor.dispatchTool(call) }
        defer { task.cancel(); server.release() }
        for _ in 0..<250 where !server.hasHeldResponse { try await Task.sleep(for: .milliseconds(20)) }
        try #require(server.hasHeldResponse && server.refusals == 0)
        try #require(server.receipts.map(\.path) == step.admittedPrefix)
        if revoke { owner.current = false }
        if reconfigure {
            let absent = root.appendingPathComponent("no-browser-fixture-profile-" + UUID().uuidString, isDirectory: true)
            try #require(!FileManager.default.fileExists(atPath: absent.path))
            // Same synthetic IPv4 endpoint; only its client connection epoch
            // changes. Bootstrap remains explicitly nil; no profile exists.
            bridge.configure(apiPort: port, profileDir: absent)
            try #require(owner.current)
        }
        server.release()
        let result = await task.value
        #expect(server.refusals == 0)
        let hasEvidence = ledger.hasEvidence(sessionID: executor.evidenceKey,
            todoID: planItem.id, title: planItem.title)
        if revoke || reconfigure {
            #expect(!hasEvidence)
            #expect(server.receipts.map(\.path) == step.admittedPrefix)
            #expect(fence.failure?.refusalText == ToolCallSkipReason.cancelled.text)
            #expect(result == ToolCallSkipReason.cancelled.text)
            #expect(!result.contains(CapturedBrowserFenceLoopback.expectedMarker))
        } else if redirect {
            #expect(server.receipts.map(\.path) == step.admittedPrefix)
            #expect(!hasEvidence)
            #expect(fence.failure == nil)
            #expect(result.hasPrefix("error: browser_fetch failed"))
            #expect(!result.contains(CapturedBrowserFenceLoopback.expectedMarker))
        } else {
            #expect(server.receipts.map(\.path) == step.completedPaths)
            #expect(hasEvidence)
            #expect(fence.failure == nil)
            #expect(result.contains(CapturedBrowserFenceLoopback.expectedMarker))
        }
    }

    @Test("Retiring the original browser owner during an admitted REST operation blocks every next physical substep",
          arguments: Step.allCases)
    func revokedOwnerCannotContinue(step: Step) async throws {
        try await scenario(step, revoke: true)
    }

    @Test("The same current owner completes the ordinary read against the exact local client contract")
    func currentOwnerKeepsRead() async throws {
        try await scenario(.plainRead, revoke: false)
    }

    @Test("The current owner keeps the exact physical selector, active-tab GET, click and read sequence")
    func currentOwnerKeepsClick() async throws {
        try await scenario(.clickActiveTabs, revoke: false)
    }

    @Test("A current owner cannot consume an old HTTP reply after this bridge's connection epoch changes")
    func changedConnectionRejectsOldReply() async throws {
        try await scenario(.navigatePost, revoke: false, reconfigure: true)
    }

    @Test("Captured local REST must not follow an HTTP redirect outside the exact API route", arguments: [false, true])
    func capturedNavigationRejectsRedirect(revoke: Bool) async throws {
        try await scenario(.navigatePost, revoke: revoke, redirect: true)
    }
}
