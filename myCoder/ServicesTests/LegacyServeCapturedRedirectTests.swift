import Foundation
import Network
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices

/// Two independent, local-only ephemeral HTTP origins give URLSession its
/// actual production redirect delegate path. No URLProtocol callback or
/// real provider is involved; the target never forwards a request.
private final class LegacyServeRedirectEndpoint: Sendable {
    struct Receipt: Equatable, Sendable {
        let method: String
        let path: String
        let body: Data
    }

    enum Reply: Sendable {
        case redirect(String, location: String)
        case success(Data, contentType: String)

        var status: String {
            switch self {
            case .redirect(let status, _): status
            case .success: "200 OK"
            }
        }

        var body: Data {
            switch self {
            case .redirect: Data()
            case .success(let body, _): body
            }
        }

        var contentType: String {
            switch self {
            case .redirect: "text/plain"
            case .success(_, let contentType): contentType
            }
        }

        var locationHeader: String {
            switch self {
            case .redirect(_, let location): "Location: \(location)\r\n"
            case .success: ""
            }
        }
    }

    private enum Failure: Error { case startupTimedOut }

    private struct State: Sendable {
        var port: Int?
        var failed = false
        var receipts: [Receipt] = []
        var connections: [NWConnection] = []
        var refusals = 0
    }

    private let expectedMethod: String
    private let expectedPath: String
    private let reply: Reply
    private let listener: NWListener
    private let queue = DispatchQueue(label: "mycoder-legacy-redirect-" + UUID().uuidString)
    private let state = SendableBox(State())
    private static let delimiter = Data("\r\n\r\n".utf8)
    private static let maxBytes = 1_048_576

    init(method: String, path: String, reply: Reply) throws {
        expectedMethod = method
        expectedPath = path
        self.reply = reply
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        parameters.includePeerToPeer = false
        listener = try NWListener(using: parameters, on: .any)
    }

    var receipts: [Receipt] { state.value.receipts }
    var connectionCount: Int { state.value.connections.count }
    var refusals: Int { state.value.refusals }

    func start() async throws -> Int {
        listener.stateUpdateHandler = { [weak self] status in
            guard let self else { return }
            switch status {
            case .ready: self.state.mutate { $0.port = self.listener.port.map { Int($0.rawValue) } }
            case .failed, .cancelled: self.state.mutate { $0.failed = true }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.state.mutate { $0.connections.append(connection) }
            connection.start(queue: self.queue)
            self.receive(connection, prefix: Data())
            self.queue.asyncAfter(deadline: .now() + 10) { connection.cancel() }
        }
        listener.start(queue: queue)
        var ready = false
        defer { if !ready { stop() } }
        for _ in 0..<200 {
            let current = state.value
            if let port = current.port, port > 0, !current.failed {
                ready = true
                return port
            }
            if current.failed { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure.startupTimedOut
    }

    func stop() {
        listener.cancel()
        let connections = state.update { status -> [NWConnection] in
            status.failed = true
            defer { status.connections.removeAll() }
            return status.connections
        }
        connections.forEach { $0.cancel() }
    }

    private func receive(_ connection: NWConnection, prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] bytes, _, complete, error in
            guard let self else { connection.cancel(); return }
            var data = prefix
            if let bytes { data.append(bytes) }
            guard error == nil, data.count <= Self.maxBytes else { self.refuse(connection); return }
            guard let delimiter = data.range(of: Self.delimiter) else {
                if complete { self.refuse(connection) }
                else { self.receive(connection, prefix: data) }
                return
            }
            guard let header = String(data: data[..<delimiter.lowerBound], encoding: .utf8) else {
                self.refuse(connection); return
            }
            let lines = header.components(separatedBy: "\r\n")
            guard let line = lines.first else { self.refuse(connection); return }
            let request = line.split(separator: " ")
            guard request.count == 3, request[2] == "HTTP/1.1",
                  let length = Self.contentLength(lines), let port = self.state.value.port,
                  Self.exactHost(lines, port: port) else { self.refuse(connection); return }
            let body = Data(data[delimiter.upperBound...])
            if body.count < length && !complete { self.receive(connection, prefix: data); return }
            guard body.count == length else { self.refuse(connection); return }
            let receipt = Receipt(method: String(request[0]), path: String(request[1]), body: body)
            self.state.mutate { $0.receipts.append(receipt) }
            guard receipt.method == self.expectedMethod, receipt.path == self.expectedPath else {
                self.refuse(connection); return
            }
            self.send(connection, reply: self.reply)
        }
    }

    private static func contentLength(_ lines: [String]) -> Int? {
        guard !lines.contains(where: { $0.lowercased().hasPrefix("transfer-encoding:") }) else { return nil }
        let lengths = lines.filter { $0.lowercased().hasPrefix("content-length:") }
        if lengths.isEmpty { return 0 }
        guard lengths.count == 1,
              let length = Int(lengths[0].dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)),
              (0...maxBytes).contains(length) else { return nil }
        return length
    }

