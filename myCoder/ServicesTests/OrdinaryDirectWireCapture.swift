import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices

/// A strictly scoped fake HTTP endpoint. It captures the actual
/// DirectChatStreamer POST bytes, not merely the TurnRequest in memory.
final class OrdinaryDirectWireCapture: Sendable {
    private struct State: Sendable {
        var requests: [Data] = []
        var refusals = 0
    }

    let host = UUID().uuidString.lowercased() + ".ordinary-direct-test.invalid"
    let script: [Data]
    private let state = SendableBox(State())
    let dispatches = SendableBox(0)

    var baseURL: String { "https://\(host)/v1" }
    var endpoint: String { baseURL + "/chat/completions" }
    var bodies: [Data] { state.value.requests }
    var refusalCount: Int { state.value.refusals }

    init(script: [Data]) { self.script = script }

    /// - Input: one framework HTTP request.
    /// - Output: the next canned SSE body or a rejected request; no network.
    /// - What: only the exact synthetic endpoint and nil-auth POST can be admitted.
    /// - Dependencies: per-capture queue and strict request body extraction.
    func respond(to request: URLRequest) -> Data? {
        guard request.url?.absoluteString == endpoint, request.httpMethod == "POST",
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Proxy-Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              let body = Self.requestBody(request), !body.isEmpty else {
            state.mutate { $0.refusals += 1 }
            return nil
        }
        return state.update { value in
            let index = value.requests.count
            value.requests.append(body)
            guard index < script.count else {
                value.refusals += 1
                return nil
            }
            return script[index]
        }
    }

    /// - Input: URLSession's body Data or stream.
    /// - Output: exact HTTP body bytes, nil on a stream read error.
    /// - What: consumes the framework-supplied body without re-encoding the request.
    /// - Dependencies: InputStream.
    private static func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        let capacity = buffer.count
        while true {
            let count = stream.read(&buffer, maxLength: capacity)
            if count < 0 { return nil }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}

/// Registered on one ephemeral URLSession only. All other URLs are refused,
/// including unexpected fallback/redirects; no real endpoint can be reached.
final class OrdinaryDirectWireProtocol: URLProtocol {
    private static let registered = SendableBox<[String: OrdinaryDirectWireCapture]>([:])

    static func makeSession(for capture: OrdinaryDirectWireCapture) -> URLSession {
        registered.mutate { $0[capture.host] = capture }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Self.self]
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        return URLSession(configuration: configuration)
    }

    static func finish(_ capture: OrdinaryDirectWireCapture) {
        registered.mutate { _ = $0.removeValue(forKey: capture.host) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host,
              let capture = Self.registered.value[host],
              let body = capture.respond(to: request),
              let response = HTTPURLResponse(url: url, statusCode: 200,
                                             httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "text/event-stream"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Test-only ChatTransport adapter. Uses actual SSE request generation,
/// accumulator, final-call resolver and existing cancellable event bridge.
/// It is deliberately NOT RotatingChatTransport or its completion fallback:
/// those currently have production singleton dependencies. No production
/// seam changes or claim of their dispatch behavior are made here.
final class OrdinaryDirectWireTransport: ChatTransport, @unchecked Sendable {
    private enum UnexpectedIteration: Error { case retry }
    private let capture: OrdinaryDirectWireCapture
    private let session: URLSession
    private let defaults: TestDefaults
    private let authorize: DirectRequestDispatch.Authorization

    init(capture: OrdinaryDirectWireCapture, session: URLSession, defaults: TestDefaults,
         authorize: @escaping DirectRequestDispatch.Authorization) {
        self.capture = capture
        self.session = session
        self.defaults = defaults
        self.authorize = authorize
    }

    func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
        let capture = capture, session = session, defaults = defaults, authorize = authorize
        return DirectTransportAttempt.events { continuation in
            let result = try await DirectChatStreamer.stream(
                baseURL: capture.baseURL, apiKey: nil,
                model: request.model, messages: request.messages, parameters: request.parameters,
                timeout: 5, maxContinuations: 0,
                tools: request.tools, requireValidToolStream: true,
                retrySleep: { _ in throw UnexpectedIteration.retry },
                quotaGate: nil, quotaProviders: [], quotaDefaults: defaults, session: session,
                authorizeDispatch: {
                    try authorize()
                    guard capture.dispatches.value < capture.script.count else {
                        throw UnexpectedIteration.retry
                    }
                },
                onDispatchStarted: {
                    capture.dispatches.mutate { $0 += 1 }
                    continuation.yield(.requestStarted)
                },
                diagnostics: .init(isEnabled: { false }, log: { _ in }),
                onUpdate: { continuation.yield(.text($0.content)) })
            try Task.checkCancellation()
            for call in TransportToolCalls.resolve(
                native: result.toolCalls, content: result.content, finishReason: result.finishReason) {
                continuation.yield(.toolCall(call))
            }
            if let usage = result.usage { continuation.yield(.usage(usage)) }
            continuation.yield(.rawEvents(result.rawEvents))
            return result
        }
    }
}
