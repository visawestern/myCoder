import Foundation

import MyCoderCore
import MyCoderStorage

extension ProjectWebToolExecutor {
    /// - Input: task call with description and prompt.
    /// - Output: the launcher's result or a synchronous unavailable error.
    /// - What: delegates only to the launcher configured for this turn.
    /// - Dependencies: subagentLauncher. A browser session is never a model fallback.
    package func executeTask(call: WebToolCall) async -> String {
        guard let description = call.arguments["description"],
              let prompt = call.arguments["prompt"] else {
            return "error: missing description or prompt"
        }
        if let subagentLauncher {
            return await subagentLauncher(description, prompt)
        }
        return "error: sub-agent launcher is unavailable"
    }
}
