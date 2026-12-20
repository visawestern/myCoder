import Foundation

import MyCoderCore
import MyCoderStorage

/// Executes one role request over its resolved transport. HTTP kinds run
/// through the injectable `DirectChatTransport` (tests use a scripted fake);
/// MiMo Serve and ACP use their real clients, with explicit test seams that
/// production never sets. Errors are thrown as-is: no retry against another
/// provider, no silent model substitution (M1 contract).
package struct RoleRequestExecutor {
    package let context: RoleTransportContext
    package var directTransport: DirectChatTransport

    /// TEST SEAM (nil in production): replaces the real MimoServeClient call.
    package var mimoSendOverride: (@Sendable (ModelAssignment, String, [ClipboardImage], AgentMode) async throws -> ModelRoleResult)? = nil
    /// TEST SEAM (nil in production): replaces the real MimoServeClient so
    /// sendMimo's real implementation runs against an injected fake client.
    package var mimoClientFactory: (@Sendable () -> MimoServeClient)? = nil
    /// TEST SEAM (nil in production): replaces the real ACPClient so sendACP's
    /// real implementation runs against an injected fake client.
    package var acpClientFactory: (@Sendable (String, String) -> ACPClient?)? = nil
    /// TEST SEAM (nil in production): replaces the real ACPClient call.
    package var acpSendOverride: (@Sendable (ModelAssignment, String, [ClipboardImage]) async throws -> ModelRoleResult)? = nil

    package init(context: RoleTransportContext,
         directTransport: DirectChatTransport = URLSessionDirectChatTransport()) {
        self.context = context
        self.directTransport = directTransport
    }

    /// Sends one role request to exactly the assigned model.
    ///
    /// Вход: роль, назначение (provider/model/parameters), собранный текстовый
    /// вход узла, вложения (только для vision-узлов).
    /// Выход: реальный ответ модели с usage; любая недоступность — явная ошибка.
    /// Зависимости: `RoleTransportResolver`, `DirectChatClient`,
    /// `MimoServeClient`, `ACPClient`.
    /// - Input: `role` — ModelRole, `assignment` — ModelAssignment, `input` — String, `images` — [ClipboardImage]
    /// - Output: ModelRoleResult
    /// - What: Sends one role request to exactly the assigned model.
    /// - Dependencies: `ModelRole`, `ModelAssignment`, `ClipboardImage`, `ModelRoleResult`, `RoleTransportResolver.kind`, `ModelRoutingError.imagesUnsupported`
    package func send(role: ModelRole,
              assignment: ModelAssignment,
              input: String,
              images: [ClipboardImage] = []) async throws -> ModelRoleResult {
        try Task.checkCancellation()
        let kind = RoleTransportResolver.kind(for: assignment, context: context)
        let result: ModelRoleResult
        switch kind {
        case .openAICompatible(let baseURL, let apiKey, let model):
            result = try await sendOpenAI(
                baseURL: baseURL, apiKey: apiKey, model: model,
                assignment: assignment, input: input, images: images
            )
        case .mimoServe:
            if let mimoSendOverride {
                result = try await mimoSendOverride(assignment, input, images, context.agentMode)
            } else {
                result = try await sendMimo(assignment: assignment, input: input, images: images)
            }
        case .acp(let baseURL, let apiKey, let model):
            if let acpSendOverride {
                result = try await acpSendOverride(assignment, input, images)
            } else {
                result = try await sendACP(
                    baseURL: baseURL, apiKey: apiKey, model: model,
                    assignment: assignment, input: input, images: images
                )
            }
        case .unresolved:
            throw ModelRoutingError.unavailableProvider(providerID: assignment.providerID)
        }
        // A non-streaming provider may still return after Stop. Do not let
        // that answer reach the role tool loop or appear as a completed turn.
        try Task.checkCancellation()
        return result
    }

    /// OpenAI-compatible one-shot with real multimodal parts for vision.
    ///
    /// Вход: endpoint/key/model из резолвера, параметры назначения, текст,
    /// изображения. Выход: текст, reasoning, usage и сырой ответ провайдера.
    /// Зависимости: `DirectChatClient.send`, `DirectChatMessage.imageParts`.
    /// - Input: `baseURL` — String, `apiKey` — String?, `model` — String, `assignment` — ModelAssignment, `input` — String, `images` — [ClipboardImage]
    /// - Output: ModelRoleResult
    /// - What: OpenAI-compatible one-shot with real multimodal parts for vision.
    /// - Dependencies: `ModelAssignment`, `ClipboardImage`, `ModelRoleResult`, `DirectChatMessage`, `DirectChatMessage.imageParts`, `DirectChatClient.send`
    private func sendOpenAI(baseURL: String,
                            apiKey: String?,
                            model: String,
                            assignment: ModelAssignment,
                            input: String,
                            images: [ClipboardImage]) async throws -> ModelRoleResult {
        let message: DirectChatMessage
        if images.isEmpty {
            message = DirectChatMessage(role: "user", content: input)
        } else {
            var parts: [MessageContentPart] = [.text(input)]
            for image in images {
                parts.append(contentsOf: DirectChatMessage.imageParts(for: image))
            }
            message = DirectChatMessage(role: "user", content: input, parts: parts)
        }
        let result = try await DirectChatClient.send(
            baseURL: baseURL,
            apiKey: apiKey,
            providerID: assignment.providerID,
            model: model,
            messages: [message],
            parameters: assignment.parameters,
            transport: directTransport,
            quotaGate: context.quotaGate,
            quotaProviders: context.customProviders
        )
        return ModelRoleResult(
            text: result.content,
            reasoning: result.reasoning,
            usage: result.usage.map {
                ModelRoleUsage(inputTokens: $0.promptTokens, outputTokens: $0.completionTokens)
            },
            rawResponses: result.rawEvents,
            finishReason: result.finishReason
        )
    }

    /// MiMo Serve role request over a fresh ephemeral session: a role node is
    /// an independent one-shot conversation and must not write into the
    /// visible chat's server session.
    ///
    /// Вход: назначение, текст узла, изображения. Выход: текст ответа сервера.
    /// Зависимости: `MimoServeClient.createSession/sendMessage`,
    /// `MessagePartsBuilder`, `SessionSendLogic`.
    /// - Input: `assignment` — ModelAssignment, `input` — String, `images` — [ClipboardImage]
    /// - Output: ModelRoleResult
    /// - What: MiMo Serve role request over a fresh ephemeral session: a role node is an independent one-shot conversation and must not write into the visible chat's server session.
    /// - Dependencies: `ModelAssignment`, `ClipboardImage`, `ModelRoleResult`, `MimoServeClient`, `MessagePartsBuilder.build`, `MessageSendOptions`
    private func sendMimo(assignment: ModelAssignment,
                          input: String,
                          images: [ClipboardImage]) async throws -> ModelRoleResult {
        let client = mimoClientFactory?() ?? MimoServeClient(host: "127.0.0.1", port: context.serverPort)
        let session = try await client.createSession(title: String(input.prefix(60)))
        try Task.checkCancellation()
        let parts = MessagePartsBuilder.build(text: input, files: [], images: images)
        let options = MessageSendOptions(
            agent: SessionSendLogic.sendMode(for: context.agentMode),
            modelID: assignment.modelID,
            providerID: assignment.providerID
        )
        let responses = try await client.sendMessage(
            sessionID: session.id,
            parts: parts,
            options: options,
            parameters: assignment.parameters
        )
        guard let text = SessionSendLogic.assistantResponse(from: responses)?.textContent,
              ProviderResponseValidationLogic.hasVisibleContent(text) else {
            throw MimoServeError.emptyResponse
        }
        return ModelRoleResult(text: text)
    }

    /// ACP role request as a non-streaming chat completion with real image
    /// parts (vision) — same contract as the interactive ACP branch.
    ///
    /// Вход: endpoint/key/model, назначение, текст, изображения.
    /// Выход: текст, reasoning и usage из ответа ACP.
    /// Зависимости: `ACPClient.sendChatCompletion`, `ACPMessageBuilder`.
    /// - Input: `baseURL` — String, `apiKey` — String, `model` — String, `assignment` — ModelAssignment, `input` — String, `images` — [ClipboardImage]
    /// - Output: ModelRoleResult
    /// - What: ACP role request as a non-streaming chat completion with real image parts (vision) — same contract as the interactive ACP branch.
    /// - Dependencies: `ModelAssignment`, `ClipboardImage`, `ModelRoleResult`, `ACPClient`, `ModelRoutingError.unavailableProvider`, `ACPMessageBuilder.buildUserMessage`
    private func sendACP(baseURL: String,
                         apiKey: String,
                         model: String,
                         assignment: ModelAssignment,
                         input: String,
                         images: [ClipboardImage]) async throws -> ModelRoleResult {
        guard let client = acpClientFactory?(baseURL, apiKey)
                ?? ACPClient(baseURLString: baseURL, apiKey: apiKey) else {
            throw ModelRoutingError.unavailableProvider(providerID: baseURL)
        }
        let message = ACPMessageBuilder.buildUserMessage(
            text: input,
            fileNames: [],
            images: images.map { (mimeType: $0.mimeType, base64: $0.base64) }
        )
        let response = try await client.sendChatCompletion(
            messages: [message],
            model: model,
            agent: SessionSendLogic.sendMode(for: context.agentMode),
            parameters: assignment.parameters,
            stream: false
        )
        let choice = response.choices.first
        let text = choice?.message.content ?? ""
        guard ProviderResponseValidationLogic.hasVisibleContent(text) else {
            throw ACPError.emptyResponse
        }
        return ModelRoleResult(
            text: text,
            reasoning: choice?.message.reasoning,
            usage: response.usage.map {
                ModelRoleUsage(inputTokens: $0.promptTokens, outputTokens: $0.completionTokens)
            },
            finishReason: choice?.finishReason
        )
    }
}
