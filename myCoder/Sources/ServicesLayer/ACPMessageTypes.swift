import Foundation

/// ACP message types extracted to a Foundation-only file so they are unit-testable
/// without pulling in the full ACPClient (which uses URLSession async APIs not
/// available on Linux). See plan Раздел 9 Блок 2.

import MyCoderCore
import MyCoderStorage
/// A single part of a multimodal ACP message content (OpenAI-compatible).
/// Plan Раздел 9 Блок 2 п.12 — ACP must send real image bytes, not a placeholder.
package enum ACPContentPart: Equatable {
    case text(String)
    case imageURL(url: String)   // data URL or remote URL

    /// Часть в форме OpenAI-совместимого `content`.
    package var json: JSONValue {
        switch self {
        case .text(let text):
            return ["type": "text", "text": .string(text)]
        case .imageURL(let url):
            return ["type": "image_url", "image_url": ["url": .string(url)]]
        }
    }
}

package struct ACPRequestToolCallFunction {
    package let name: String
    package let arguments: String

    package init(name: String, arguments: String) {
        self.name = name
        self.arguments = arguments
    }

    /// `{name, arguments}` вызова в истории.
    package var json: JSONValue {
        ["name": .string(name), "arguments": .string(arguments)]
    }
}

package struct ACPRequestToolCall {
    package let id: String
    package let type: String
    package let function: ACPRequestToolCallFunction

    package init(id: String, type: String, function: ACPRequestToolCallFunction) {
        self.id = id
        self.type = type
        self.function = function
    }

    /// Вызов инструмента в истории.
    package var json: JSONValue {
        ["id": .string(id), "type": .string(type), "function": function.json]
    }
}

package struct ACPRequestMessage {
    package let role: String
    package let content: String
    package let toolCallID: String?
    package let toolCalls: [ACPRequestToolCall]?
    /// Multimodal content parts (text + images). When present, the serialized
    /// `content` is an array of parts instead of a plain string (plan Блок 2 п.12).
    package let contentParts: [ACPContentPart]?

    /// Сообщение в форме OpenAI-совместимого запроса.
    package var json: JSONValue {
        var object: [String: JSONValue] = ["role": .string(role)]
        if let parts = contentParts, !parts.isEmpty {
            object["content"] = .array(parts.map(\.json))
        } else {
            object["content"] = .string(content)
        }
        if let toolCallID {
            object["tool_call_id"] = .string(toolCallID)
        }
        if let toolCalls {
            object["tool_calls"] = .array(toolCalls.map(\.json))
        }
        return .object(object)
    }
    package init(role: String, content: String, toolCallID: String? = nil, toolCalls: [ACPRequestToolCall]? = nil, contentParts: [ACPContentPart]? = nil) {
        self.role = role
        self.content = content
        self.toolCallID = toolCallID
        self.toolCalls = toolCalls
        self.contentParts = contentParts
    }

}

package struct ACPRequestTool {
    package let type: String
    package let function: ACPRequestToolFunction

    package init(type: String, function: ACPRequestToolFunction) {
        self.type = type
        self.function = function
    }

    /// Описание инструмента для `tools`.
    package var json: JSONValue {
        ["type": .string(type), "function": function.json]
    }
}

package struct ACPRequestToolFunction {
    package let name: String
    package let description: String
    package let parameters: JSONValue

    package init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }

    /// `{name, description, parameters}` функции.
    package var json: JSONValue {
        ["name": .string(name), "description": .string(description), "parameters": parameters]
    }
}

/// Builds ACP chat-completion request bodies. Extracted to a Foundation-only
/// file so the body contract is unit-testable without URLSession (E06: call
/// parameters temperature/max_tokens/top_p must actually reach the model on
/// the ACP path — plan Раздел 9 п.49, they used to be silently dropped).
package enum ACPRequestBodyBuilder {
    /// - Input: модель, сообщения, агент, вариант, инструменты.
    /// - Output: тело ACP-запроса (объект JSON).
    /// - What: собирает базовые поля и мержит вариант/инструменты/ключ.
    /// - Dependencies: `ACPRequestMessage`, `merge`.
    package static func body(
        model: String,
        messages: [ACPRequestMessage],
        agent: String = "build",
        variant: String? = nil,
        tools: [ACPRequestTool]? = nil,
        apiKey: String = "",
        parameters: ModelCallParameters = ModelCallParameters()
    ) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array(messages.map(\.json)),
            "stream": false,
            "agent": .string(agent),
        ]
        merge(into: &body, variant: variant, tools: tools, apiKey: apiKey, parameters: parameters)
        return .object(body)
    }

    /// - Input: модель, сообщения, агент, вариант, инструменты.
    /// - Output: тело стримингового ACP-запроса (объект JSON).
    /// - What: как `body`, но с включённым стримингом.
    /// - Dependencies: `ACPRequestMessage`, `merge`.
    package static func streamBody(
        model: String,
        messages: [ACPRequestMessage],
        agent: String = "build",
        variant: String? = nil,
        tools: [ACPRequestTool]? = nil,
        apiKey: String = "",
        parameters: ModelCallParameters = ModelCallParameters()
    ) -> JSONValue {
        body(model: model, messages: messages, agent: agent, variant: variant,
             tools: tools, apiKey: apiKey, parameters: parameters)
            .setting("stream", to: true)
    }

    /// - Input: тело запроса и опциональные поля.
    /// - Output: нет (мутирует body).
    /// - What: добавляет вариант, инструменты, ключ и параметры вызова.
    /// - Dependencies: `ACPRequestTool`, `ModelCallParameters`.
    private static func merge(
        into body: inout [String: JSONValue],
        variant: String?,
        tools: [ACPRequestTool]?,
        apiKey: String,
        parameters: ModelCallParameters
    ) {
        if let variant {
            body["variant"] = .string(variant)
        }
        if let tools, !tools.isEmpty {
            body["tools"] = .array(tools.map(\.json))
        }
        if !apiKey.isEmpty {
            body["apiKey"] = .string(apiKey)
        }
        body.merge(ModelCallParametersStore.requestFragment(parameters)) { _, fragment in fragment }
    }
}


