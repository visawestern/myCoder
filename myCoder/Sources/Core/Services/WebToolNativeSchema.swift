import Foundation

/// JSON Schema инструментов для нативного function calling (книга, п. 2.1).
///
/// Схема строится из того же описания инструмента, что видит модель в
/// текстовом протоколе: имена параметров берутся из `argumentSchema`,
/// обязательные — из `WebToolSchemaValidator.requiredArguments`. Аргументы
/// в этом рантайме строковые (`WebToolCall` хранит `[String: String]`),
/// поэтому все свойства объявлены строкой.
package enum WebToolNativeSchema {

    /// - Input: набор инструментов хода.
    /// - Output: массив описаний `tools` для OpenAI-совместимого тела.
    /// - What: каждая запись — `{type: function, function: {...}}`.
    /// - Dependencies: `schema(for:)`.
    package static func tools(for tools: [WebEmulatedTool]) -> [[String: Any]] {
        tools.map { tool in
            [
                "type": "function",
                "function": schema(for: tool, available: tools),
            ]
        }
    }

    /// - Input: инструмент.
    /// - Output: JSON Schema функции (name/description/parameters).
    /// - What: свойства строковые, обязательные из валидатора протокола.
    /// - Dependencies: `propertyNames(from:)`, `WebToolSchemaValidator`.
    package static func schema(for tool: WebEmulatedTool, available: [WebEmulatedTool] = WebEmulatedTool.allCases) -> [String: Any] {
        let required = WebToolSchemaValidator.requiredArguments(for: tool)
        var names = propertyNames(from: tool.argumentSchema)
        for name in required where !names.contains(name) { names.append(name) }
        var properties: [String: Any] = [:]
        for name in names {
            properties[name] = ["type": "string"]
        }
        return [
            "name": tool.rawValue,
            "description": tool.description(for: available),
            "parameters": [
                "type": "object",
                "properties": properties,
                "required": required,
            ],
        ]
    }

    /// - Input: строка вида `{"path": "<relative path>", "content": "<...>"}`.
    /// - Output: имена параметров в порядке появления.
    /// - What: вытаскивает ключи JSON-подобного шаблона аргументов.
    /// - Dependencies: `NSRegularExpression`.
    package static func propertyNames(from argumentSchema: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "\"([A-Za-z_][A-Za-z0-9_]*)\"\\s*:") else {
            return []
        }
        let range = NSRange(argumentSchema.startIndex..., in: argumentSchema)
        var names: [String] = []
        for match in regex.matches(in: argumentSchema, range: range) {
            guard let captured = Range(match.range(at: 1), in: argumentSchema) else { continue }
            let name = String(argumentSchema[captured])
            if !names.contains(name) { names.append(name) }
        }
        return names
    }
}

extension WebEmulatedTool {
    /// - Input: набор инструментов хода.
    /// - Output: описание схемы без ссылок на недоступные инструменты.
    /// - What: исключает рекомендацию ожидать фоновые команды при узком профиле.
    /// - Dependencies: WebEmulatedTool.description.
    package func description(for available: [WebEmulatedTool]) -> String {
        if self == .runCommand && !available.contains(.waitBackground) {
            return "Run a shell command (requires approval)."
        }
        return description
    }
}
