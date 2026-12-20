import Foundation

/// Нативный вызов инструмента из `delta.tool_calls` (книга, п. 2.1).
///
/// Провайдер присылает вызов кусками: id и имя один раз, аргументы (JSON)
/// по частям. После склейки вызов уходит в тот же путь исполнения, что и
/// текстовый: цикл не знает, откуда пришёл вызов.
package struct NativeToolCall: Equatable, Sendable {
    package enum ArgumentSource: Equatable, Sendable {
        case native
        case emulated
    }

    package var id: String
    package var name: String
    package var arguments: String
    package let argumentSource: ArgumentSource

    package init(id: String = "", name: String = "", arguments: String = "",
                 argumentSource: ArgumentSource = .native) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.argumentSource = argumentSource
    }

    /// - Input: нет.
    /// - Output: аргументы как словарь строк (общий путь исполнения).
    /// - What: разбирает накопленный JSON; значения-не строки приводятся к
    ///   тексту, битый JSON даёт пустой словарь.
    /// - Dependencies: `structuredArguments`, `JSONValue.argumentText`.
    package func emulatedArguments() -> [String: String] {
        structuredArguments()?.compactMapValues(\.argumentText) ?? [:]
    }

    /// - Input: the complete JSON argument string carried by this call.
    /// - Output: a JSON object, or nil for a malformed/non-object value.
    /// - What: keeps native strings, nulls and compound values intact.
    /// - Dependencies: JSONValue.
    package func structuredArguments() -> [String: JSONValue]? {
        JSONValue.parsedIfJSON(Data(arguments.utf8))?.objectValue
    }

    /// - Input: аргументы инструмента.
    /// - Output: JSON-строка аргументов ({} при ошибке).
    /// - What: один разбор на все транспорты вместо try? на месте вызова.
    /// - Dependencies: `JSONSerialization`.
    package static func jsonArguments(_ arguments: [String: String]) -> String {
        do {
            let data = try JSONSerialization.data(withJSONObject: arguments)
            return String(data: data, encoding: .utf8) ?? "{}"
        } catch {
            return "{}"
        }
    }

    /// Готов ли вызов к исполнению: есть имя.
    package var isComplete: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Склейка потоковых `delta.tool_calls` по index (книга, п. 2.1): аргументы
/// приходят десятками кусков, два вызова могут идти параллельно.
package struct NativeToolCallAccumulator: Equatable, Sendable {
    package private(set) var calls: [NativeToolCall] = []

    package init() {}

    /// - Input: куски вызовов `delta.tool_calls` из одного SSE-чанка.
    /// - Output: true, если что-то принято.
    /// - What: растягивает список до index, дописывает id/имя/аргументы.
    /// - Dependencies: `ToolCallDelta`.
    @discardableResult
    package mutating func ingest(_ deltas: [ToolCallDelta]) -> Bool {
        var changed = false
        for delta in deltas {
            let index = delta.index ?? 0
            guard index >= 0 else { continue }
            while calls.count <= index {
                calls.append(NativeToolCall())
            }
            if let id = delta.id, !id.isEmpty {
                calls[index].id = id
            }
            if let name = delta.name, !name.isEmpty {
                calls[index].name = name
            }
            if let chunk = delta.arguments, !chunk.isEmpty {
                calls[index].arguments += chunk
            }
            changed = true
        }
        return changed
    }

    /// - Input: нет.
    /// - Output: только вызовы с именем (пустые слоты index отбрасываются).
    /// - What: готовые к исполнению нативные вызовы после склейки.
    /// - Dependencies: `NativeToolCall.isComplete`.
    package func completeCalls() -> [NativeToolCall] {
        calls.filter(\.isComplete)
    }
}
