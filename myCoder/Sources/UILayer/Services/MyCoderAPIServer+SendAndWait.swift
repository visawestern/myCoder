import Foundation

import MyCoderCore
import MyCoderStorage
extension MyCoderAPIServer {
    /// Sends a message like /api/send, then polls the target session's
    /// messages until the assistant turn finishes (bounded wait) and returns
    /// the conversation tail. This is the debug contract for "ask every
    /// provider a question and compare the answer".
    /// - Input: `body` — String
    /// - Output: String
    /// - What: Sends a message like /api/send, then polls the target session's messages until the assistant turn finishes (bounded wait) and returns the conversation tail. This is the debug contract for "ask every provider a question and compare the answer".
    /// - Dependencies: `JSONSerialization.jsonObject`, `NotificationCenter.default`, `Notification`, `Name`, `TimeInterval`, `SendWaitAnswerLogic.isRealAnswer`
    package func handleSendAndWait(body: String) async -> String {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? String, !message.isEmpty else {
            return jsonResponse(["error": "message is required"])
        }
        guard let appState = await Self.mainRead({ currentAppState() }) else {
            return jsonResponse(["error": "app not ready"])
        }
        let providerId = json["providerId"] as? String
        let modelId = json["modelId"] as? String
        let timeoutSec = (json["timeoutSec"] as? Int) ?? 180

        let result = await Self.mainRead {
            Self.dispatchAPISend(appState: appState, providerId: providerId,
                                 modelId: modelId, chatId: json["chatId"] as? String, message: message,
                                 headless: json["headless"] as? Bool == true)
        }
        let target: ResolvedSendTarget
        switch result {
        case .success(let resolved): target = resolved
        case .failure(let refusal): return jsonResponse(["error": refusal.rawValue])
        }

        // Poll messages until the last assistant message finishes.
        // Audit 2026-09-08: internal UI status lines ("Thinking…", "Sent via …",
        // captcha/session notices) are NOT answers. Only content the vendor
        // actually produced completes the turn — the same contract the chat UI
        // enforces via WebSendCompletionLogic.
        // БД берётся у СОСТОЯНИЯ (в проде это `.shared`): опрос должен видеть
        // сообщения той же базы, куда их пишет приложение этого состояния.
        let bridge = appState.databaseBridge
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSec))
        while Date() < deadline {
            do { try await Task.sleep(nanoseconds: 250_000_000) }
            catch { break }
            var messages = bridge.loadMessageTail(sessionId: target.chatID, take: 4)
            if let receipt = target.receipt {
                // The writer commits its row and records failure in the same MainActor turn.
                // Check after reading so a cancelled row cannot race ahead of its error.
                if let error = await Self.mainRead({ receipt.error }) {
                    return jsonResponse(["status": "error", "error": error, "chatId": target.chatID,
                                         "providerId": target.providerID, "modelId": target.modelID])
                }
                let expected = receipt.assistantID
                guard let index = messages.firstIndex(where: { $0.id == expected }) else { continue }
                messages = Array(messages[...index])
            }
            guard messages.last?.id != target.previousID else { continue }
            if let last = messages.last,
               last.role == .assistant,
               last.isFinished,
               !last.content.isEmpty,
               (target.receipt != nil || SendWaitAnswerLogic.isRealAnswer(last.content)) {
                let tail = messages.suffix(4).map { msg in
                    [
                        "role": msg.role == .user ? "user" : "assistant",
                        "content": String(msg.content.prefix(2000)),
                        "isFinished": msg.isFinished
                    ] as [String: Any]
                }
                return jsonResponse([
                    "status": "answered",
                    "chatId": target.chatID,
                    "providerId": target.providerID,
                    "modelId": target.modelID,
                    "messages": tail
                ])
            }
            // A visible error message also completes the turn.
            if let last = messages.last, last.role == .assistant, last.isFinished,
               last.content.hasPrefix("OpenCode Zen error:")
                   || last.content.hasPrefix("Web chat was not sent")
                   || last.content.hasPrefix("Web provider error:") {
                return jsonResponse([
                    "status": "error",
                    "chatId": target.chatID,
                    "providerId": target.providerID,
                    "modelId": target.modelID,
                    "error": String(last.content.prefix(1000)),
                    "messages": messages.suffix(2).map { ["role": $0.role == .user ? "user" : "assistant", "content": String($0.content.prefix(1000))] as [String: Any] }
                ])
            }
        }
        return jsonResponse([
            "status": "timeout",
            "chatId": target.chatID,
            "providerId": target.providerID,
            "modelId": target.modelID,
            "note": "no finished assistant message within \(timeoutSec)s — check /api/messages and /api/webviews"
        ])
    }
}
