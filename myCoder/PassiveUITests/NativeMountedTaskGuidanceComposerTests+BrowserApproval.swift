#if DEBUG
import Foundation
import Network
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// A dedicated loopback endpoint. No forwarding and no credentials. Hold the
/// first model reply until the original request is physically received.
final class MountedBrowserApprovalHTTP: Sendable {
    struct Reply: Sendable {
        let body: Data
        let type: String
    }

    struct Request: Sendable {
        let path: String
        let body: Data
    }

    enum Kind: Sendable { case model, browser }

    private struct State: Sendable {
        var port: UInt16?
        var failed = false
        var requests: [Request] = []
        var refusals = 0
        var held: NWConnection?
        var released = false
        var expectedKey: Data?
        var connections: [NWConnection] = []
    }

    private let kind: Kind
    private let replies: [Reply]
    private let marker: String
    private let listener: NWListener
    private let state = SendableBox(State())
    private let queue = DispatchQueue(label: "mycoder-mounted-browser-wire-" + UUID().uuidString)
    private static let delimiter = Data("\r\n\r\n".utf8)
    private static let cap = 1_048_576

    init(kind: Kind, replies: [Reply] = [], marker: String = "") throws {
        self.kind = kind
        self.replies = replies
        self.marker = marker
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        parameters.includePeerToPeer = false
        listener = try NWListener(using: parameters, on: .any)
    }

    var requests: [Request] { state.value.requests }
    var refusals: Int { state.value.refusals }
    var hasHeldResponse: Bool { state.value.held != nil }

    func expectKey(_ key: Data) { state.mutate { $0.expectedKey = key } }

    /// - Input: bounded TCP listener on IPv4 loopback.
    /// - Output: a live OS-assigned nonfixed port, or bounded failure.
    /// - What: never connect to external hosts or accept nonlocal peers.
    /// - Dependencies: NWListener, private queue.
    func start() async throws -> Int {
        listener.stateUpdateHandler = { [weak self] status in
            guard let self else { return }
            switch status {
            case .ready: self.state.mutate { $0.port = self.listener.port?.rawValue }
            case .failed, .cancelled: self.state.mutate { $0.failed = true }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.state.mutate { $0.connections.append(connection) }
            connection.start(queue: self.queue)
            self.read(connection, prefix: Data())
            self.queue.asyncAfter(deadline: .now() + 15) { connection.cancel() }
        }
        listener.start(queue: queue)
        for _ in 0..<200 {
            let current = state.value
            if let port = current.port, port > 0 { return Int(port) }
            if current.failed { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        stop()
        throw CancellationError()
    }

    func release() {
        let held = state.update { value -> NWConnection? in
            value.released = true
            defer { value.held = nil }
            return value.held
        }
        if let held, let reply = replies.first { send(held, reply) }
    }

    func stop() {
        listener.cancel()
        let connections = state.update { value -> [NWConnection] in
            value.failed = true
            value.held = nil
            defer { value.connections.removeAll() }
            return value.connections
        }
        for connection in connections { connection.cancel() }
    }

    /// - Input: one exact local request and received body bytes.
    /// - Output: scripted response only after complete valid JSON.
    /// - What: do not mistake a partial packet for a request.
    /// - Dependencies: Content-Length framing and route script.
    private func read(_ connection: NWConnection, prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] bytes, _, complete, error in
            guard let self else { connection.cancel(); return }
            var data = prefix
            if let bytes { data.append(bytes) }
            guard error == nil, data.count <= Self.cap else { self.refuse(connection); return }
            guard let split = data.range(of: Self.delimiter) else {
                if complete { self.refuse(connection) } else { self.read(connection, prefix: data) }
                return
            }
            guard let (path, length) = self.header(Data(data[..<split.lowerBound])),
                  length > 0, length <= Self.cap - split.upperBound else {
                self.refuse(connection)
                return
            }
            let body = Data(data[split.upperBound...])
            if body.count < length, !complete { self.read(connection, prefix: data); return }
            guard body.count == length,
                  let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                self.refuse(connection)
                return
            }
            switch self.kind {
            case .model:
                guard path == "/v1/chat/completions", object["model"] as? String == "guidance-synthetic-first",
                      object["stream"] as? Bool == true, let messages = object["messages"] as? [[String: Any]],
                      !messages.isEmpty else { self.refuse(connection); return }
                let action = self.state.update { value -> (Reply?, Bool) in
                    let index = value.requests.count
                    value.requests.append(Request(path: path, body: body))
                    guard self.replies.indices.contains(index) else { return (nil, false) }
                    if index == 0, !value.released {
                        value.held = connection
                        return (nil, true)
                    }
                    return (self.replies[index], false)
                }
                if let reply = action.0 { self.send(connection, reply) }
                else if !action.1 { self.refuse(connection) }
            case .browser:
                self.state.mutate { $0.requests.append(Request(path: path, body: body)) }
                guard let key = object["tab_key"] as? String, Data(key.utf8) == self.state.value.expectedKey,
                      let port = self.state.value.port else { self.refuse(connection); return }
                let expectedURL = "http://127.0.0.1:\(port)/fixture"
                let json: [String: Any]
                switch path {
                case "/page/navigate":
                    guard object["url"] as? String == expectedURL else { self.refuse(connection); return }
                    json = ["ok": true]
                case "/page/state":
                    json = ["ok": true, "ready": "complete", "url": expectedURL]
                case "/page/text":
                    json = ["ok": true, "text": self.marker]
                default:
                    self.refuse(connection)
                    return
                }
                guard let bytes = try? JSONSerialization.data(withJSONObject: json) else { self.refuse(connection); return }
                self.send(connection, .init(body: bytes, type: "application/json"))
            }
        }
    }

