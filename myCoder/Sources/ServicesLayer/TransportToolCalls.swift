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
        guard native.isEmpty else { return native }
        guard !StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) else { return [] }
        return WebToolProtocolEmulator.parseToolCalls(from: content).map { call in
            NativeToolCall(id: UUID().uuidString, name: call.name,
                           arguments: NativeToolCall.jsonArguments(call.arguments))
        }
    }
}
