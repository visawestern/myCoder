import Foundation
import Testing
@testable import MyCoderServices

@Suite("OpenCode Serve: optional messageID on the wire")
struct OpenCodeOptionalMessageIDTests {
    private struct Request: Sendable {
        let url: String
        let body: Data
    }

    private actor RecordingTransport: DirectChatTransport {
        private let status: Int
        private var requests: [Request] = []

        init(status: Int) {
            self.status = status
        }

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            requests.append(Request(url: url, body: body))
            return (status, Data(#"{"parts":[{"type":"text","text":"fixture response"}]}"#.utf8))
        }

        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }

        func posted() -> [Request] { requests }
    }

    private struct IdleEvents: OpenCodeEventSource {
        func lines(url: String, headers: [String: String]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { continuation in
                continuation.yield(#"data: {"type":"session.idle","properties":{"sessionID":"qa-session"}}"#)
                continuation.finish()
            }
        }
    }

    private let baseURL = "https://opencode-message-id.invalid"
    // Includes leading zeroes and a decomposed accent to detect normalization.
    private let fixtureID = "00017-ข่าว-e\u{301}-雪"

    @Test("POST /message: omit nil or send the exact string", arguments: [false, true])
    func send(hasID: Bool) async throws {
        let id = hasID ? fixtureID : nil
        let transport = RecordingTransport(status: 200)
        let result = try await OpenCodeServeClient.send(
            baseURL: baseURL, headers: [:], modelID: "qa-model", text: "synthetic",
            providerID: "qa-provider", sessionID: "qa-session", messageID: id, transport: transport
        )
        #expect(result.sessionID == "qa-session")
        #expect(result.content == "fixture response")
        try assertRequest(await transport.posted(), endpoint: "message", id: id)
    }

    @Test("POST /prompt_async: omit nil or send the exact string", arguments: [false, true])
    func streamSend(hasID: Bool) async throws {
        let id = hasID ? fixtureID : nil
        let transport = RecordingTransport(status: 204)
        let (session, stream) = try await OpenCodeServeClient.streamSend(
            baseURL: baseURL, headers: [:], modelID: "qa-model", text: "synthetic",
            providerID: "qa-provider", sessionID: "qa-session", messageID: id, transport: transport,
            events: IdleEvents()
        )
        #expect(session == "qa-session")
        for try await _ in stream {}
        try assertRequest(await transport.posted(), endpoint: "prompt_async", id: id)
    }

    private func assertRequest(_ requests: [Request], endpoint: String, id: String?) throws {
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.url == "\(baseURL)/session/qa-session/\(endpoint)")
        let body = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        if let id {
            let actual = try #require(body["messageID"] as? String)
            #expect(Array(actual.utf8) == Array(id.utf8))
            #expect(Set(body.keys) == ["model", "parts", "messageID"])
        } else {
            // JSON null is a present key: only absence is accepted.
            #expect(!body.keys.contains("messageID"))
            #expect(Set(body.keys) == ["model", "parts"])
        }
        let model = try #require(body["model"] as? [String: String])
        #expect(model == ["modelID": "qa-model", "providerID": "qa-provider"])
        let parts = try #require(body["parts"] as? [[String: String]])
        #expect(parts == [["type": "text", "text": "synthetic"]])
    }
}
