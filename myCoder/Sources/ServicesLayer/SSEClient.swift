import Foundation

import MyCoderCore
import MyCoderStorage

@MainActor
package class SSEClient {
    package typealias EventHandler = @MainActor (String, [String: JSONValue]) -> Void
    package typealias FrameDelivery = @MainActor @Sendable (String) -> Void

    private struct Reader {
        let id: UUID
        let handler: EventHandler?
    }

    private let session: URLSession
    private var activeReader: Reader?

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
    
    package var onEvent: EventHandler?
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
    
    /// - Input: URL и опциональный id сессии, обработчик этого подключения.
    /// - Output: нет.
    /// - What: сбрасывает прежнее соединение и закрепляет обработчик за новым чтением.
    /// - Dependencies: `disconnect`, `beginReaderDelivery`, `URLRequest`.
    package func connect(url: URL, sessionID: String? = nil,
                         authorizeDispatch: DirectRequestDispatch.Authorization? = nil, onEvent handler: EventHandler? = nil) {
        disconnect()
        let deliver = beginReaderDelivery(onEvent: handler ?? onEvent)
        let session = session

        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        
        // Keep byte-by-byte work off the main actor. Only delivery returns to it.
        streamTask = Task.detached { [request, session, deliver, authorizeDispatch] in
            do {
                // Round 29 R5: use the configured session (long SSE-friendly
                // timeouts). Round 28 set these timeouts but connect() still
                // used URLSession.shared, so the configuration never applied.
                try await DirectRequestDispatch.check(authorizeDispatch)
                let (bytes, response) = try await session.bytes(for: request,
                    delegate: CapturedServeNoRedirect.delegate(for: authorizeDispatch))
                try await DirectRequestDispatch.check(authorizeDispatch)
                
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
                                await deliver(jsonStr)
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
    
    /// - Input: обработчик, привязанный к одному чтению.
    /// - Output: точка доставки на главном акторе, которую прежний читатель не может переназначить.
    /// - What: повторно проверяет поколение после перехода на главный актор, до декодирования.
    /// - Dependencies: `activeReader`, `processDataPayload`.
    package func beginReaderDelivery(onEvent handler: EventHandler?) -> FrameDelivery {
        let id = UUID()
        activeReader = Reader(id: id, handler: handler)
        return { [weak self] frame in
            guard let self, let reader = self.activeReader, reader.id == id, !Task.isCancelled else { return }
            self.processDataPayload(frame, deliver: reader.handler)
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отзывает доставку и отменяет задачи потока.
    /// - Dependencies: `activeReader`, `streamTask`, `task`.
    package func disconnect() {
        activeReader = nil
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
            processDataPayload(String(trimmed.dropFirst(6)), deliver: onEvent)
        }
    }
    
    /// - Input: JSON-payload строки и привязанный к читателю обработчик.
    /// - Output: нет.
    /// - What: разбирает событие; диагностирует сбои без тела кадра и данных декодера.
    /// - Dependencies: `JSONValue.decode`, `AppLog.reportFailure`.
    private func processDataPayload(_ jsonStr: String, deliver: EventHandler?) {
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
        deliver?(type, payload)
    }

    private enum EventDecodeFailure: Error {
        case invalidJSON
    }
}
