import Foundation

import MyCoderCore
import MyCoderStorage

/// Маршрутизация квалифицированных MCP-вызовов в живой рантайм.
extension ProjectWebToolExecutor {
    /// - Input: exact previously captured binding and the unchanged approved raw call.
    /// - Output: actual old-session result or separate typed no-dispatch refusal.
    /// - What: never resolve the name again or fall back to another connection.
    /// - Dependencies: LiveMCPRuntime.callCapturedMCP.
    func runCapturedMCPCall(_ call: WebToolCall, binding: CapturedTurnToolAdmission.MCPBinding,
                            fence: CapturedToolExecutionFence) -> String {
        guard let runtime = mcpRuntime as? LiveMCPRuntime else {
            return fence.refuse(.denied(CapturedTurnToolAdmission.Refusal.unverifiedMCPConnection.modelText))
        }
        do {
            return try runtime.callCapturedMCP(binding, call: call)
        } catch LiveMCPRuntime.CapturedCallRefusal.staleBinding {
            return fence.refuse(.denied(CapturedTurnToolAdmission.Refusal.staleMCPBinding.modelText))
        } catch LiveMCPRuntime.CapturedCallRefusal.cancelledBeforeDispatch {
            return fence.refuse(.cancelled)
        } catch let error as MCPCallError {
            return "error: MCP tool \(binding.descriptor.qualifiedName) failed: \(error.message)"
        } catch {
            return "error: MCP tool \(binding.descriptor.qualifiedName) failed: \(error.localizedDescription)"
        }
    }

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
                call: call
            )
        } catch let error as MCPCallError {
            return "error: MCP tool \(descriptor.qualifiedName) failed: \(error.message)"
        } catch {
            return "error: MCP tool \(descriptor.qualifiedName) failed: \(error.localizedDescription)"
        }
    }
}
