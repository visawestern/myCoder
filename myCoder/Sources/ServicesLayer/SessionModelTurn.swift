import Foundation
import MyCoderCore
import MyCoderServicesLogging

/// MiMo Serve owns the history. The initial request may carry attachments,
/// subsequent requests carry only the combined output of the local tools.
package struct SessionModelTurn {
    private let sessionID: String
    private let options: MessageSendOptions
    private let client: MimoServeClient
    private let parameters: ModelCallParameters
    private let authorizeDispatch: DirectRequestDispatch.Authorization
    private let recordRequestTrace: @Sendable (String) -> Void

    /// - Input: active server session, retained client, model parameters and send options.
    /// - Output: the routing information shared by all requests in this turn.
    /// - What: pins the session across a possible local tool loop.
    /// - Dependencies: MessageSendOptions.
    package init(sessionID: String, options: MessageSendOptions,
                 client: MimoServeClient, parameters: ModelCallParameters,
                 authorizeDispatch: @escaping DirectRequestDispatch.Authorization,
                 recordRequestTrace: @escaping @Sendable (String) -> Void) {
        self.sessionID = sessionID
        self.options = options
        self.client = client
        self.parameters = parameters
        self.authorizeDispatch = authorizeDispatch
        self.recordRequestTrace = recordRequestTrace
    }

    /// - Input: original content with the captured client and model parameters.
    /// - Output: complete server responses, including structured parts.
    /// - What: submits the user message once, without interpreting it as a tool result.
    /// - Dependencies: MimoServeClient.
    package func start(parts: [MessageContentPart]) async throws -> [MimoMessageResponse] {
        try await client.sendMessage(sessionID: sessionID, parts: parts, options: options, parameters: parameters,
            authorizeDispatch: authorizeDispatch, recordRequestTrace: recordRequestTrace)
    }

    /// - Input: the dedicated reader and this turn's mounted event sink.
    /// - Output: event delivery from precisely the same captured connection.
    /// - What: the model POST and SSE GET use the same immutable client; no localhost synthesis.
    /// - Dependencies: MimoServeClient.baseURL, SSEClient and the physical owner authorization.
    @MainActor package func connectEvents(using receiver: SSEClient,
        onEvent: @escaping SSEClient.EventHandler) throws {
        try authorizeDispatch()
        let url = client.baseURL.appendingPathComponent("global").appendingPathComponent("event")
        receiver.connect(url: url, authorizeDispatch: authorizeDispatch, onEvent: ownedEventHandler(onEvent))
    }

    /// - Input: the exact same mounted event sink used by connectEvents.
    /// - Output: a callback that cannot publish after owner retirement.
    /// - What: recheck connection, storage and phase on MainActor immediately before an event mutates UI.
    /// - Dependencies: DirectRequestDispatch.Authorization, SSEClient.EventHandler.
    @MainActor package func ownedEventHandler(_ onEvent: @escaping SSEClient.EventHandler) -> SSEClient.EventHandler {
        { type, payload in
            do { try authorizeDispatch() } catch { return }
            onEvent(type, payload)
        }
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

    /// - Input: console; the client and model parameters remain captured by this turn.
    /// - Output: transport for the next block of tool results.
    /// - What: continues the server history using a single text message per round.
    /// - Dependencies: MimoServeClient.sessionReply.
    package func replyTransport(console: ChatConsole?) -> (String) async throws -> String {
        { block in
            try await client.sessionReply(sessionID: sessionID, text: block, options: options,
                                          parameters: parameters, console: console,
                                          authorizeDispatch: authorizeDispatch, recordRequestTrace: recordRequestTrace)
        }
    }
}
