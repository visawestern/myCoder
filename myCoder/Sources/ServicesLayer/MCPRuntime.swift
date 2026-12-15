import Foundation

import MyCoderCore
import MyCoderStorage

/// Реальный рантайм MCP: подключение к серверам из `mcp.json` (stdio и
/// HTTP/SSE), получение схем `tools/list`, выполнение `tools/call`.
/// Вызовы модели приходят квалифицированными именами
/// `mcp__<server>__<tool>` через обычный эмулированный протокол и
/// маршрутизируются сюда. Ошибки оригинала честно возвращаются модели
/// и видны в спойлере вызова — ничего не синтезируется.
package struct MCPToolDescriptor: Equatable, Sendable {
    package let serverID: String
    /// Оригинальное имя тула на сервере (как в `tools/list`).
    package let name: String
    package let description: String
    /// `inputSchema` из `tools/list`, сериализованная в JSON-строку.
    package let inputSchemaJSON: String

    package init(serverID: String, name: String, description: String, inputSchemaJSON: String) {
        self.serverID = serverID
        self.name = name
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
    }

    /// Имя, которым модель вызывает тул в эмулированном протоколе.
    package var qualifiedName: String {
        MCPToolNaming.qualified(serverID: serverID, tool: name)
    }
}

/// Санитизация имён для протокола: только `[a-z0-9_]`, нижний регистр —
/// парсер моделей (`canonicalToolName`) такие имена не искажает.
package enum MCPToolNaming {
    /// - Input: `sanitize` — сырое имя сервера или тула.
    /// - Output: строка из [a-z0-9_].
    /// - What: нижний регистр; всё вне букв/цифр → «_».
    /// - Dependencies: нет.
    package static func sanitize(_ raw: String) -> String {
        String(raw.lowercased().map { character in
            (character.isLetter || character.isNumber) ? character : "_"
        })
    }

    /// - Input: `qualified` — идентификаторы сервера и тула.
    /// - Output: mcp__<server>__<tool>.
    /// - What: стабильное квалифицированное имя для эмулированного протокола.
    /// - Dependencies: sanitize.
    package static func qualified(serverID: String, tool: String) -> String {
        "mcp__\(sanitize(serverID))__\(sanitize(tool))"
    }
}

/// Ошибка MCP-вызова с человекочитаемым сообщением сервера.
package enum MCPCallError: Error, Equatable {
    /// Сервер вернул `error.message` или `isError`-результат.
    case serverMessage(String)
    /// Ответ не разбирается как JSON-RPC результат.
    case invalidResponse(String)
    /// Сервер не ответил за отведённое время.
    case timeout(String)
    /// Нет живой сессии/дескриптора для вызова.
    case notConnected(String)

    package var message: String {
        switch self {
        case .serverMessage(let text), .invalidResponse(let text),
             .timeout(let text), .notConnected(let text):
            return text
        }
    }
}

extension MCPCallError: LocalizedError {
    package var errorDescription: String? { message }
}

