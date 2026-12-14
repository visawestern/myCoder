import Foundation

/// Real OpenAI-compatible chat client for local (Ollama/OpenCode) and custom
/// providers so messages actually reach the selected model (fixes the empty-
/// response bug for non-serve providers). Body building is pure/testable; the
/// HTTP send uses an injectable transport.
package struct DirectChatMessage: Equatable {
    package let role: String   // "user" | "assistant" | "system"
    package let content: String

    /// E01 (Раздел 9 п.10(c)): optional OpenAI-style multimodal parts
    /// (`[{"type":"text",...},{"type":"image_url","image_url":{"url":dataURL}}]`).
    /// When present, `content` is serialized as an array so images/files
    /// actually reach Ollama/OpenCode/Local Agent/custom providers instead of
    /// being silently dropped. nil keeps the old plain-string contract.
    package let parts: [[String: Any]]?

    package init(role: String, content: String, parts: [[String: Any]]? = nil) {
        self.role = role
        self.content = content
        self.parts = parts
    }

    /// Equality compares role + text; parts are attachment metadata and are
    /// intentionally not part of message identity (they don't survive as
    /// comparable JSON dictionaries).
    package static func == (lhs: DirectChatMessage, rhs: DirectChatMessage) -> Bool {
        lhs.role == rhs.role && lhs.content == rhs.content
    }

    /// What the body's `content` field should be: the parts array when the
    /// message carries attachments, otherwise the plain text string (keeps
    /// backward compatibility for text-only conversations).
    package func serializedContent() -> Any {
        if let parts, !parts.isEmpty {
            return parts
        }
        return content
    }

    /// Build the OpenAI-compatible image parts for a clipboard image
    /// (reuses the data-URL convention; same contract as the ACP path).
    package static func imageParts(for image: ClipboardImage) -> [[String: Any]] {
        guard !image.base64.isEmpty else { return [] }
        return [
            [
                "type": "image_url",
                "image_url": ["url": MessagePartsBuilder.dataURL(mimeType: image.mimeType, base64: image.base64)]
            ]
        ]
    }
}
