import Foundation

import MyCoderCore
import MyCoderStorage
/// Result of a direct API call
package struct DirectAPIResult: Codable, Equatable {
    /// Whether the request succeeded
    package let success: Bool
    /// Response body (if any)
    package let response: String?
    /// Error message (if any)
    package let error: String?
    /// HTTP status code
    package let statusCode: Int
    /// Response headers
    package let headers: [String: String]
    /// Request duration in seconds
    package let duration: TimeInterval
    /// Whether response was streamed
    package let wasStreaming: Bool

    package init(success: Bool, response: String? = nil, error: String? = nil, statusCode: Int, headers: [String: String], duration: TimeInterval, wasStreaming: Bool) {
        self.success = success
        self.response = response
        self.error = error
        self.statusCode = statusCode
        self.headers = headers
        self.duration = duration
        self.wasStreaming = wasStreaming
    }

}

/// A parsed SSE (Server-Sent Events) event
package struct SSEEvent: Codable, Equatable {
    /// Event type (message, error, etc.)
    package let type: String
    /// Event data
    package let data: String
    /// Event ID (if any)
    package let id: String?
    /// Retry interval in milliseconds (if any)
    package let retry: Int?

    package init(type: String, data: String, id: String? = nil, retry: Int? = nil) {
        self.type = type
        self.data = data
        self.id = id
        self.retry = retry
    }

}

/// Simple logger for DirectWebAPIClient diagnostics
private struct DirectWebAPIClientLogger {
    private let prefix = "[DirectWebAPIClient]"

    /// - Input: `message` — текст лога.
    /// - Output: нет.
    /// - What: дописывает префикс и пишет в лог-файл smart send.
    /// - Dependencies: `SmartSendLogFile`, `prefix`.
    package func log(_ message: String) {
        let formatted = "\(prefix) \(message)"
        SmartSendLogFile.write(formatted)
    }
}

