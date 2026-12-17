import Foundation

/// Нативный вызов инструмента из `delta.tool_calls` (книга, п. 2.1).
///
/// Провайдер присылает вызов кусками: id и имя один раз, аргументы (JSON)
/// по частям. После склейки вызов уходит в тот же путь исполнения, что и
/// текстовый: цикл не знает, откуда пришёл вызов.
package struct NativeToolCall: Equatable, Sendable {
    package var id: String
    package var name: String
    package var arguments: String

    package init(id: String = "", name: String = "", arguments: String = "") {
        self.id = id
        self.name = name
        self.arguments = arguments
    }

    /// - Input: нет.
    /// - Output: аргументы как словарь строк (общий путь исполнения).
    /// - What: разбирает накопленный JSON; значения-не строки приводятся к
    ///   тексту, битый JSON даёт пустой словарь.
    /// - Dependencies: `JSONSerialization`.
    package func emulatedArguments() -> [String: String] {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var result: [String: String] = [:]
        for (key, value) in object {
            switch value {
            case let text as String: result[key] = text
            case let bool as Bool: result[key] = bool ? "true" : "false"
            case let number as NSNumber: result[key] = number.stringValue
            case is NSNull: break
            default:
                if let data = try? JSONSerialization.data(withJSONObject: value),
                   let text = String(data: data, encoding: .utf8) {
                    result[key] = text
                }
            }
        }
        return result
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

    /// - Input: массив `delta.tool_calls` из одного SSE-чанка.
    /// - Output: true, если что-то принято.
    /// - What: растягивает список до index, дописывает id/имя/аргументы.
    /// - Dependencies: нет.
    @discardableResult
    package mutating func ingest(_ rawCalls: [[String: Any]]) -> Bool {
        var changed = false
        for raw in rawCalls {
            let index = (raw["index"] as? NSNumber)?.intValue ?? 0
            guard index >= 0 else { continue }
            while calls.count <= index {
                calls.append(NativeToolCall())
            }
            if let id = raw["id"] as? String, !id.isEmpty {
                calls[index].id = id
            }
            if let function = raw["function"] as? [String: Any] {
                if let name = function["name"] as? String, !name.isEmpty {
                    calls[index].name = name
                }
                if let chunk = function["arguments"] as? String, !chunk.isEmpty {
                    calls[index].arguments += chunk
                }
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
