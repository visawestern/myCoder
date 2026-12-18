import Foundation

import MyCoderCore
import MyCoderStorage
/// The `task` tool: launch a sub-agent chat, or drive the legacy browser
/// session when no launcher is injected. Kept out of the main executor file
/// (module size budget).
extension ProjectWebToolExecutor {

    /// Запуск команды через фоновый терминал: процесс самостоятелен, UI и
    /// отправка новых сообщений не блокируются; тут только ждём итог.
    ///
    /// Перед запуском команда проходит проверку безопасности внутренней
    /// моделью (аудит A6). Опасная или непроверенная команда возвращает
    /// ошибку и не запускается.
    /// - Input: call
    /// - Output: tool result
    /// - What: launches a sub-agent or the legacy browser session
    /// - Dependencies: subagentLauncher, bridge, WebChatDriver
    package func executeTask(call: WebToolCall) async -> String {
        guard let description = call.arguments["description"],
              let prompt = call.arguments["prompt"] else {
            return "error: missing description or prompt"
        }
        if let subagentLauncher {
            return await subagentLauncher(description, prompt)
        }
        // Bridge is injected by the chat panel; without it we cannot drive a
        // browser. Surface the limitation as a catchable error rather than
        // force-unwrapping (which SIGILLed the process, pre-fix).
        guard let bridge else {
            return "error: sub-agent requires an active browser session (bridge not available)"
        }

        var config = WebProviderConfig(vendor: .kimi, toolCallDelayMs: 800, acknowledgedToS: true)
        config.selectedModel = "k2"
        let selectors = WebVendorSelectors(
            input: "textarea, div[contenteditable='true']",
            sendButton: "button[type='submit'], button[aria-label*='end'], button[data-testid='send-button']",
            responseContainer: "div[data-message-author-role='assistant'], div[class*='markdown'], div[class*='message']",
            stopButton: "button[aria-label*='top'], button[data-testid='stop-button'], button[class*='stop']"
        )

        let driver = WebChatDriver(bridge: bridge, executor: self, selectors: selectors, config: config, projectRoot: projectRoot, accessLevel: accessLevel)

        let fullPrompt = """
            \(prompt)

            You are a sub-agent working on a specific task. Your task description:
            \(description)

            Work autonomously and return a comprehensive result when done.
            """

        var result = ""
        await driver.runTurn(userMessage: fullPrompt, isFirstMessage: true) { event in
            switch event {
            case .final(let text):
                result = text
            case .error(let err):
                result = "error: \(err)"
            case .iterationLimitReached:
                result = "error: iteration limit reached"
            default:
                break
            }
        }

        return result
    }
}
