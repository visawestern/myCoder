import Foundation
import Synchronization
import Testing

extension DirectChatStreamerSilenceTests {
    /// Фейк провайдера: каждый запрос к хосту получает следующий сценарий
    /// (последний повторяется). Сценарий играется в фоновой очереди, чтобы
    /// поток `URLProtocol` не блокировался ожиданием.
    final class ScriptedSSEProtocol: URLProtocol {
        private static let scripts = Mutex<[String: [[Step]]]>([:])
        private static let counts = Mutex<[String: Int]>([:])
        private static let bodies = Mutex<[String: [String]]>([:])
        private static let missedWaits = Mutex<[String: [Int]]>([:])
        private let stopped = Mutex(false)

        static func register(host: String, responses: [[Step]]) {
            scripts.withLock { $0[host] = responses }
            counts.withLock { $0[host] = 0 }
        }

        /// Проверяем в контексте текущего теста, не в фоновой очереди фейка.
        /// Иначе молчаливый таймаут может отпустить следующий чанк раньше проверки.
        static func finish(host: String) {
            let missed = missedWaits.withLock { $0.removeValue(forKey: host) ?? [] }
            #expect(missed.isEmpty, "Не дождались подтверждения на шагах: \(missed)")
            scripts.withLock { _ = $0.removeValue(forKey: host) }
            counts.withLock { _ = $0.removeValue(forKey: host) }
            bodies.withLock { _ = $0.removeValue(forKey: host) }
        }

        static func requestCount(host: String) -> Int {
            counts.withLock { $0[host] ?? 0 }
        }

        static func body(host: String, at index: Int) -> String? {
            bodies.withLock { all in
                guard let list = all[host], index < list.count else { return nil }
                return list[index]
            }
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".silence.mycoder.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        /// URLSession отдаёт телу запроса поток (`httpBodyStream`), а не Data.
        private static func bodyData(of request: URLRequest) -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            let size = 4096
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: size)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return data
        }

        override func startLoading() {
            let host = request.url?.host ?? ""
            let steps: [Step] = Self.scripts.withLock { all in
                guard var queue = all[host], !queue.isEmpty else { return [] }
                let next = queue.count > 1 ? queue.removeFirst() : queue[0]
                all[host] = queue
                return next
            }
            Self.counts.withLock { $0[host, default: 0] += 1 }
            let text = String(data: Self.bodyData(of: request), encoding: .utf8) ?? ""
            Self.bodies.withLock { $0[host, default: []].append(text) }
            // Capture Foundation's callback endpoint and URL before crossing
            // the queue boundary; the worker never reads the live request.
            let playback = Playback(sender: self, client: client, url: request.url)
            DispatchQueue.global().async { playback.play(steps) }
        }

        override func stopLoading() {
            stopped.withLock { $0 = true }
        }

        private var isStopped: Bool { stopped.withLock { $0 } }

        /// Narrow ownership adapter for Foundation's asynchronous URLProtocolClient
        /// callback contract: client callbacks carry the original protocol identity.
        /// URLProtocol/URLProtocolClient do not declare Sendable on every SDK.
        /// Only this private adapter crosses the dispatch boundary; the URL and
        /// endpoint are snapshotted, exactly one worker plays the script, and
        /// sender is otherwise consulted only for the mutex-protected stop flag.
        /// No inherited request/client state or mutable playback state is shared.
        private final class Playback: @unchecked Sendable {
            private let sender: ScriptedSSEProtocol
            private let client: (any URLProtocolClient)?
            private let url: URL?
            private let claimed = Mutex(false)

            init(sender: ScriptedSSEProtocol, client: (any URLProtocolClient)?, url: URL?) {
                self.sender = sender
                self.client = client
                self.url = url
            }

            func play(_ steps: [Step]) {
                // No callback holds a lock: stopLoading can race or reenter
                // through Foundation and only flips the sender's stop flag.
                let mayPlay = claimed.withLock { started in
                    guard !started else { return false }
                    started = true
                    return true
                }
                guard mayPlay else { return }
                var responded = false
                let respond = {
                    guard !responded, let url = self.url else { return }
                    responded = true
                    // Как и у настоящего SSE: URLSession должен выдавать короткие
                    // события до EOF, а не ждать данных для определения типа.
                    let response = HTTPURLResponse(
                        url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "text/event-stream"])
                    if let response {
                        self.client?.urlProtocol(self.sender, didReceive: response, cacheStoragePolicy: .notAllowed)
                    }
                }
                for (index, step) in steps.enumerated() {
                    if sender.isStopped { return }
                    switch step {
                    case .send(let text):
                        respond()
                        client?.urlProtocol(sender, didLoad: Data(text.utf8))
                    case .sendBytes(let bytes):
                        respond()
                        client?.urlProtocol(sender, didLoad: bytes)
                    case .run(let action):
                        action()
                    case .waitUntil(let condition):
                        let deadline = Date().addingTimeInterval(10)
                        while !condition(), !sender.isStopped, Date() < deadline {
                            Thread.sleep(forTimeInterval: 0.002)
                        }
                        if !sender.isStopped, !condition(), let host = url?.host {
                            ScriptedSSEProtocol.missedWaits.withLock { $0[host, default: []].append(index) }
                        }
                    case .fail(let code):
                        client?.urlProtocol(sender, didFailWithError: URLError(code))
                        return
                    }
                }
                if sender.isStopped { return }
                respond()
                client?.urlProtocolDidFinishLoading(sender)
            }
        }
    }
}
