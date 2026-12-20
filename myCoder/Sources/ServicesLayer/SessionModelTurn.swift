import Foundation
import MyCoderCore
import MyCoderServicesLogging

/// MiMo Serve owns the history. The initial request may carry attachments,
/// subsequent requests carry only the combined output of the local tools.
package struct SessionModelTurn {
    private let sessionID: String
    private let options: MessageSendOptions

    /// - Input: active server session and send options.
    /// - Output: the routing information shared by all requests in this turn.
    /// - What: pins the session across a possible local tool loop.
    /// - Dependencies: MessageSendOptions.
    package init(sessionID: String, options: MessageSendOptions) {
        self.sessionID = sessionID
        self.options = options
    }

    /// - Input: server client, original content and model parameters.
    /// - Output: complete server responses, including structured parts.
    /// - What: submits the user message once, without interpreting it as a tool result.
    /// - Dependencies: MimoServeClient.
    package func start(client: MimoServeClient, parts: [MessageContentPart],
                       parameters: ModelCallParameters) async throws -> [MimoMessageResponse] {
        try await client.sendMessage(sessionID: sessionID, parts: parts, options: options, parameters: parameters)
    }

    /// - Input: server responses to the initial message.
    /// - Output: assistant text only if local execution is required.
    /// - What: avoids re-executing a tool already handled by the server.
    /// - Dependencies: SessionSendLogic, WebToolProtocolEmulator.
    package static func loopInput(from messages: [MimoMessageResponse]) -> String? {
        guard let response = SessionSendLogic.assistantResponse(from: messages) else { return nil }
        for part in response.parts ?? [] {
            if case .toolInvocation = part { return nil }
        }
        let text = response.textContent
        return WebToolProtocolEmulator.parseToolCalls(from: text).isEmpty ? nil : text
    }

    /// - Input: client and model parameters captured at the start of the tool loop.
    /// - Output: transport for the next block of tool results.
    /// - What: continues the server history using a single text message per round.
    /// - Dependencies: MimoServeClient.sessionReply.
    package func replyTransport(client: MimoServeClient, console: ChatConsole?, parameters: ModelCallParameters)
        -> (String) async throws -> String {
        { block in
            try await client.sessionReply(sessionID: sessionID, text: block, options: options,
                                          parameters: parameters, console: console)
        }
    }
}