/// Direct API client for sending messages to web chat providers.
///
/// Sends HTTP requests directly using URLSession with cookies from the
/// AntiBrowser tab, bypassing DOM automation entirely.
///
/// ## Usage
/// ```swift
/// let cookies = await bridge.cookies()
/// let result = await DirectWebAPIClient.send(
///     message: "Hello!",
///     endpoint: endpoint,
///     cookies: cookies
/// )
/// if result.success {
///     print("Response: \(result.response ?? "")")
/// }
/// ```
///
/// ## Flow
/// 1. Extract cookies from the AntiBrowser tab
/// 2. Build URLRequest from endpoint + cookies + message
/// 3. Send via URLSession
/// 4. Handle response (JSON, SSE, etc.)
/// 5. Return DirectAPIResult
///
/// ## Error Handling
/// - 401 Unauthorized → token expired
/// - 403 Forbidden → CSRF token expired
/// - 429 Too Many Requests → rate limited
/// - 500+ → server error
/// - Timeout → network issue
/// - SSL pinning → use browser fallback
package enum DirectWebAPIClient {

    /// Default request timeout in seconds
    package static let defaultTimeout: TimeInterval = 60

    /// Maximum response body size in bytes
    package static let maxResponseBodySize = 1024 * 1024 // 1MB

    /// Logger for diagnostics
    private static let logger = DirectWebAPIClientLogger()

    // MARK: - Public API

    /// Send a message directly via API.
    ///
    /// - Parameters:
    ///   - message: Message to send
    ///   - endpoint: Chat API endpoint
    ///   - cookies: Browser cookies
    ///   - timeout: Request timeout (default: 60s)
    /// - Returns: API result with response or error
    ///
    /// ## Flow
    /// 1. Build URLRequest from endpoint
    /// 2. Add cookies and auth tokens
    /// 3. Send via URLSession
    /// 4. Parse response
    /// 5. Handle errors
    /// - Input: `message` — String, `endpoint` — ChatAPIEndpoint, `cookies` — [BrowserCookie], `timeout` — TimeInterval, `session` — URLSession
    /// - Output: DirectAPIResult
    /// - What: Send a message directly via API.
    /// - Dependencies: `ChatAPIEndpoint`, `BrowserCookie`, `TimeInterval`, `URLSession`, `DirectAPIResult`, `NetworkInterceptor.buildDirectRequest`
    public static func send(
        message: String,
        endpoint: ChatAPIEndpoint,
        cookies: [BrowserCookie],
        timeout: TimeInterval = defaultTimeout,
        session: URLSession = .shared
    ) async -> DirectAPIResult {
        let startTime = Date()
        let request = NetworkInterceptor.buildDirectRequest(
            endpoint: endpoint, cookies: cookies, message: message
        )
        
        // Only the endpoint and the body size: the body is the user's prompt
        // and the query may carry tokens, and this log is written in release
        // builds too (audit 2026-12-11, F49).
        logger.log("DirectWebAPIClient.send: endpoint=\(Self.loggableEndpoint(request.url)), method=\(request.httpMethod ?? "nil"), bodyBytes=\(request.httpBody?.count ?? 0)")

        do {
            logger.log("DirectWebAPIClient.send: starting URLSession request")
            let (data, response) = try await session.data(for: request)
            logger.log("DirectWebAPIClient.send: received response")
            let duration = Date().timeIntervalSince(startTime)

            guard let httpResponse = response as? HTTPURLResponse else {
                return DirectAPIResult(
                    success: false, response: nil,
                    error: "Invalid response type",
                    statusCode: 0, headers: [:],
                    duration: duration, wasStreaming: false
                )
            }

            let responseBody = String(data: data, encoding: .utf8)
            let responseHeaders = httpResponse.allHeaderFields as? [String: String] ?? [:]

            let success = (200...299).contains(httpResponse.statusCode)

            logger.log("DirectWebAPIClient.send: status=\(httpResponse.statusCode), success=\(success), duration=\(duration)")

            return DirectAPIResult(
                success: success,
                response: responseBody,
                error: success ? nil : "HTTP \(httpResponse.statusCode)",
                statusCode: httpResponse.statusCode,
                headers: responseHeaders,
                duration: duration,
                wasStreaming: false
            )
        } catch let error as URLError {
            let duration = Date().timeIntervalSince(startTime)
            logger.log("DirectWebAPIClient.send: URLError=\(error)")
            return DirectAPIResult(
                success: false, response: nil,
                error: "Network error: \(error.localizedDescription)",
                statusCode: 0, headers: [:],
                duration: duration, wasStreaming: false
            )
        } catch {
            let duration = Date().timeIntervalSince(startTime)
            logger.log("DirectWebAPIClient.send: Error=\(error)")
            return DirectAPIResult(
                success: false, response: nil,
                error: "Error: \(error.localizedDescription)",
                statusCode: 0, headers: [:],
                duration: duration, wasStreaming: false
            )
        }
    }

    /// Send a message and stream the response via SSE.
    ///
    /// - Parameters:
    ///   - message: Message to send
    ///   - endpoint: Chat API endpoint
    ///   - cookies: Browser cookies
    ///   - onChunk: Called for each SSE event
    /// - Returns: API result with complete response
    ///
    /// ## SSE Format
    /// ```
    /// data: {"choices":[{"delta":{"content":"Hello"}}]}
    ///
    /// data: {"choices":[{"delta":{"content":" world"}}]}
    ///
    /// data: [DONE]
    /// ```
    /// - Input: `message` — String, `endpoint` — ChatAPIEndpoint, `cookies` — [BrowserCookie], `session` — URLSession, `onChunk` — @escaping (SSEEvent) -> Void
    /// - Output: DirectAPIResult
    /// - What: Send a message and stream the response via SSE.
    /// - Dependencies: `ChatAPIEndpoint`, `BrowserCookie`, `URLSession`, `SSEEvent`, `DirectAPIResult`, `NetworkInterceptor.buildDirectRequest`
    public static func stream(
        message: String,
        endpoint: ChatAPIEndpoint,
        cookies: [BrowserCookie],
        session: URLSession = .shared,
        onChunk: @escaping (SSEEvent) -> Void
    ) async -> DirectAPIResult {
        let startTime = Date()
        let request = NetworkInterceptor.buildDirectRequest(
            endpoint: endpoint, cookies: cookies, message: message
        )

        do {
            let (bytes, response) = try await session.bytes(for: request)
            let duration = Date().timeIntervalSince(startTime)

            guard let httpResponse = response as? HTTPURLResponse else {
                return DirectAPIResult(
                    success: false, response: nil,
                    error: "Invalid response type",
                    statusCode: 0, headers: [:],
                    duration: duration, wasStreaming: true
                )
            }

            let responseHeaders = httpResponse.allHeaderFields as? [String: String] ?? [:]
            var fullResponse = ""
            var buffer = ""
            var pendingBytes: [UInt8] = []

            for try await byte in bytes {
                pendingBytes.append(byte)
                // Инкрементальный UTF-8 (F-LLM-2): символ декодируем только
                // целиком. Побайтовый String(bytes: [byte]) молча выбрасывал
                // каждый многобайтный символ (кириллица, CJK, эмодзи).
                // NB: пустой массив декодируется в "" — нужен guard !isEmpty,
                // иначе while-цикл крутится вечно на пустом буфере.
                if !pendingBytes.isEmpty,
                   let text = String(bytes: pendingBytes, encoding: .utf8) {
                    buffer.append(text)
                    pendingBytes.removeAll(keepingCapacity: true)
                }
                if pendingBytes.count > 4 {
                    // Невалидное начало длиннее любого символа — сброс к следующему.
                    pendingBytes.removeFirst()
                    if let text = String(bytes: pendingBytes, encoding: .utf8) {
                        buffer.append(text)
                        pendingBytes.removeAll(keepingCapacity: true)
                    }
                }

                // Process complete SSE events
                while let range = buffer.range(of: "\n\n") {
                    let eventStr = String(buffer[buffer.startIndex..<range.lowerBound])
                    buffer = String(buffer[range.upperBound...])

                    if let event = parseSSEEvent(eventStr) {
                        onChunk(event)
                        if event.data == "[DONE]" {
                            break
                        }
                        fullResponse += event.data
                    }
                }
            }

            let success = (200...299).contains(httpResponse.statusCode)

            return DirectAPIResult(
                success: success,
                response: fullResponse.isEmpty ? nil : fullResponse,
                error: success ? nil : "HTTP \(httpResponse.statusCode)",
                statusCode: httpResponse.statusCode,
                headers: responseHeaders,
                duration: duration,
                wasStreaming: true
            )
        } catch {
            let duration = Date().timeIntervalSince(startTime)
            return DirectAPIResult(
                success: false, response: nil,
                error: "Stream error: \(error.localizedDescription)",
                statusCode: 0, headers: [:],
                duration: duration, wasStreaming: true
            )
        }
    }

    /// Extract cookies from HTTPCookie array.
    ///
    /// - Parameter cookies: HTTP cookies
    /// - Returns: Cookie header value ("name1=value1; name2=value2")
    /// - Input: `cookies` — [HTTPCookie]
    /// - Output: String
    /// - What: Extract cookies from HTTPCookie array.
    /// - Dependencies: `HTTPCookie`
    public static func extractCookies(from cookies: [HTTPCookie]) -> String {
        cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// Convert BrowserCookie array to HTTPCookie array.
    ///
    /// - Parameter browserCookies: Browser cookies from the AntiBrowser tab
    /// - Returns: HTTPCookie array for URLSession
    /// - Input: `browserCookies` — [BrowserCookie]
    /// - Output: [HTTPCookie]
    /// - What: Convert BrowserCookie array to HTTPCookie array.
    /// - Dependencies: `BrowserCookie`, `HTTPCookie`, `HTTPCookiePropertyKey`
    public static func convertCookies(_ browserCookies: [BrowserCookie]) -> [HTTPCookie] {
        browserCookies.compactMap { cookie in
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: cookie.name,
                .value: cookie.value,
                .domain: cookie.domain,
                .path: cookie.path
            ]
            if let expires = cookie.expiresEpoch {
                properties[.expires] = Date(timeIntervalSince1970: expires)
            }
            return HTTPCookie(properties: properties)
        }
    }

    /// Parse SSE event string into SSEEvent.
    ///
    /// - Parameter eventStr: Raw SSE event string
    /// - Returns: Parsed SSEEvent
    ///
    /// ## SSE Format
    /// ```
    /// event: message
    /// data: {"choices":[{"delta":{"content":"Hello"}}]}
    /// id: evt_123
    /// retry: 5000
    /// ```
    /// - Input: `eventStr` — String
    /// - Output: SSEEvent?
    /// - What: Parse SSE event string into SSEEvent.
    /// - Dependencies: `SSEEvent`
    public static func parseSSEEvent(_ eventStr: String) -> SSEEvent? {
        let lines = eventStr.components(separatedBy: "\n")
        var eventType = "message"
        var dataParts: [String] = []
        var eventID: String?
        var retry: Int?

        for line in lines {
            if line.hasPrefix("event:") {
                eventType = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                let data = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                dataParts.append(data)
            } else if line.hasPrefix("id:") {
                eventID = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("retry:") {
                retry = Int(String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces))
            }
        }

        let data = dataParts.joined(separator: "\n")
        guard !data.isEmpty else { return nil }

        return SSEEvent(type: eventType, data: data, id: eventID, retry: retry)
    }

    /// Extract auth token from headers.
    ///
    /// - Parameters:
    ///   - headers: Response headers
    ///   - headerName: Header to extract from (default: "Authorization")
    /// - Returns: Auth token value (without "Bearer " prefix)
    /// - Input: `headers` — [String: String], `headerName` — String
    /// - Output: String?
    /// - What: Extract auth token from headers.
    /// - Dependencies: `Authorization`, `Bearer`
    public static func extractToken(from headers: [String: String], headerName: String = "Authorization") -> String? {
        guard let header = headers[headerName] else { return nil }
        if header.hasPrefix("Bearer ") {
            return String(header.dropFirst(7))
        }
        return header
    }

    /// Extract auth token from cookies.
    ///
    /// - Parameters:
    ///   - cookies: Browser cookies
    ///   - tokenName: Cookie name (e.g., "session_token")
    /// - Returns: Token value
    /// - Input: `cookies` — [BrowserCookie], `tokenName` — String
    /// - Output: String?
    /// - What: Extract auth token from cookies.
    /// - Dependencies: `BrowserCookie`
    public static func extractToken(from cookies: [BrowserCookie], tokenName: String) -> String? {
        cookies.first { $0.name == tokenName }?.value
    }

    /// - Input: the request URL.
    /// - Output: scheme, host and path only, or "nil".
    /// - What: drops the query, fragment and user info before logging.
    /// - Dependencies: URLComponents.
    package static func loggableEndpoint(_ url: URL?) -> String {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "nil"
        }
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.string ?? "nil"
    }
}
