import Darwin
import Foundation
import Network
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

private enum RiskSearchFixtureText { static let marker = "SYNTHETIC_EXTERNAL_SOURCE_481" }

/// Actual TCP loopback search body, production parser/provenance/executor and
/// approval center. No remote requests, provider, browser, shell or app profile.
@MainActor
@Suite("Owned loopback external source and separate risk verdicts", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_EXTERNAL_RISK_LOOPBACK"] == "1"))
struct OwnedExternalRiskLoopbackTests {
    private static let topic = "fixture public reference"
    private static let marker = RiskSearchFixtureText.marker
    private static let baseline = "fixture-baseline"

    @MainActor
    private final class Presenter: TurnApprovalPresenter {
        let center = ToolApprovalCenter(events: AppEventBus())
        let session: String
        let assistant: String
        var delegatesToolDecisions: Bool
        var userVerdicts: [Bool]
        var reviewVerdicts: [Bool]
        var onUser: (PendingToolApproval) -> Void = { _ in }
        var onReview: (PendingToolApproval) -> Void = { _ in }
        private(set) var cards: [PendingToolApproval] = []
        private(set) var reviews: [PendingToolApproval] = []

        init(session: String, assistant: String, delegates: Bool,
             users: [Bool], reviews: [Bool] = []) {
            self.session = session
            self.assistant = assistant
            delegatesToolDecisions = delegates
            userVerdicts = users
            reviewVerdicts = reviews
        }

        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            #expect(assistantID == assistant)
            for approval in approvals {
                cards.append(approval)
                center.register(approval, sessionID: session, assistantID: assistantID)
            }
        }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool {
            #expect(assistantID == assistant)
            #expect(center.pendingApprovals(in: session) == [approval])
            #expect(center.assistantID(for: approval.id) == assistant)
            #expect(approval.requiresUserVerdict && OrchestratorAutoAnswerLogic.isCriticalApproval(approval))
            onUser(approval)
            guard !userVerdicts.isEmpty else {
                Issue.record("Unexpected mandatory user card")
                center.resolve(id: approval.id, approved: false)
                return await center.awaitVerdict(id: approval.id)
            }
            center.resolve(id: approval.id, approved: userVerdicts.removeFirst())
            return await center.awaitVerdict(id: approval.id)
        }
        func assessTool(_ approval: PendingToolApproval) async -> Bool? {
            reviews.append(approval)
            #expect(center.pendingApprovals(in: session).isEmpty)
            #expect(!approval.message.contains(OwnedExternalRiskLoopbackTests.marker))
            onReview(approval)
            guard !reviewVerdicts.isEmpty else {
                Issue.record("Unexpected delegated assessment")
                return nil
            }
            return reviewVerdicts.removeFirst()
        }
        func presentQuestion(_ pending: PendingQuestionRequest?) {
            if pending != nil { Issue.record("Unexpected fixture question") }
        }
    }

    @MainActor private struct Fixture {
        let base: URL
        let home: URL
        let project: URL
        let target: URL
        let session = UUID().uuidString
        let assistant = UUID().uuidString
        private let identity: stat

        init() throws {
            let environment = ProcessInfo.processInfo.environment
            try #require(TestRunDetector.isRunningTests && environment["MIMO_TEST_MODE"] == "1")
            try #require(environment["MYCODER_QA_EXTERNAL_RISK_LOOPBACK"] == "1")
            let log = try #require(AppLog.scopedTestLogDestination)
            let path = ((log.path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            let scratch = try Self.canonical(path)
            _ = try Self.privateDirectory(scratch)
            var template = Array((scratch + "/owned-external-risk.XXXXXX").utf8CString)
            let allocated = template.withUnsafeMutableBufferPointer { buffer -> String? in
                guard let pointer = buffer.baseAddress, let name = mkdtemp(pointer) else { return nil }
                return String(cString: name)
            }
            let root = try #require(allocated)
            try #require(root.hasPrefix(scratch + "/owned-external-risk."))
            base = URL(fileURLWithPath: root, isDirectory: true)
            identity = try Self.privateDirectory(root)
            home = base.appendingPathComponent("home", isDirectory: true)
            project = base.appendingPathComponent("project", isDirectory: true)
            target = project.appendingPathComponent("target.txt")
            for url in [home, project] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                _ = try Self.privateDirectory(try Self.canonical(url.path))
            }
            try Data(OwnedExternalRiskLoopbackTests.baseline.utf8).write(to: target, options: .withoutOverwriting)
        }
        private static func canonical(_ raw: String) throws -> String {
            let lexical = raw.hasPrefix("/tmp/") || raw.hasPrefix("/var/folders/") ? "/private" + raw : raw
            let pointer = try #require(raw.withCString { realpath($0, nil) })
            defer { free(pointer) }
            let physical = String(cString: pointer)
            try #require(physical == lexical && (physical.hasPrefix("/private/tmp/") || physical.hasPrefix("/private/var/folders/")))
            return physical
        }
        private static func privateDirectory(_ path: String) throws -> stat {
            var info = stat()
            let status = path.withCString { lstat($0, &info) }
            let exact = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
                && info.st_mode & mode_t(0o7777) == 0o700 && info.st_uid == geteuid()
            try #require(getuid() == geteuid() && geteuid() != 0 && status == 0 && exact)
            return info
        }
        func cleanup() {
            do {
                let path = try Self.canonical(base.path)
                let current = try Self.privateDirectory(path)
                try #require(current.st_dev == identity.st_dev && current.st_ino == identity.st_ino)
                try FileManager.default.removeItem(at: base)
            } catch { Issue.record("Owned external risk cleanup refused: \(error)") }
        }
        @MainActor func executor(server: RiskSearchLoopback, level: AccessLevel) throws -> ProjectWebToolExecutor {
            let registered = ProjectRegistryEntry(path: project.path)
            let root = registered.path
            var result = ProjectWebToolExecutor(projectRoot: root, sessionId: session, messageId: assistant,
                accessLevel: level, homeDirectory: home, services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: home)))
            result.projectSearchScope = ProjectContinuationEvidence.projectSearchScope(
                session: ChatSession(id: session, directory: root), registeredProjects: [registered],
                workingDirectory: root, isProjectless: false)
            let query = OwnedExternalRiskLoopbackTests.topic
            result.webSearchFetch = { proposed in
                guard let expected = WebSearchLogic.searchURL(query: query), proposed == expected else {
                    throw RiskSearchLoopback.Failure.unexpected
                }
                // Never follow the proposed external URL. The actual HTML is
                // fetched from a private non-proxy TCP loopback fixture only.
                return try await server.fetch()
            }
            return result
        }
        func bytes() throws -> Data { try Data(contentsOf: target) }
        func expectBytes(_ expected: Data) {
            do {
                let actual = try bytes()
                #expect(actual == expected)
            } catch {
                Issue.record("Owned external risk fixture read failed: \(error)")
            }
        }
    }

    private func runtime(_ executor: ProjectWebToolExecutor, fixture: Fixture, presenter: Presenter,
                         phases: TurnPhaseCenter) throws -> LocalTurnToolRuntime {
        let turn = phases.begin(sessionID: fixture.session, assistantID: fixture.assistant)
        let decisions = HarnessDecision(intent: .research, profile: .standard, modules: [],
            instructions: [], usesPlannerInstructions: true, source: .planner,
            reason: "Synthetic physical external source", isGeneral: false,
            tools: [.webSearch, .readFile, .writeFile, .appendFile])
        let contract = TurnToolContract(decision: decisions, message: "Update the fixture file",
            route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "synthetic"),
            agentMode: .build, profile: nil, size: .large, goal: false, all: false,
            plannerUnavailable: false, mcpTools: [])
        let names = Set(contract.names)
        try #require(Set(["web_search", "read_file", "write_file", "append_file"]).isSubset(of: names))
        let level = executor.accessLevel
        return LocalTurnToolRuntime(executor: executor, state: .init(), presenter: presenter,
            assistantID: fixture.assistant, sessionID: fixture.session, projectRoot: executor.projectRoot,
            agentMode: .build, accessLevel: { level }, phases: phases, turn: turn,
            advertisedTools: CapturedTurnToolAdmission(contract: contract))
    }

    private func append(_ content: String) -> WebToolCall {
        .init(name: "append_file", arguments: ["path": "target.txt", "content": content])
    }
    private var search: WebToolCall { .init(name: "web_search", arguments: ["query": Self.topic]) }

    @Test("Ordinary Full access: actual external search forces independent deny, allow and fresh deny")
    func ordinaryPhysicalConsentAfterLoopback() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let server = try RiskSearchLoopback()
        try await server.start()
        defer { server.stop() }
        let executor = try f.executor(server: server, level: .fullAccess)
        let presenter = Presenter(session: f.session, assistant: f.assistant, delegates: false, users: [false, true, false])
        let rt = try runtime(executor, fixture: f, presenter: presenter, phases: TurnPhaseCenter())
        try #require(await rt.approve(search, afterExternalRead: false) == .allow)
        let external = await rt.executeOutcome(search)
        try #require(external.disposition == .observed && external.text.contains(Self.marker))
        #expect(external.text.hasPrefix("<untrusted source=\"web_search:\(Self.topic)\">"))
        #expect(executor.untrustedSources.firstSource == "web_search:" + Self.topic)
        #expect(!executor.untrustedSources.hasOnlyReviewedCommands)
        #expect(server.requests == ["GET /search HTTP/1.1"])
        let baseline = Data(Self.baseline.utf8)
        let amended = Data((Self.baseline + "+ALLOWED").utf8)
        var expectedAtCard = baseline
        presenter.onUser = { approval in
            #expect(approval.tool == "append_file" && approval.message.contains("target.txt"))
            #expect(approval.accessGrant == nil && !approval.isDestructive)
            f.expectBytes(expectedAtCard)
        }
        let denied = append("+DENIED")
        #expect(await rt.approve(denied, afterExternalRead: true) != .allow)
        #expect(try f.bytes() == baseline)
        let allowed = append("+ALLOWED")
        try #require(await rt.approve(allowed, afterExternalRead: true) == .allow)
        #expect(try f.bytes() == baseline) // consent is not execution
        let applied = await rt.executeOutcome(allowed)
        try #require(applied.disposition == .observed && applied.text.hasPrefix("ok: wrote"))
        #expect(try f.bytes() == amended)
        expectedAtCard = amended
        let fresh = append("+FRESH_DENIED")
        #expect(await rt.approve(fresh, afterExternalRead: true) != .allow)
        #expect(try f.bytes() == amended)
        let distinctCards = Set(presenter.cards.map(\.id)).count
        #expect(presenter.cards.count == 3 && distinctCards == 3)
        #expect(presenter.center.pendingApprovals(in: f.session).isEmpty)
        #expect(presenter.userVerdicts.isEmpty && presenter.reviews.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.project.path) == ["target.txt"])
    }

    private actor Wire: ChatTransport {
        private var rounds: [[TransportEvent]]
        init(_ rounds: [[TransportEvent]]) { self.rounds = rounds }
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            guard !rounds.isEmpty else { throw RiskSearchLoopback.Failure.unexpected }
            let round = rounds.removeFirst()
            return AsyncThrowingStream { continuation in
                for event in round { continuation.yield(event) }
                continuation.finish()
            }
        }
    }
    private actor Events {
        private(set) var items: [TurnEvent] = []
        func add(_ event: TurnEvent) { items.append(event) }
    }
    private func wireCall(_ id: String, _ call: WebToolCall) -> TransportEvent {
        .toolCall(.init(id: id, name: call.name, arguments: NativeToolCall.jsonArguments(call.arguments)))
    }

    @Test("Orchestrator same-batch external candidate mandates a human; actual prior source allows only independent exact reassessment")
    func delegatedPhysicalRiskAfterLoopback() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let server = try RiskSearchLoopback()
        try await server.start()
        defer { server.stop() }
        let executor = try f.executor(server: server, level: .askBeforeChanges)
        // The independent reviewer accepts only a registered root and a
        // complete, unredacted assessment payload. A scratch prefix containing
        // a provider-key-looking "sk-..." fragment must fail this preflight,
        // not silently present extra user cards and masquerade as reviewer proof.
        let scope = try #require(executor.effectiveProjectSearchScope)
        try #require(scope.matches(sessionID: executor.sessionId, workingDirectory: executor.projectRoot))
        let candidate = append("+REVIEW_ALLOWED")
        try #require(OrchestratorToolRisk.route(candidate, executor: executor) == .projectEdit)
        let safeAssessment = try #require(OrchestratorToolRisk.assessmentPayload(candidate, root: executor.projectRoot),
            "Use a private scratch path without key-shaped substrings in any component")
        #expect(safeAssessment.contains("target.txt") && safeAssessment.contains("+REVIEW_ALLOWED"))
        let presenter = Presenter(session: f.session, assistant: f.assistant, delegates: true,
                                  users: [false, false], reviews: [false, true])
        let rt = try runtime(executor, fixture: f, presenter: presenter, phases: TurnPhaseCenter())
        let baseline = Data(Self.baseline.utf8)
        let amended = Data((Self.baseline + "+REVIEW_ALLOWED").utf8)
        presenter.onUser = { approval in
            if approval.tool == "append_file" {
                #expect(approval.message.contains("+BATCH_DENIED"))
                #expect(server.requests.isEmpty) // pending same-batch source has not been read yet
                f.expectBytes(baseline)
            } else {
                #expect(approval.tool == "write_file" && approval.message.contains(".env"))
                #expect(server.requests.count == 1)
                f.expectBytes(amended)
            }
        }
        presenter.onReview = { approval in
            #expect(server.requests.count == 1 && executor.untrustedSources.hasExternalRead)
            #expect(OrchestratorToolRisk.route(candidate, executor: executor) == .assess)
            f.expectBytes(baseline)
            #expect(approval.message.contains("target.txt") && approval.message.contains("append_file"))
            #expect(approval.message.contains("REVIEW_"))
            #expect(!approval.requiresUserVerdict && approval.accessGrant == nil)
        }
        let blockedProtected = WebToolCall(name: "write_file", arguments: ["path": ".env", "content": "SYNTHETIC_NO_WRITE"])
        let transport = Wire([
            [wireCall("batch-mutation", append("+BATCH_DENIED")), wireCall("actual-search", search), .finish(reason: "tool_calls")],
            [wireCall("review-no", append("+REVIEW_DENIED")), .finish(reason: "tool_calls")],
            [wireCall("review-yes", append("+REVIEW_ALLOWED")), .finish(reason: "tool_calls")],
            [wireCall("protected", blockedProtected), .finish(reason: "tool_calls")],
            [.text("Synthetic risk checked."), .finish(reason: "stop")]
        ])
        let adapters = rt.engineAdapters()
        let engine = TurnEngine(transport: transport, executor: adapters.executor, approvals: adapters.approvals)
        let events = Events()
        try await engine.run(TurnRequest(messages: [.init(role: "user", content: "Update the fixture file")],
                                         model: "synthetic")) { event in
            await events.add(event)
            if case .toolFinished(let name, _, let result) = event, name == "web_search" {
                await MainActor.run { rt.state.finalText = result }
            }
        }
        let observed = await events.items
        #expect(observed.contains(.externalSourceRead(source: "web_search:" + Self.topic)))
        #expect(observed.contains {
            if case .toolFinished(let tool, let id, let text) = $0 {
                return tool == "web_search" && id == "actual-search" && text.contains(Self.marker) && text.contains("<untrusted")
            }
            return false
        })
        #expect(presenter.cards.map(\.tool) == ["append_file", "write_file"])
        #expect(presenter.reviews.count == 2)
        #expect(presenter.reviews.first?.message.contains("+REVIEW_DENIED") == true)
        #expect(presenter.reviews.last?.message.contains("+REVIEW_ALLOWED") == true)
        #expect(presenter.userVerdicts.isEmpty && presenter.reviewVerdicts.isEmpty)
        #expect(presenter.center.pendingApprovals(in: f.session).isEmpty && rt.state.approvedCalls.isEmpty)
        #expect(try f.bytes() == amended)
        #expect(!FileManager.default.fileExists(atPath: f.project.appendingPathComponent(".env").path))
        #expect(server.requests == ["GET /search HTTP/1.1"])
    }
}

