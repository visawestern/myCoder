import Foundation

import MyCoderCore
import MyCoderStorage

/// Маршрутизация квалифицированных MCP-вызовов в живой рантайм.
extension ProjectWebToolExecutor {
    /// Выполнить MCP-вызов, если имя принадлежит подключённому рантайму.
    ///
    /// - Input: `call` — вызов модели (имя может быть в алиасной записи).
    /// - Output: nil, если это не MCP-тул; иначе настоящий результат
    ///   сервера или честный текст ошибки с qualified-именем.
    /// - What: пробует только mcp__-имена из дескрипторов рантайма;
    ///   встроенная таблица инструментов сюда не попадает.
    /// - Dependencies: `MCPToolCalling`, `WebToolProtocolEmulator.canonicalized`.
    package func runMCPCallIfApplicable(_ call: WebToolCall) -> String? {
        guard let mcpRuntime,
              let descriptor = mcpRuntime.mcpDescriptor(
                  forQualifiedName: WebToolProtocolEmulator.canonicalized(call).name)
        else { return nil }
        do {
            return try mcpRuntime.mcpCall(
                qualifiedName: descriptor.qualifiedName,
                arguments: call.arguments
            )
        } catch let error as MCPCallError {
            return "error: MCP tool \(descriptor.qualifiedName) failed: \(error.message)"
        } catch {
            return "error: MCP tool \(descriptor.qualifiedName) failed: \(error.localizedDescription)"
        }
    }
}
