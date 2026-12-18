import Foundation

import MyCoderCore
import MyCoderStorage
extension NetworkInterceptor {
    /// - Input: endpoint, cookies, сообщение.
    /// - Output: собранный URLRequest.
    /// - What: собирает URL и тело запроса; при битом URL отдаёт about:blank.
    /// - Dependencies: `ChatAPIEndpoint`, `BrowserCookie`.
    public static func buildDirectRequest(
        endpoint: ChatAPIEndpoint,
        cookies: [BrowserCookie],
        message: String
    ) -> URLRequest {
        guard let url = URL(string: endpoint.url) else {
            var fallback = URLRequest(url: URL(string: "about:blank")!)
            // Даже fallback-запрос не должен нести дефолтный 60-секундный
            // таймаут: политика ожидания одна для всех путей (owner directive
            // 2026-12-03).
            fallback.timeoutInterval = ChatNetworkTimeouts.noTimeout
            return fallback
        }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method

        // Set headers
        for (key, value) in endpoint.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        // Handle ConnectRPC endpoints (Kimi)
        let isConnectRPC = endpoint.url.contains("kimi.gateway.chat") || endpoint.url.contains("ChatService")
        
        // Ensure Content-Type is set
        if request.value(forHTTPHeaderField: "Content-Type") == nil {
            if isConnectRPC {
                request.setValue("application/connect+json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/connect+json", forHTTPHeaderField: "Accept")
            } else {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }

        // Set cookies
        if !cookies.isEmpty {
            let cookieHeader = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        // Set auth token
        if let token = endpoint.authToken, let location = endpoint.authLocation {
            if location == "Authorization" {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
        }

        // Build body
        let body: String
        if isConnectRPC {
            // Kimi ConnectRPC JSON format
            let connectBody: [String: Any] = [
                "message": [
                    "chat_id": "",  // Will be filled by server if empty
                    "type": 1,  // CHAT_TYPE_CHAT = 1
                    "message": message,
                    "tools": [],
                    "options": [
                        "model": "kimi",
                        "temperature": 0.7,
                        "top_p": 0.9
                    ],
                    "kimiplus_id": "",
                    "scenario": "",
                    "voice_id": "",
                    "enable_search": false,
                    "model": "kimi"
                ]
            ]
            if let data = try? JSONSerialization.data(withJSONObject: connectBody, options: []),
               let jsonString = String(data: data, encoding: .utf8) {
                body = jsonString
            } else {
                body = "{}"
            }
        } else {
            // Standard template replacement. `{{message}}` stands inside a JSON
            // string, so the message is JSON-escaped first: a quote, newline
            // or backslash in it would otherwise break the body or inject
            // fields (audit 2026-12-11, F22).
            body = fillBodyTemplate(endpoint.bodyTemplate, message: message)
        }
        
        request.httpBody = body.data(using: .utf8)

        // Web-модель тоже может отвечать минутами: не обрываем запрос
        // собственным таймаутом (owner directive 2026-12-03).
        request.timeoutInterval = ChatNetworkTimeouts.noTimeout

        return request
    }

    /// - Input: шаблон тела запроса и текст сообщения.
    /// - Output: тело с подставленным сообщением.
    /// - What: в JSON-шаблоне (начинается с `{` или `[`) сообщение
    ///   подставляется экранированным для строки JSON; в остальных — как есть.
    /// - Dependencies: `jsonStringContent`.
    package static func fillBodyTemplate(_ template: String, message: String) -> String {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let isJSON = trimmed.hasPrefix("{") || trimmed.hasPrefix("[")
        let value = isJSON ? jsonStringContent(message) : message
        return template.replacingOccurrences(of: "{{message}}", with: value)
    }

    /// - Input: произвольный текст.
    /// - Output: этот текст, экранированный для вставки между кавычками
    ///   строки JSON (без самих кавычек).
    /// - What: кодирует строку как JSON-фрагмент и снимает внешние кавычки.
    /// - Dependencies: JSONEncoder.
    package static func jsonStringContent(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(text),
              let quoted = String(data: data, encoding: .utf8),
              quoted.count >= 2 else { return "" }
        return String(quoted.dropFirst().dropLast())
    }

    // MARK: - Private Helpers

    /// Build a body template by replacing message content with placeholder
    /// - Input: `body` — String?
    /// - Output: String
    /// - What: Build a body template by replacing message content with placeholder
    /// - Dependencies: `JSONSerialization.jsonObject`, `JSONSerialization.data`
    package static func buildBodyTemplate(body: String?) -> String {
        guard let body = body else {
            return "{\"message\": \"{{message}}\"}"
        }

        // Try to parse as JSON and replace message field
        if let data = body.data(using: .utf8),
           var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let messageFields = ["message", "content", "prompt", "query", "input", "text", "question"]
            for field in messageFields {
                if json[field] != nil {
                    json[field] = "{{message}}"
                    if let newData = try? JSONSerialization.data(withJSONObject: json),
                       let newBody = String(data: newData, encoding: .utf8) {
                        return newBody
                    }
                }
            }
        }

        // Fallback: replace common patterns
        var template = body
        let patterns = [
            "\"message\":\\s*\"[^\"]*\"": "\"message\": \"{{message}}\"",
            "\"content\":\\s*\"[^\"]*\"": "\"content\": \"{{message}}\"",
            "\"prompt\":\\s*\"[^\"]*\"": "\"prompt\": \"{{message}}\"",
            "\"query\":\\s*\"[^\"]*\"": "\"query\": \"{{message}}\"",
            "\"input\":\\s*\"[^\"]*\"": "\"input\": \"{{message}}\"",
            "\"text\":\\s*\"[^\"]*\"": "\"text\": \"{{message}}\"",
            "\"question\":\\s*\"[^\"]*\"": "\"question\": \"{{message}}\""
        ]

        for (pattern, replacement) in patterns {
            template = template.replacingOccurrences(
                of: pattern,
                with: replacement,
                options: .regularExpression
            )
        }

        return template
    }
}