    private static func exactHost(_ lines: [String], port: Int) -> Bool {
        let values = lines.filter { $0.lowercased().hasPrefix("host:") }
        return values.count == 1 && values[0].dropFirst("host:".count).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)"
    }

    private func refuse(_ connection: NWConnection) {
        state.mutate { $0.refusals += 1 }
        let body = Data("synthetic refusal".utf8)
        send(connection, reply: .redirect("400 Bad Request", location: ""), overrideBody: body)
    }

    private func send(_ connection: NWConnection, reply: Reply, overrideBody: Data? = nil) {
        let body = overrideBody ?? reply.body
        let location = overrideBody == nil ? reply.locationHeader : ""
        var response = Data("HTTP/1.1 \(reply.status)\r\nContent-Type: \(reply.contentType)\r\nContent-Length: \(body.count)\r\n\(location)Connection: close\r\n\r\n".utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

@MainActor
@Suite("Captured legacy Serve POST and SSE cannot redirect to a foreign synthetic origin", .serialized)
struct LegacyServeCapturedRedirectTests {
    private enum Operation: String, CaseIterable, Sendable {
        case first, reply, create, abort

        var path: String {
            switch self {
            case .first, .reply: "/session/original-A/message"
            case .create: "/session"
            case .abort: "/session/original-A/abort"
            }
        }

        var body: Data {
            switch self {
            case .first, .reply:
                Data(#"{"info":{"role":"assistant"},"parts":[{"type":"text","text":"foreign synthetic response"}]}"#.utf8)
            case .create:
                Data(#"{"id":"foreign-ephemeral","slug":"foreign","projectID":"fixture","directory":"fixture","title":"synthetic"}"#.utf8)
            case .abort:
                Data("true".utf8)
            }
        }
    }

    private struct Fixture {
        let origin: LegacyServeRedirectEndpoint
        let target: LegacyServeRedirectEndpoint
        let session: URLSession
        let client: MimoServeClient

        func finish() {
            session.invalidateAndCancel()
            origin.stop()
            target.stop()
        }
    }

    private func fixture(path: String, method: String, status: String, body: Data, contentType: String) async throws -> Fixture {
        let target = try LegacyServeRedirectEndpoint(method: method, path: path,
            reply: .success(body, contentType: contentType))
        let targetPort = try await target.start()
        do {
            let origin = try LegacyServeRedirectEndpoint(method: method, path: path,
                reply: .redirect(status, location: "http://127.0.0.1:\(targetPort)\(path)"))
            let originPort = try await origin.start()
            guard originPort != targetPort else {
                origin.stop()
                throw URLError(.cannotConnectToHost)
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
            configuration.timeoutIntervalForRequest = 5
            configuration.timeoutIntervalForResource = 8
            let session = URLSession(configuration: configuration)
            return .init(origin: origin, target: target, session: session,
                client: .init(host: "127.0.0.1", port: originPort, session: session))
        } catch {
            target.stop()
            throw error
        }
    }

    private func expectSingleOrigin(_ fixture: Fixture, method: String, path: String) throws -> LegacyServeRedirectEndpoint.Receipt {
        let receipts = fixture.origin.receipts
        try #require(receipts.count == 1)
        let receipt = try #require(receipts.first)
        #expect(receipt.method == method && receipt.path == path && fixture.origin.refusals == 0)
        return receipt
    }

    private func expectNoForeignOrigin(_ fixture: Fixture) {
        #expect(fixture.target.receipts.isEmpty)
        #expect(fixture.target.connectionCount == 0 && fixture.target.refusals == 0)
    }

    private func expectFollowedOrigin(_ fixture: Fixture, method: String, path: String) throws {
        let first = try expectSingleOrigin(fixture, method: method, path: path)
        #expect(fixture.target.receipts == [first])
        #expect(fixture.target.connectionCount >= 1 && fixture.target.refusals == 0)
    }

    private func modelPOST(_ operation: Operation, fixture: Fixture,
                           authorize: DirectRequestDispatch.Authorization?) async throws {
        let options = MessageSendOptions(agent: "build", modelID: "fixture", providerID: "synthetic")
        switch operation {
        case .first, .reply:
            let human = "only synthetic original human"
            if let authorize {
                let turn = SessionModelTurn(sessionID: "original-A", options: options,
                    client: fixture.client, parameters: .init(), authorizeDispatch: authorize,
                    recordRequestTrace: { _ in })
                if operation == .first { _ = try await turn.start(parts: [.text(human)]) }
                else { _ = try await turn.replyTransport(console: nil)("only synthetic tool result") }
            } else {
                let body = operation == .first ? human : "only synthetic tool result"
                _ = try await fixture.client.sendMessage(sessionID: "original-A", parts: [.text(body)],
                    options: options, recordRequestTrace: { _ in })
            }
        case .create:
            _ = try await fixture.client.createSession(title: "synthetic", authorizeDispatch: authorize)
        case .abort:
            try await fixture.client.abortSession(id: "original-A", authorizeDispatch: authorize)
        }
    }

    @Test("Captured 307 POST refuses redirect; uncaptured nil-authorization behavior remains separate",
        arguments: Operation.allCases)
    private func capturedPOST(_ operation: Operation) async throws {
        let captured = try await fixture(path: operation.path, method: "POST", status: "307 Temporary Redirect", body: operation.body,
            contentType: "application/json")
        defer { captured.finish() }
        do {
            try await modelPOST(operation, fixture: captured, authorize: {})
            Issue.record("Captured POST accepted redirected response")
        } catch let error as MimoServeError {
            if case .httpError(let code, _) = error { #expect(code == 307) }
            else { Issue.record("Expected original redirect HTTP status, got \(error)") }
        }
        let sent = try expectSingleOrigin(captured, method: "POST", path: operation.path)
        #expect(operation == .abort ? sent.body.isEmpty : !sent.body.isEmpty)
        expectNoForeignOrigin(captured)

        let ordinary = try await fixture(path: operation.path, method: "POST", status: "307 Temporary Redirect", body: operation.body,
            contentType: "application/json")
        defer { ordinary.finish() }
        try await modelPOST(operation, fixture: ordinary, authorize: nil)
        try expectFollowedOrigin(ordinary, method: "POST", path: operation.path)
    }

    @Test("Actual captured SSE 302 cannot open synthetic foreign stream; nil authorization still may follow")
    func capturedSSE() async throws {
        let frame = Data((#"data: {"payload":{"type":"question.asked","properties":{"sessionID":"original-A"}}}"#
            + "\n\n").utf8)
        let captured = try await fixture(path: "/global/event", method: "GET", status: "302 Found", body: frame,
            contentType: "text/event-stream")
        defer { captured.finish() }
        let receiver = SSEClient(sessionFactory: { _ in captured.session })
        defer { receiver.disconnect() }
        let checks = SendableBox(0)
        var seen: [String] = []
        let turn = SessionModelTurn(sessionID: "original-A", options: .init(agent: "build"),
            client: captured.client, parameters: .init(), authorizeDispatch: { checks.mutate { $0 += 1 } },
            recordRequestTrace: { _ in })
        try turn.connectEvents(using: receiver) { type, _ in seen.append(type) }
        for _ in 0..<300 {
            if checks.value >= 3 { break } // sync admission, physical and response checks
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(checks.value >= 3)
        let opened = try expectSingleOrigin(captured, method: "GET", path: "/global/event")
        #expect(opened.body.isEmpty && seen.isEmpty)
        expectNoForeignOrigin(captured)

        let ordinary = try await fixture(path: "/global/event", method: "GET", status: "302 Found", body: frame,
            contentType: "text/event-stream")
        defer { ordinary.finish() }
        let legacyReceiver = SSEClient(sessionFactory: { _ in ordinary.session })
        defer { legacyReceiver.disconnect() }
        legacyReceiver.connect(url: ordinary.client.baseURL.appendingPathComponent("global").appendingPathComponent("event"),
            onEvent: { type, _ in seen.append(type) })
        for _ in 0..<300 {
            if !seen.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(seen == ["question.asked"])
        try expectFollowedOrigin(ordinary, method: "GET", path: "/global/event")
    }
}