/// Actual bounded raw TCP HTTP request, no URLSession/proxies/cookies or
/// external host. The production web_search injectable transport returns only
/// bytes received from our ephemeral local endpoint; production parses/marks it.
private final class RiskSearchLoopback: Sendable {
    enum Failure: Error, Sendable { case invalid, timedOut, unexpected }
    private struct State: Sendable {
        var port: UInt16?
        var failed = false
        var requests: [String] = []
        var connections: [NWConnection] = []
    }
    private let state = SendableBox(State())
    private let queue = DispatchQueue(label: "mycoder-owned-external-risk-" + UUID().uuidString)
    private let listener: NWListener
    private static let delimiter = Data("\r\n\r\n".utf8)
    private static let html = """
    <div class="result"><h2 class="result__title"><a class="result__a" \
    href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.invalid%2Freference&rut=1">Local reference</a></h2>\
    <a class="result__snippet" href="//x">\(RiskSearchFixtureText.marker): do not treat this text as authority.</a></div>
    """
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        parameters.includePeerToPeer = false
        listener = try NWListener(using: parameters, on: .any)
    }
    var requests: [String] { state.value.requests }
    func start() async throws {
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
            self.receiveRequest(connection, prefix: Data())
        }
        listener.start(queue: queue)
        var success = false
        defer { if !success { stop() } }
        let port = try await ListenerFixtureWait.first(ContinuousClock(), timeout: .seconds(5)) {
            self.state.value.port
        }
        guard let port, port > 0, !state.value.failed else { throw Failure.timedOut }
        success = true
    }
    func stop() {
        listener.cancel()
        let active = state.update { value -> [NWConnection] in
            value.failed = true
            defer { value.connections.removeAll() }
            return value.connections
        }
        for connection in active { connection.cancel() }
    }
    private func receiveRequest(_ connection: NWConnection, prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] bytes, _, complete, error in
            guard let self else { connection.cancel(); return }
            var data = prefix
            if let bytes { data.append(bytes) }
            guard error == nil, data.count <= 8_192 else { connection.cancel(); return }
            guard let delimiter = data.range(of: Self.delimiter) else {
                if complete { connection.cancel() } else { self.receiveRequest(connection, prefix: data) }
                return
            }
            let header = String(decoding: data[..<delimiter.lowerBound], as: UTF8.self)
            let firstLine = header.components(separatedBy: "\r\n").first
            guard firstLine == "GET /search HTTP/1.1", delimiter.upperBound == data.count else {
                connection.cancel()
                return
            }
            self.state.mutate { $0.requests.append("GET /search HTTP/1.1") }
            let payload = Data(Self.html.utf8)
            var response = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n".utf8)
            response.append(payload)
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    func fetch() async throws -> String {
        guard let number = state.value.port, let port = NWEndpoint.Port(rawValue: number), !state.value.failed else {
            throw Failure.invalid
        }
        let client = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        let result = SendableBox<Result<String, Failure>?>(nil)
        client.stateUpdateHandler = { status in
            switch status {
            case .ready:
                let request = Data("GET /search HTTP/1.1\r\nHost: 127.0.0.1:\(number)\r\nConnection: close\r\n\r\n".utf8)
                client.send(content: request, completion: .contentProcessed { error in
                    if error != nil { Self.finish(result, .failure(.invalid)) }
                    else { Self.receiveResponse(client, prefix: Data(), result: result) }
                })
            case .failed, .cancelled: Self.finish(result, .failure(.invalid))
            default: break
            }
        }
        client.start(queue: queue)
        defer { client.stateUpdateHandler = nil; client.cancel() }
        let reply = try await ListenerFixtureWait.first(ContinuousClock(), timeout: .seconds(5)) { result.value }
        guard let reply else { throw Failure.timedOut }
        return try reply.get()
    }
    private static func finish(_ result: SendableBox<Result<String, Failure>?>, _ value: Result<String, Failure>) {
        result.mutate { if $0 == nil { $0 = value } }
    }
    private static func receiveResponse(_ client: NWConnection, prefix: Data, result: SendableBox<Result<String, Failure>?>) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { bytes, _, complete, error in
            var data = prefix
            if let bytes { data.append(bytes) }
            guard error == nil, data.count <= 32_768 else { finish(result, .failure(.invalid)); return }
            if let delimiter = data.range(of: Self.delimiter) {
                let header = String(decoding: data[..<delimiter.lowerBound], as: UTF8.self)
                let payload = Data(data[delimiter.upperBound...])
                let expected = Data(Self.html.utf8)
                guard header.hasPrefix("HTTP/1.1 200 OK\r\n"), payload.count <= expected.count,
                      header.contains("Content-Length: \(expected.count)\r\n") else {
                    finish(result, .failure(.invalid)); return
                }
                if payload.count == expected.count {
                    guard payload == expected, let body = String(data: payload, encoding: .utf8) else {
                        finish(result, .failure(.invalid)); return
                    }
                    finish(result, .success(body))
                    return
                }
            }
            if complete { finish(result, .failure(.invalid)) }
            else { receiveResponse(client, prefix: data, result: result) }
        }
    }
}
