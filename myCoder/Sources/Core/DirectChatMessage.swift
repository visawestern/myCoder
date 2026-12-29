import Foundation

/// Real OpenAI-compatible chat client for local and custom
/// providers so messages actually reach the selected model (fixes the empty-
/// response bug for non-serve providers). Body building is pure/testable; the
/// HTTP send uses an injectable transport.
package struct DirectChatMessage: Equatable, Sendable {
    package let role: String   // "user" | "assistant" | "system" | "tool"
    package let content: String

    /// E01 (Раздел 9 п.10(c)): optional OpenAI-style multimodal parts
    /// (`[{"type":"text",...},{"type":"image_url","image_url":{"url":dataURL}}]`).
    /// When present, `content` is serialized as an array so images/files
    /// actually reach the selected compatible API instead of
    /// being silently dropped. nil keeps the old plain-string contract.
    package let parts: [MessageContentPart]?

    /// Нативные вызовы инструментов в реплике ассистента (книга, п. 2.1):
    /// провайдер, поддерживающий function calling, ждёт их обратно в
    /// истории перед сообщениями роли `tool`.
    package let toolCalls: [NativeToolCall]?

    /// id вызова для сообщения роли `tool` с результатом.
    package let toolCallID: String?

    package init(role: String, content: String, parts: [MessageContentPart]? = nil,
                 toolCalls: [NativeToolCall]? = nil,
                 toolCallID: String? = nil) {
        self.role = role
        self.content = content
        self.parts = parts
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
    }

    /// Equality compares role + text; parts are attachment metadata and are
    /// intentionally not part of message identity.
    package static func == (lhs: DirectChatMessage, rhs: DirectChatMessage) -> Bool {
        lhs.role == rhs.role && lhs.content == rhs.content
    }

    /// What the body's `content` field should be: the parts array when the
    /// message carries attachments, otherwise the plain text string (keeps
    /// backward compatibility for text-only conversations).
    /// - Input: нет
    /// - Output: JSONValue
    /// - What: message carries attachments, otherwise the plain text string (keeps backward compatibility for text-only conversations).
    /// - Dependencies: `MessageContentPart.json`
    package func serializedContent() -> JSONValue {
        if let parts, !parts.isEmpty {
            return .array(parts.map(\.json))
        }
        return .string(content)
    }

    /// - Input: this exact logical message, including raw native calls and attachments.
    /// - Output: the canonical OpenAI-compatible message value.
    /// - What: shared actual POST and durable chronology encoding, no independent reconstruction.
    /// - Dependencies: serializedContent, NativeToolCall, JSONValue.
    package func openAIWireJSON() -> JSONValue {
        var entry: [String: JSONValue] = [
            "role": .string(role),
            "content": serializedContent(),
        ]
        if let calls = toolCalls, !calls.isEmpty {
            entry["tool_calls"] = .array(calls.map { call in
                [
                    "id": .string(call.id),
                    "type": "function",
                    "function": ["name": .string(call.name), "arguments": .string(call.arguments)],
                ]
            })
        }
        if let toolCallID = self.toolCallID {
            entry["tool_call_id"] = .string(toolCallID)
        }
        return .object(entry)
    }

    /// Build the OpenAI-compatible image parts for a clipboard image
    /// (reuses the data-URL convention; same contract as the ACP path).
    /// - Input: `image` — ClipboardImage
    /// - Output: [MessageContentPart]
    /// - What: Build the OpenAI-compatible image parts for a clipboard image (reuses the data-URL convention; same contract as the ACP path).
    /// - Dependencies: `ClipboardImage`, `MessagePartsBuilder.dataURL`
    package static func imageParts(for image: ClipboardImage) -> [MessageContentPart] {
        guard !image.base64.isEmpty else { return [] }
        return [.imageURL(MessagePartsBuilder.dataURL(mimeType: image.mimeType, base64: image.base64))]
    }
}