/// Чистые операции JSON-RPC: сборка запросов и разбор ответов
/// `tools/list` / `tools/call` (stdio-строки и HTTP/SSE тела).
package enum MCPJSONRPC {
    /// - Input: `requestObject` — id, метод и параметры JSON-RPC.
    /// - Output: объект запроса.
    /// - What: собирает jsonrpc/id/method/params.
    /// - Dependencies: нет.
    package static func requestObject(id: Int, method: String, params: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
    }

    /// - Input: `notificationObject` — метод и параметры уведомления.
    /// - Output: объект уведомления без id.
    /// - What: собирает jsonrpc/method/params.
    /// - Dependencies: нет.
    package static func notificationObject(method: String, params: [String: Any] = [:]) -> [String: Any] {
        ["jsonrpc": "2.0", "method": method, "params": params]
    }

    /// - Input: `encodeLine` — объект JSON-RPC.
    /// - Output: JSON-строка или nil.
    /// - What: сериализует объект в одну строку.
    /// - Dependencies: нет.
    package static func encodeLine(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    /// - Input: `jsonObject` — текст JSON-RPC ответа.
    /// - Output: разобранный словарь.
    /// - What: строгий разбор; мусор → MCPCallError.invalidResponse.
    /// - Dependencies: нет.
    private static func jsonObject(from text: String) throws -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPCallError.invalidResponse("неразборчивый JSON-RPC ответ: \(String(text.prefix(200)))")
        }
        return object
    }

    /// - Input: `rpcError` — разобранный ответ.
    /// - Output: ошибка сервера или nil.
    /// - What: достаёт error.message из JSON-RPC error.
    /// - Dependencies: нет.
    private static func rpcError(in object: [String: Any]) -> MCPCallError? {
        guard let error = object["error"] as? [String: Any] else { return nil }
        if let message = error["message"] as? String, !message.isEmpty {
            return .serverMessage(message)
        }
        return .serverMessage("JSON-RPC error \(error["code"] ?? "?")")
    }

    /// Дескрипторы из ответа `tools/list`.
    /// - Input: `tools` — serverID и JSON ответа tools/list.
    /// - Output: дескрипторы тулов.
    /// - What: парсит result.tools с именами, описаниями и схемами.
    /// - Dependencies: нет.
    package static func tools(serverID: String, fromJSON text: String) throws -> [MCPToolDescriptor] {
        let object = try jsonObject(from: text)
        if let error = rpcError(in: object) { throw error }
        let result = object["result"] as? [String: Any] ?? [:]
        let rawTools = result["tools"] as? [[String: Any]] ?? []
        return rawTools.compactMap { raw in
            guard let name = raw["name"] as? String, !name.isEmpty else { return nil }
            let schemaJSON: String
            if let schema = raw["inputSchema"],
               let data = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]),
               let json = String(data: data, encoding: .utf8) {
                schemaJSON = json
            } else {
                schemaJSON = "{}"
            }
            return MCPToolDescriptor(
                serverID: serverID,
                name: name,
                description: raw["description"] as? String ?? "",
                inputSchemaJSON: schemaJSON
            )
        }
    }

    /// Текст результата `tools/call`. `isError` и JSON-RPC `error`
    /// превращаются в бросок с сообщением сервера — модель и спойлер
    /// видят именно серверную причину, а не выдуманную.
    /// - Input: `callText` — JSON ответа tools/call.
    /// - Output: текст результата.
    /// - What: склеивает текстовые блоки; isError/error → бросок с сообщением сервера.
    /// - Dependencies: нет.
    package static func callText(fromJSON text: String) throws -> String {
        let object = try jsonObject(from: text)
        if let error = rpcError(in: object) { throw error }
        let result = object["result"] as? [String: Any] ?? [:]
        let content = result["content"] as? [[String: Any]] ?? []
        let joined = content.compactMap { block -> String? in
            if let text = block["text"] as? String { return text }
            if let data = try? JSONSerialization.data(withJSONObject: block),
               let json = String(data: data, encoding: .utf8) { return json }
            return nil
        }.joined()
        let isError = (result["isError"] as? NSNumber)?.boolValue
            ?? (result["isError"] as? Bool) ?? false
        if isError {
            throw MCPCallError.serverMessage(joined.isEmpty ? "MCP tool failed" : joined)
        }
        if !joined.isEmpty { return joined }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return ""
    }

    /// Извлечь JSON из HTTP-тела: чистый JSON или SSE-поток с `data:`.
    /// - Input: `extractingPayload` — тело HTTP-ответа.
    /// - Output: JSON-строка.
    /// - What: чистый JSON как есть; из SSE берёт последний data:-блок.
    /// - Dependencies: нет.
    package static func extractingPayload(fromHTTPBody body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return trimmed }
        var lastData: String?
        for line in body.components(separatedBy: "\n") where line.hasPrefix("data:") {
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload.hasPrefix("{") { lastData = payload }
        }
        return lastData ?? trimmed
    }
}

/// Типизация аргументов: протокол несёт строки, MCP ждёт JSON-типы.
/// Скаляры («5», «1.5», «true») и вложенные JSON-строки превращаются
/// в настоящие числа/bool/объекты/массивы; остальное остаётся строкой.
package enum MCPArguments {
    /// - Input: `typedObject` — строковые аргументы протокола.
    /// - Output: типизированный словарь.
    /// - What: mapValues через typedValue.
    /// - Dependencies: typedValue.
    package static func typedObject(from arguments: [String: String]) -> [String: Any] {
        arguments.mapValues(typedValue)
    }

    /// - Input: `typedValue` — одно строковое значение.
    /// - Output: типизированное значение.
    /// - What: bool/числа/вложенный JSON → настоящие типы, прочее строкой.
    /// - Dependencies: нет.
    package static func typedValue(_ raw: String) -> Any {
        if raw == "true" { return NSNumber(value: true) }
        if raw == "false" { return NSNumber(value: false) }
        if let int = Int(raw) { return NSNumber(value: int) }
        if let double = Double(raw), raw.contains(".") || raw.contains("e") || raw.contains("E") {
            return NSNumber(value: double)
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
           let data = trimmed.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) {
            return parsed
        }
        return raw
    }
}

/// Шов рантайма для исполнителя: живой клиент или фейк в тестах.
package protocol MCPToolCalling: AnyObject {
    /// - Input: `mcpDescriptor` — квалифицированное имя тула.
    /// - Output: дескриптор или nil.
    /// - What: поиск в реестре рантайма.
    /// - Dependencies: реестр дескрипторов.
    func mcpDescriptor(forQualifiedName qualifiedName: String) -> MCPToolDescriptor?
    /// - Input: `mcpCall` — квалифицированное имя и строковые аргументы.
    /// - Output: текст результата сервера.
    /// - What: выполняет живой MCP-вызов; ошибки сервера — бросок.
    /// - Dependencies: сессия сервера.
    func mcpCall(qualifiedName: String, arguments: [String: String]) throws -> String
}
