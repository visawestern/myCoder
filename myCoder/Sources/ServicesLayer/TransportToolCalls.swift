import Foundation
import MyCoderCore

/// Вызовы инструментов одного ответа модели (книга, п. 2.1).
///
/// Нативный ответ (`tool_calls`) и текстовая эмуляция (```tool) — два разных
/// протокола. Раньше транспорты отдавали и нативные вызовы, и блоки,
/// найденные в тексте того же ответа: если модель дублировала вызов прозой
/// с блоком, действие исполнялось дважды.
package enum TransportToolCalls {
    /// - Input: нативные вызовы ответа, его текст и причина конца.
    /// - Output: вызовы к исполнению.
    /// - What: при нативных вызовах текст как протокол не читается; без них
    ///   разбираются завершённые текстовые блоки, но не у ответа, оборванного
    ///   лимитом вывода (обрезанный вызов не исполняется, п. 1.1).
    /// - Dependencies: `WebToolProtocolEmulator.parseToolCalls`,
    ///   `StreamContinuationLogic.isCutByOutputLimit`, `NativeToolCall`.
    package static func resolve(native: [NativeToolCall], content: String,
                                finishReason: String?) -> [NativeToolCall] {
        guard !StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) else { return [] }
        guard native.isEmpty else { return native }
        return WebToolProtocolEmulator.parseToolCalls(from: content).map { call in
            NativeToolCall(id: UUID().uuidString, name: call.name,
                           arguments: NativeToolCall.jsonArguments(call.arguments))
        }
    }

    /// - Input: история, в которой до отказа провайдера могли быть нативные вызовы.
    /// - Output: та же история без tool_calls и роли tool.
    /// - What: связывает уже полученные результаты с именами инструментов без повторного исполнения.
    /// - Dependencies: WebToolProtocolEmulator.formatToolResult.
    package static func textHistory(_ messages: [DirectChatMessage]) -> [DirectChatMessage] {
        var names = [String: String]()
        return messages.compactMap { message in
            if let calls = message.toolCalls, !calls.isEmpty {
                for call in calls { names[call.id] = call.name }
                guard !message.content.isEmpty || message.parts != nil else { return nil }
                return DirectChatMessage(role: "assistant", content: message.content, parts: message.parts)
            }
            guard message.role == "tool" else { return message }
            let name = names[message.toolCallID ?? ""] ?? "tool"
            return DirectChatMessage(role: "user", content:
                WebToolProtocolEmulator.formatToolResult(name: name, result: message.content))
        }
    }
}