    /// - Input: complete HTTP/1.1 header only.
    /// - Output: exact POST path and body byte count.
    /// - What: reject all auth, cookies, proxies, unbounded and ambiguous framing.
    /// - Dependencies: loopback port and Content-Length.
    private func header(_ bytes: Data) -> (String, Int)? {
        guard let text = String(data: bytes, encoding: .utf8), let port = state.value.port else { return nil }
        let rows = text.components(separatedBy: "\r\n")
        guard let first = rows.first?.split(separator: " "), first.count == 3,
              first[0] == "POST", first[2] == "HTTP/1.1" else { return nil }
        var headers: [String: String] = [:]
        for row in rows.dropFirst() {
            guard let separator = row.firstIndex(of: ":") else { return nil }
            let name = row[..<separator].lowercased()
            let value = row[row.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            guard headers.updateValue(value, forKey: name) == nil else { return nil }
        }
        guard headers["host"] == "127.0.0.1:\(port)",
              headers["authorization"] == nil, headers["proxy-authorization"] == nil,
              headers["cookie"] == nil, headers["x-antibrowser-token"] == nil,
              headers["transfer-encoding"] == nil, headers["expect"] == nil,
              let count = headers["content-length"], let length = Int(count) else { return nil }
        return (String(first[1]), length)
    }

    private func refuse(_ connection: NWConnection) {
        state.mutate { $0.refusals += 1 }
        send(connection, .init(body: Data(#"{"error":"unexpected private fixture request"}"#.utf8),
                               type: "application/json"), status: "400 Bad Request")
    }

    private func send(_ connection: NWConnection, _ reply: Reply, status: String = "200 OK") {
        var response = Data(("HTTP/1.1 \(status)\r\nContent-Type: \(reply.type)\r\n"
            + "Content-Length: \(reply.body.count)\r\nConnection: close\r\n\r\n").utf8)
        response.append(reply.body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// Actual native host fixture, all endpoints and project/browser records synthetic.
@MainActor final class BrowserApprovalFixture {
    let originalTab = UUID()
    let foreignTab = UUID()
    let marker: String
    let modelPort: Int
    let browserPort: Int
    private let model: MountedBrowserApprovalHTTP
    private let browser: MountedBrowserApprovalHTTP
    private var didConfigure = false
    private var original: WebBrowserPanelConfig?
    private var foreign: WebBrowserPanelConfig?
    private var expected: CapturedBrowserTabKey?

    var prompt: String {
        "Research the web page at \(pageURL); use browser_fetch to read plain text only."
    }
    private var pageURL: String { "http://127.0.0.1:\(browserPort)/fixture" }
    private static let callID = "browser-read-original-tab"
    private static let finalAnswer = "Synthetic browser read complete"

    private init(model: MountedBrowserApprovalHTTP, modelPort: Int,
                 browser: MountedBrowserApprovalHTTP, browserPort: Int, marker: String) {
        self.model = model
        self.modelPort = modelPort
        self.browser = browser
        self.browserPort = browserPort
        self.marker = marker
    }

    /// - Input: fresh local scratch and no existing bridge ownership.
    /// - Output: two private listeners, no actual browser process.
    /// - What: the first real streaming request contains one supported plain-text browser call.
    /// - Dependencies: actual URLSession transport and deterministic SSE script.
    static func start() async throws -> BrowserApprovalFixture {
        let marker = "ORIGINAL_BROWSER_READ_" + UUID().uuidString
        let browser = try MountedBrowserApprovalHTTP(kind: .browser, marker: marker)
        let port = try await browser.start()
        do {
            let args = try JSONSerialization.data(withJSONObject: ["url": "http://127.0.0.1:\(port)/fixture"])
            let call: [String: Any] = [
                "index": 0, "id": callID, "type": "function",
                "function": ["name": "browser_fetch", "arguments": String(decoding: args, as: UTF8.self)]
            ]
            let model = try MountedBrowserApprovalHTTP(kind: .model, replies: [
                try sse(delta: ["tool_calls": [call]], finish: "tool_calls"),
                try sse(delta: ["content": finalAnswer], finish: "stop")
            ])
            let modelPort = try await model.start()
            return .init(model: model, modelPort: modelPort, browser: browser, browserPort: port, marker: marker)
        } catch {
            browser.stop()
            throw error
        }
    }

    func stop() {
        model.release()
        model.stop()
        browser.stop()
        if didConfigure { AntiBrowserTabManager.shared.resetConfiguration() }
    }

    /// - Input: exact synthetic AppState and its isolated fixture directory.
    /// - Output: a second independently registered project, never a real workspace.
    /// - What: later visible chat B cannot alias original A's project.
    /// - Dependencies: physical temporary project and in-memory registry.
    func makeForeignWorkspace(state: AppState, home: URL) throws -> String {
        let folder = home.appendingPathComponent("foreign-project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let path = ChatSession.normalizedPath(folder.path)
        let entry = ProjectRegistryEntry(path: path)
        let workspace = Workspace(id: entry.id, name: "Synthetic foreign browser project", path: path)
        try state.databaseBridge.db.insertProject(id: workspace.id, name: workspace.name, path: path)
        state.projectRegistryEntries.append(entry)
        state.workspaces.append(workspace)
        return path
    }

    /// - Input: original A and unrelated registered B, private synthetic endpoints.
    /// - Output: visible original explicit sibling and exact one-use expected wire bytes.
    /// - What: do not read any browser profile or allow bootstrap. This fixture runs alone in a private process.
    /// - Dependencies: tested isolated SQL home, AntiBrowserTabManager test configuration.
    func install(state: AppState, home: URL) throws {
        let environment = ProcessInfo.processInfo.environment
        try #require(TestRunDetector.isRunningTests && environment["MIMO_TEST_MODE"] == "1")
        let scratchPath = try #require(environment["MYCODER_TEST_TMP"])
        try #require(scratchPath.hasPrefix("/"))
        // Foundation can spell an existing temp root differently from a
        // not-yet-created child. Resolve first, then normalize only Darwin's
        // system aliases; no other directory prefix or symlink is accepted.
        func canonicalComponents(_ url: URL) -> [String] {
            var parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            if parts.starts(with: ["/", "tmp"]) || parts.starts(with: ["/", "var", "folders"]) {
                parts.insert("private", at: 1)
            }
            return parts
        }
        let scratch = URL(fileURLWithPath: scratchPath, isDirectory: true)
        let scratchParts = canonicalComponents(scratch)
        let allowedRoots = ["/private/tmp", "/private/var/folders"].map {
            canonicalComponents(URL(fileURLWithPath: $0, isDirectory: true))
        }
        let isPrivateScratch = allowedRoots.contains { rootParts in
            scratchParts.count > rootParts.count && scratchParts.starts(with: rootParts)
        }
        try #require(isPrivateScratch)
        let privateHomePath = try #require(environment["CFFIXED_USER_HOME"])
        try #require(privateHomePath.hasPrefix("/"))
        let declaredHome = URL(fileURLWithPath: privateHomePath, isDirectory: true)
        let foundationHome = FileManager.default.homeDirectoryForCurrentUser
        let homeParts = canonicalComponents(foundationHome)
        try #require(canonicalComponents(declaredHome) == homeParts && homeParts.count > scratchParts.count
            && homeParts.starts(with: scratchParts))
        try #require(!state.environment.requestDiagnostics.isEnabled())
        let undoParts = canonicalComponents(ProjectDatabaseManager.defaultHomeDirectory)
        try #require(undoParts == scratchParts + ["mycoder-tests", "default-home"])
        let manager = AntiBrowserTabManager.shared
        try #require(manager.allBridges().isEmpty && EngineStatusCenter.shared.phase == .idle)
        let a = try #require(state.selectedSession)
        let b = try #require(state.sessions.first(where: { $0.id != a.id }))
        try #require(a.directory != b.directory)
        let configA = WebBrowserPanelConfig(providerID: AntiBrowserSessionProvider.id, providerName: "Synthetic browser A",
            projectID: a.directory, chatID: a.id, tabID: originalTab)
        let configB = WebBrowserPanelConfig(providerID: AntiBrowserSessionProvider.id, providerName: "Synthetic browser B",
            projectID: b.directory, chatID: b.id, tabID: foreignTab)
        let key = try #require(CapturedBrowserTabKey(providerID: configA.providerID, projectID: configA.projectID,
            chatID: configA.chatID, tabID: configA.tabID))
        let emptyProfile = home.appendingPathComponent("empty-browser-profile", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyProfile, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        try #require(!FileManager.default.fileExists(atPath: emptyProfile.appendingPathComponent("Local State").path))
        manager.configure(apiPort: browserPort, profileDir: emptyProfile)
        didConfigure = true
        let originalDefault = AntiBrowserTabManager.makeKey(providerID: configA.providerID, projectID: a.directory, chatID: a.id)
        let oldWrongKey = AntiBrowserTabManager.makeKey(providerID: configA.providerID, projectID: b.directory, chatID: a.id)
        let foreignDefault = AntiBrowserTabManager.makeKey(providerID: configB.providerID, projectID: b.directory, chatID: b.id)
        for wireKey in [key.wireKey, WebBrowserCastLogic.tabKey(for: configB), originalDefault, oldWrongKey, foreignDefault, "tools"] {
            manager.bridge(tabKey: wireKey).engineBootstrap = nil
        }
        browser.expectKey(key.keyBytes)
        original = configA
        foreign = configB
        expected = key
        state.openWebBrowserPanel(configA)
        try #require(state.webBrowserCast.config == configA && !state.webBrowserCast.isCasting)
        state.agentMode = .build
    }

    /// - Input: actual prepared mounted point/orchestrator request and its persisted receipt.
    /// - Output: A-only browser REST trace and real second model request containing the tool result.
    /// - What: hold request A until admitted, then switch to B before delivering browser_fetch.
    /// - Dependencies: real Direct host, actual executor bridge, live synthetic HTTP only.
    func run(panel: ChatPanelView, state: AppState, store: MessageStore, prepared: DirectSendPreparationResult,
             input: PointTaskGuidanceDispatchInput, predecessor: OrdinaryStoredHistoryScope,
             turn: TurnPhaseCenter.Turn, context: SendContextPreparation) async throws {
        let expected = try #require(expected)
        let aConfig = try #require(original)
        let bConfig = try #require(foreign)
        let primary = try #require(prepared.capturedRoute.primary)
        try #require(prepared.capturedBrowserTab == expected && state.webBrowserCast.config == aConfig)
        try #require(primary.baseURL == "http://127.0.0.1:\(modelPort)/v1")
        try #require(input.preflight.nativeTools?.contains(where: { $0.name == "browser_fetch" }) == true)
        let b = try #require(state.sessions.first(where: { $0.id == bConfig.chatID }))
        let workspace = try #require(state.workspaces.first(where: { $0.id == bConfig.projectID }))
        let host = Task { @MainActor in
            await panel.runOpenAICompatibleDirectTurn(primary: primary, assistantID: prepared.assistantID,
                sendSessionID: prepared.sendSessionID, turn: turn, modelText: context.modelText, files: [], images: [],
                preparation: context, instruction: input.preflight.instruction, agentMode: prepared.agentMode,
                isProjectlessTurn: false, historyAdmission: prepared.collectionMode == .orchestrator ? .orchestrator : .pointContext,
                ordinaryPredecessorScope: predecessor, capturedToolRoot: prepared.capturedToolRoot,
                pointGuidance: input, capturedBrowserTab: prepared.capturedBrowserTab)
        }
        do {
            for _ in 0..<250 where !model.hasHeldResponse { try await Task.sleep(for: .milliseconds(20)) }
            try #require(model.hasHeldResponse && model.requests.count == 1)
            let phases = state.environment.turnPhases
            // The host's requestStarted event has passed its point fence before
            // the presentation reaches requesting; physical socket receipt alone
            // need not imply that the MainActor reducer has observed that event.
            for _ in 0..<100 where phases.phase(for: aConfig.chatID) != .requesting {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(phases.isActive(turn) && phases.phase(for: aConfig.chatID) == .requesting)
            try #require(browser.requests.isEmpty)
            state.selectedWorkspace = workspace
            state.selectedSession = b
            store.currentSessionID = b.id
            state.contextMode = .normal
            state.openWebBrowserPanel(bConfig)
            try #require(state.webBrowserCast.config == bConfig && state.selectedSessionID == b.id)
            try #require(state.effectiveContextMode == .normal && !state.webBrowserCast.isCasting)
            model.release()
            for _ in 0..<400 where model.requests.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
            try #require(model.requests.count == 2)
            await host.value
        } catch {
            host.cancel()
            model.release()
            _ = state.endGeneration(turn, phase: .cancelled)
            await host.value
            throw error
        }
        try #require(model.refusals == 0 && browser.refusals == 0)
        let calls = browser.requests
        #expect(calls.map(\.path) == ["/page/navigate", "/page/state", "/page/text"])
        for request in calls {
            let json = try #require(try JSONValue.decode(request.body).objectValue)
            let key = try #require(json["tab_key"]?.stringValue)
            #expect(Data(key.utf8) == expected.keyBytes)
        }
        let outbound = try #require(try JSONValue.decode(model.requests[1].body).objectValue)
        let messages = try #require(outbound["messages"]?.arrayValue)
        let result = try #require(messages.first(where: {
            $0.objectValue?["role"]?.stringValue == "tool"
                && $0.objectValue?["tool_call_id"]?.stringValue == Self.callID
        })?.objectValue?["content"]?.stringValue)
        #expect(result.contains(marker))
        #expect(!result.contains("error:"))
        let saved = try state.databaseBridge.db.getMessagesBySession(sessionId: aConfig.chatID)
        #expect(saved.contains(where: { $0.content.contains(Self.finalAnswer) }))
        #expect(try state.databaseBridge.db.getMessagesBySession(sessionId: bConfig.chatID).isEmpty)
        #expect(EngineStatusCenter.shared.phase == .idle)
        #expect(state.selectedSessionID == b.id && state.webBrowserCast.config == bConfig)
    }

    private static func sse(delta: [String: Any], finish: String) throws -> MountedBrowserApprovalHTTP.Reply {
        let first = try JSONSerialization.data(withJSONObject: ["choices": [["delta": delta]]])
        let last = try JSONSerialization.data(withJSONObject: ["choices": [["delta": [String: Any](), "finish_reason": finish]]])
        let wire = "data: " + String(decoding: first, as: UTF8.self) + "\n\ndata: "
            + String(decoding: last, as: UTF8.self) + "\n\ndata: [DONE]\n\n"
        return .init(body: Data(wire.utf8), type: "text/event-stream")
    }
}

extension NativeMountedTaskGuidanceComposerTests {
    @Test("Actual captured Point/Orchestrator browser_fetch stays on A's original sibling after visible B switch",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_BROWSER_LOOPBACK"] == "1"),
          arguments: [ContextMode.pointContext, .orchestrator])
    func actualCapturedBrowserWire(mode: ContextMode) async throws {
        let fixture = try await BrowserApprovalFixture.start()
        defer { fixture.stop() }
        try await exerciseBrowserApproval(mode: mode, fixture: fixture)
    }
}
#endif
