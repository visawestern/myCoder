import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Лимит 1024 токена при записи файла 30 КиБ (книга, п. 1.1)")
struct OutputLimitLargeFileTests {
    private struct AllowWrite: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
    }

    /// Скрипт привязан к отдельному хосту. Фиксируем параметры каждого запроса
    /// и существование файла до выдачи очередной порции SSE.
    private struct Script {
        let file: URL
        let replies: [Data]
        var limits: [Int] = []
        var earlyWrite = false

        mutating func next(limit: Int) -> Data {
            let index = limits.count
            if index < replies.count - 1 && FileManager.default.fileExists(atPath: file.path) {
                earlyWrite = true
            }
            limits.append(limit)
            return replies[min(index, replies.count - 1)]
        }
    }

    private final class Provider: URLProtocol {
        static let scripts = Mutex<[String: Script]>([:])

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".mycoder.test") == true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        private func requestBody() -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: 4096)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            return data
        }

        override func startLoading() {
            let body = try? JSONSerialization.jsonObject(with: requestBody()) as? [String: Any]
            let limit = body?["max_tokens"] as? Int ?? -1
            guard let url = request.url, let host = url.host,
                  let data = Self.scripts.withLock({ $0[host]?.next(limit: limit) }),
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "text/event-stream"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func sse(_ content: String, finish: String) throws -> Data {
        let text = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": content]]]])
        let end = try JSONSerialization.data(withJSONObject: [
            "choices": [["delta": [:], "finish_reason": finish]],
            "usage": ["completion_tokens": finish == "length" ? 1024 : 512]
        ])
        return Data("data: \(String(decoding: text, as: UTF8.self))\n\ndata: \(String(decoding: end, as: UTF8.self))\n\ndata: [DONE]\n\n".utf8)
    }

    @Test("Девять обрывов внутри одного JSON, на диск попадает только целый файл")
    func writeOnceAfterNineContinuations() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("aquarium.html")
        let host = "\(UUID().uuidString.lowercased()).mycoder.test"
        let pages = (0..<10).map { index in
            let prefix = "<p>Аквариум номер \(index) "
            return prefix + String(repeating: "a", count: 3072 - prefix.utf8.count - 4) + "</p>"
        }
        var chunks = pages
        chunks[0] = "```tool\n{\"name\":\"write_file\",\"args\":{\"path\":\"aquarium.html\",\"content\":\"" + pages[0]
        chunks[9] += "\"}}\n```"
        let replies = try chunks.enumerated().map { index, chunk in
            try sse(chunk, finish: index < 9 ? "length" : "stop")
        } + [sse("Готово.", finish: "stop")]
        Provider.scripts.withLock { $0[host] = Script(file: file, replies: replies) }
        defer { Provider.scripts.withLock { $0[host] = nil } }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Provider.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let engine = TurnEngine(
            transport: DirectChatStreamTransport(baseURL: "http://\(host)/v1", apiKey: nil, session: session),
            executor: ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess),
            approvals: AllowWrite())
        let events = Mutex<[TurnEvent]>([])
        let request = TurnRequest(messages: [DirectChatMessage(role: "user", content: "Создай aquarium.html")],
                                  model: "limited", parameters: ModelCallParameters(maxTokens: 1024))
        try await engine.run(request, maxIterations: 3) { event in
            events.withLock { $0.append(event) }
        }

        let script = try #require(Provider.scripts.withLock { $0[host] })
        #expect(script.limits == Array(repeating: 1024, count: 11))
        #expect(!script.earlyWrite)
        let recorded = events.withLock { $0 }
        let writes = recorded.compactMap { event -> String? in
            guard case .toolStarted(let name, let arguments, _) = event, name == "write_file" else { return nil }
            return arguments["content"]
        }
        #expect(writes.count == 1)
        #expect(recorded.filter { $0 == .outputLimitWarning }.count == 1)
        #expect(writes.first == pages.joined())
        #expect(recorded.last == .finished(finishReason: "stop"))
        let lines = recorded.compactMap { event -> String? in
            guard case .console(let line) = event else { return nil }
            return line
        }
        #expect(lines.filter { $0.contains("finish=length") && $0.contains("continuation=") }.count == 9)
        let responseBytes = chunks.joined().utf8.count
        #expect(lines.contains { $0.contains("continuations=9") && $0.contains("bytes=\(responseBytes)") })
        #expect(lines.contains { $0.contains("bytes=30720") })
        let bytes = try Data(contentsOf: file)
        #expect(bytes.count == 30 * 1024)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "75c5e3a2dda8949280d284ff407c0ee41b1123526eec299fbf41e50995a5ac59")
    }
}
