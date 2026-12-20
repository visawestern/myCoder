import Foundation

import MyCoderCore
import MyCoderStorage
package class SSEClient {

    private let session: URLSession

    package init() { session = Self.sharedSession }

    /// - Input: session factory.
    /// - Output: client using its normal stream configuration.
    /// - What: lets tests substitute a local URLProtocol without changing the timeout policy.
    /// - Dependencies: `makeSession`.
    package init(sessionFactory: (URLSessionConfiguration) -> URLSession) {
        session = Self.makeSession(make: sessionFactory)
    }

    private var task: URLSessionDataTask?
    private var streamTask: Task<Void, Never>?
    private var buffer = ""
    private static let sharedSession = makeSession { URLSession(configuration: $0) }

    /// - Input: session factory.
    /// - Output: session using the long-running timeout policy.
    /// - What: a temporarily silent SSE connection waits for the server.
    /// - Dependencies: `ChatNetworkTimeouts`.
    private static func makeSession(make: (URLSessionConfiguration) -> URLSession) -> URLSession {
        let config = URLSessionConfiguration.default
        // Модель может молчать 5–20 минут: SSE-поток не обрываем по своему
        // таймауту, ждём закрытия соединения сервером (owner directive
        // 2026-12-03).
        config.timeoutIntervalForRequest = ChatNetworkTimeouts.noTimeout
        config.timeoutIntervalForResource = ChatNetworkTimeouts.noTimeout
        return make(config)
    }
    
    package var onEvent: ((String, [String: JSONValue]) -> Void)?
    package var isConnected: Bool { streamTask != nil }
    
    /// - Input: кусок SSE-потока.
    /// - Output: нет.
    /// - What: копит буфер и разбирает завершённые события по пустой строке.
    /// - Dependencies: `buffer`, `processEventBlock`.
    package func processSSEData(_ data: String) {
        buffer.append(data)
        
        while let range = buffer.range(of: "\n\n") {
            let eventBlock = String(buffer[..<range.lowerBound])
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            processEventBlock(eventBlock)
        }
    }
    
    /// - Input: URL и опциональный id сессии.
    /// - Output: нет.
    /// - What: сбрасывает прежнее соединение, открывает SSE-запрос и читает поток.
    /// - Dependencies: `disconnect`, `URLRequest`, `streamTask`.
    package func connect(url: URL, sessionID: String? = nil) {
        disconnect()
        
        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        
        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                // Round 29 R5: use the configured session (long SSE-friendly
                // timeouts). Round 28 set these timeouts but connect() still
                // used URLSession.shared, so the configuration never applied.
                let (bytes, response) = try await self.session.bytes(for: request)
                
                guard let httpResponse = response as? HTTPURLResponse,
                      (200...299).contains(httpResponse.statusCode) else {
                    return
                }
                
                var dataBuffer = Data()
                for try await byte in bytes {
                    guard !Task.isCancelled else { break }
                    
                    dataBuffer.append(byte)
                    
                    if byte == UInt8(ascii: "\n") {
                        if let line = String(data: dataBuffer, encoding: .utf8) {
                            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty && trimmed.hasPrefix("data: ") {
                                let jsonStr = String(trimmed.dropFirst(6))
                                await MainActor.run {
                                    self.processDataPayload(jsonStr)
                                }
                            }
                        }
                        dataBuffer.removeAll(keepingCapacity: true)
                    }
                }
            } catch {
                // Connection closed or cancelled
            }
        }
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: отменяет задачи потока и очищает ссылки.
    /// - Dependencies: `streamTask`, `task`.
    package func disconnect() {
        streamTask?.cancel()
        streamTask = nil
        task?.cancel()
        task = nil
        buffer = ""
    }
    
    /// - Input: блок события.
    /// - Output: нет.
    /// - What: берёт `data: `-строки и передаёт payload дальше.
    /// - Dependencies: `processDataPayload`.
    private func processEventBlock(_ block: String) {
        for line in block.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data: ") else { continue }
            processDataPayload(String(trimmed.dropFirst(6)))
        }
    }
    
    /// - Input: JSON-payload строки.
    /// - Output: нет.
    /// - What: разбирает событие; диагностирует сбои без тела кадра и данных декодера.
    /// - Dependencies: `JSONValue.decode`, `AppLog.reportFailure`.
    private func processDataPayload(_ jsonStr: String) {
        guard !jsonStr.isEmpty else { return } // пустой data-кадр — не ошибка разбора
        let data = Data(jsonStr.utf8)
        let json: JSONValue
        do {
            json = try JSONValue.decode(data)
        } catch {
            // A cropped preview may contain part of a registered key, and
            // decoder diagnostics may repeat arbitrary provider content.
            AppLog.reportFailure("Parse server event (\(data.count) bytes)", error: EventDecodeFailure.invalidJSON)
            return
        }
        guard let payload = json["payload"]?.objectValue,
              let type = payload["type"]?.stringValue else { return }
        onEvent?(type, payload)
    }

    private enum EventDecodeFailure: Error {
        case invalidJSON
    }
}
