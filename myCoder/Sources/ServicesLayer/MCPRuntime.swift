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
    package static func requestObject(id: Int, method: String, params: [String: JSONValue]) -> JSONValue {
        ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": .object(params)]
    }

    /// - Input: `notificationObject` — метод и параметры уведомления.
    /// - Output: объект уведомления без id.
    /// - What: собирает jsonrpc/method/params.
    /// - Dependencies: нет.
    package static func notificationObject(method: String, params: [String: JSONValue] = [:]) -> JSONValue {
        ["jsonrpc": "2.0", "method": .string(method), "params": .object(params)]
    }

    /// - Input: `encodeLine` — объект JSON-RPC.
    /// - Output: JSON-строка или nil.
    /// - What: сериализует объект в одну строку.
    /// - Dependencies: `JSONValue.encoded`.
    package static func encodeLine(_ object: JSONValue) -> String? {
        do {
            return String(decoding: try object.encoded(), as: UTF8.self)
        } catch {
            return nil
        }
    }

    /// - Input: `jsonObject` — текст JSON-RPC ответа.
    /// - Output: разобранный объект.
    /// - What: строгий разбор; мусор → MCPCallError.invalidResponse.
    /// - Dependencies: `JSONValue.decode`.
    private static func jsonObject(from text: String) throws -> [String: JSONValue] {
        let object: [String: JSONValue]?
        do {
            object = try JSONValue.decode(Data(text.utf8)).objectValue
        } catch {
            object = nil
        }
        guard let object else {
            throw MCPCallError.invalidResponse("неразборчивый JSON-RPC ответ: \(String(text.prefix(200)))")
        }
        return object
    }

    /// - Input: `rpcError` — разобранный ответ.
    /// - Output: ошибка сервера или nil.
    /// - What: достаёт error.message из JSON-RPC error.
    /// - Dependencies: нет.
    private static func rpcError(in object: [String: JSONValue]) -> MCPCallError? {
        guard let error = object["error"]?.objectValue else { return nil }
        if let message = error["message"]?.stringValue, !message.isEmpty {
            return .serverMessage(message)
        }
        return .serverMessage("JSON-RPC error \(error["code"]?.argumentText ?? "?")")
    }

    /// - Input: JSON-RPC reply to initialize.
    /// - Output: Throws for a rejected or malformed handshake.
    /// - What: Prevents publishing a catalog before session acceptance.
    /// - Dependencies: JSONValue.
    static func validateInitialization(_ text: String) throws {
        let reply = try jsonObject(from: text)
        if let error = rpcError(in: reply) { throw error }
        guard reply["result"]?.objectValue != nil else {
            throw MCPCallError.invalidResponse("Missing MCP initialize result")
        }
    }

    /// Дескрипторы из ответа `tools/list`.
    /// - Input: `tools` — serverID и JSON ответа tools/list.
    /// - Output: дескрипторы тулов.
    /// - What: парсит result.tools с именами, описаниями и схемами.
    /// - Dependencies: `JSONValue`.
    package static func tools(serverID: String, fromJSON text: String) throws -> [MCPToolDescriptor] {
        let object = try jsonObject(from: text)
        if let error = rpcError(in: object) { throw error }
        let rawTools = object["result"]?["tools"]?.arrayValue ?? []
        return rawTools.compactMap { raw in
            guard let name = raw["name"]?.stringValue, !name.isEmpty else { return nil }
            return MCPToolDescriptor(
                serverID: serverID,
                name: name,
                description: raw["description"]?.stringValue ?? "",
                inputSchemaJSON: schemaText(raw["inputSchema"])
            )
        }
    }

    /// - Input: значение `inputSchema`.
    /// - Output: JSON схемы; для отсутствующей или не-структурной схемы — `{}`.
    /// - What: схема — объект; скаляр вместо неё не публикуется как схема.
    /// - Dependencies: `JSONValue.jsonText`.
    private static func schemaText(_ schema: JSONValue?) -> String {
        switch schema {
        case .object?, .array?: return schema?.jsonText ?? "{}"
        default: return "{}"
        }
    }

    /// Текст результата `tools/call`. `isError` и JSON-RPC `error`
    /// превращаются в бросок с сообщением сервера — модель и спойлер
    /// видят именно серверную причину, а не выдуманную.
    /// - Input: `callText` — JSON ответа tools/call.
    /// - Output: текст результата.
    /// - What: склеивает текстовые блоки; isError/error → бросок с сообщением сервера.
    /// - Dependencies: `JSONValue`.
    package static func callText(fromJSON text: String) throws -> String {
        let object = try jsonObject(from: text)
        if let error = rpcError(in: object) { throw error }
        let result = object["result"]?.objectValue ?? [:]
        let content = result["content"]?.arrayValue ?? []
        let joined = content.map { $0["text"]?.stringValue ?? $0.jsonText }.joined()
        let isError = result["isError"]?.boolValue ?? ((result["isError"]?.doubleValue ?? 0) != 0)
        if isError {
            throw MCPCallError.serverMessage(joined.isEmpty ? "MCP tool failed" : joined)
        }
        if !joined.isEmpty { return joined }
        return JSONValue.object(result).jsonText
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
    package static func typedObject(from arguments: [String: String]) -> [String: JSONValue] {
        arguments.mapValues(typedValue)
    }

    /// - Input: `typedValue` — одно строковое значение.
    /// - Output: типизированное значение.
    /// - What: bool/числа/вложенный JSON → настоящие типы, прочее строкой.
    ///   Целое больше 2^53 остаётся строкой: числом оно потеряло бы точность.
    /// - Dependencies: `JSONValue.decode`.
    package static func typedValue(_ raw: String) -> JSONValue {
        if raw == "true" { return .bool(true) }
        if raw == "false" { return .bool(false) }
        if let int = Int(raw) {
            return abs(int) <= maxExactInteger ? .number(Double(int)) : .string(raw)
        }
        if let double = Double(raw), raw.contains(".") || raw.contains("e") || raw.contains("E") {
            return .number(double)
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            do {
                return try JSONValue.decode(Data(trimmed.utf8))
            } catch {
                return .string(raw) // похоже на JSON, но не JSON — отдаём как текст
            }
        }
        return .string(raw)
    }

    /// Наибольшее целое, которое `Double` хранит точно (2^53).
    private static let maxExactInteger = 9_007_199_254_740_992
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
    /// - Input: qualified tool name and the original native JSON object.
    /// - Output: server result, or an error instead of a lossy retry.
    /// - What: sends values without text-protocol coercion.
    /// - Dependencies: MCP session.
    func mcpCall(qualifiedName: String, nativeArguments: [String: JSONValue]) throws -> String
}

extension MCPToolCalling {
    /// - Input: qualified tool name and native JSON arguments.
    /// - Output: an unsupported-representation error for a text-only runtime.
    /// - What: fails closed; never guesses native argument types from display text.
    /// - Dependencies: MCPCallError.
    package func mcpCall(qualifiedName: String, nativeArguments: [String: JSONValue]) throws -> String {
        throw MCPCallError.invalidResponse("MCP runtime does not accept native JSON arguments")
    }

    /// - Input: qualified tool name and the call that was approved.
    /// - Output: result from the appropriate MCP runtime entry point.
    /// - What: only the legacy text route may apply text-to-type heuristics.
    /// - Dependencies: the two MCPToolCalling overloads.
    package func mcpCall(qualifiedName: String, call: WebToolCall) throws -> String {
        if let native = call.nativeMCPArguments {
            return try mcpCall(qualifiedName: qualifiedName, nativeArguments: native)
        }
        return try mcpCall(qualifiedName: qualifiedName, arguments: call.arguments)
    }
}
