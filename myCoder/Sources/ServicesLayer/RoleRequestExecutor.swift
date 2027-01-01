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
              images: [ClipboardImage] = [],
              capturedDirectTarget: RotationTarget? = nil,
              authorizeDispatch: DirectRequestDispatch.Authorization? = nil,
              capturedNonDirectTarget: CapturedRoutedNonDirectReaderRoute? = nil,
              authorizeNonDirectDispatch: DirectRequestDispatch.Authorization? = nil,
              roleGuidance: RoutedRolePromptGuidance? = nil) async throws -> ModelRoleResult {
        try Task.checkCancellation()
        if capturedNonDirectTarget != nil, context.requestDomain == nil { throw DirectRouteInvalidated() }
        let kind = RoleTransportResolver.kind(for: assignment, context: context)
        #if DEBUG
        if context.requestDomain?.testReaderWire != nil {
            guard case .openAICompatible = kind else { throw DirectRouteInvalidated() }
        }
        #endif
        if roleGuidance?.plan != nil, capturedDirectTarget == nil { throw DirectRouteInvalidated() }
        let nonDirect = try nonDirectReaderAuthorization(role: role, captured: capturedNonDirectTarget,
            authorize: authorizeNonDirectDispatch, assignment: assignment,
            directClaim: capturedDirectTarget != nil || authorizeDispatch != nil)
        let authorization = try directReaderAuthorization(captured: capturedDirectTarget,
            authorizeDispatch: authorizeDispatch, assignment: assignment, kind: kind)
        if let nonDirect { try await DirectRequestDispatch.check(nonDirect) }
        let result: ModelRoleResult
        switch kind {
        case .openAICompatible(let baseURL, let apiKey, let model):
            let split = try directGuidedInput(role: role, input: input, guidance: roleGuidance)
            result = try await sendOpenAI(
                baseURL: baseURL, apiKey: apiKey, model: model,
                assignment: assignment, input: split.body, images: images, authorizeDispatch: authorization,
                roleSystem: split.system
            )
        case .mimoServe:
            if let mimoSendOverride {
                guard nonDirect == nil else { throw DirectRouteInvalidated() }
                result = try await mimoSendOverride(assignment, input, images, context.agentMode)
            } else {
                result = try await sendMimo(assignment: assignment, input: input, images: images, authorizeDispatch: nonDirect)
            }
        case .acp(let baseURL, let apiKey, let model):
            if let acpSendOverride {
                guard nonDirect == nil else { throw DirectRouteInvalidated() }
                result = try await acpSendOverride(assignment, input, images)
            } else {
                result = try await sendACP(
                    baseURL: baseURL, apiKey: apiKey, model: model,
                    assignment: assignment, input: input, images: images, authorizeDispatch: nonDirect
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

    /// - Input: original registered non-direct reader and its denial-only callback.
    /// - Output: physical route-specific authorization or unchanged legacy nil.
    /// - What: deny missing/mixed authority and changed role before any client request.
    /// - Dependencies: original exact route, captured request domain and live owner.
    private func nonDirectReaderAuthorization(role: ModelRole, captured: CapturedRoutedNonDirectReaderRoute?,
        authorize: DirectRequestDispatch.Authorization?, assignment: ModelAssignment, directClaim: Bool)
        throws -> DirectRequestDispatch.Authorization? {
        guard let captured else {
            guard authorize == nil else { throw DirectRouteInvalidated() }
            return nil
        }
        guard !directClaim, let authorize, captured.matches(role: role, assignment: assignment, context: context)
        else { throw DirectRouteInvalidated() }
        let context = context
        return {
            try authorize()
            guard captured.matches(role: role, assignment: assignment, context: context),
                  captured.connectionCurrent() else { throw DirectRouteInvalidated() }
        }
    }

    /// - Input: original captured direct reader target, actual selected transport and live parent authorization.
    /// - Output: nil for unchanged legacy callers, or exact live direct physical authorization.
    /// - What: deny provider/model/endpoint/key changes, including the check after the actual quota wait.
    /// - Dependencies: same role assignment/resolver and DirectRequestDispatch.
    private func directReaderAuthorization(captured: RotationTarget?, authorizeDispatch: DirectRequestDispatch.Authorization?,
                                           assignment: ModelAssignment, kind: RoleTransportKind)
        throws -> DirectRequestDispatch.Authorization? {
        guard let captured else {
            guard authorizeDispatch == nil else { throw DirectRouteInvalidated() }
            return nil
        }
        guard let authorizeDispatch, Self.matchesCapturedDirect(captured, assignment: assignment, kind: kind)
        else { throw DirectRouteInvalidated() }
        let context = context
        return {
            try authorizeDispatch()
            guard Self.matchesCapturedDirect(captured, assignment: assignment,
                kind: RoleTransportResolver.kind(for: assignment, context: context)) else { throw DirectRouteInvalidated() }
        }
    }

    /// - Input: captured target, actual assignment and actual resolved role kind.
    /// - Output: exact bytewise direct route identity, never a replacement transport.
    /// - What: no scoped reader route may borrow another endpoint, account or model.
    /// - Dependencies: retained reader route and existing direct target comparison.
    static func matchesCapturedDirect(_ captured: RotationTarget, assignment: ModelAssignment, kind: RoleTransportKind) -> Bool {
        guard case .openAICompatible(let endpoint, let apiKey, let model) = kind else { return false }
        return CapturedRoutedWriterRoutes.same(captured, .init(providerID: assignment.providerID,
            baseURL: endpoint, apiKey: apiKey, model: model))
    }

    /// - Input: actual constructed role prompt and optional captured role guidance.
    /// - Output: exact English instruction prefix and unchanged following human/evidence body.
    /// - What: no parsing/scanning of model artifacts; only remove the known leading host bytes.
    /// - Dependencies: canonical TurnRoutePrompts, physical UTF-8 prefix.
    private func directGuidedInput(role: ModelRole, input: String, guidance: RoutedRolePromptGuidance?)
        throws -> (system: String?, body: String) {
        guard let guidance else { return (nil, input) }
        let system = TurnRoutePrompts.guidedSystem(role: role, guidance: guidance)
        let prefix = Data((system + "\n\n").utf8)
        let bytes = Data(input.utf8)
        guard bytes.starts(with: prefix), let body = String(data: bytes.dropFirst(prefix.count), encoding: .utf8),
              !body.isEmpty else { throw DirectRouteInvalidated() }
        return (system, body)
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
                            images: [ClipboardImage],
                            authorizeDispatch: DirectRequestDispatch.Authorization?,
                            roleSystem: String?) async throws -> ModelRoleResult {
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
        let requestTransport: any DirectChatTransport
        #if DEBUG
        if let fixture = context.requestDomain?.testReaderWire { requestTransport = fixture }
        else { requestTransport = directTransport }
        #else
        requestTransport = directTransport
        #endif
        let result = try await DirectChatClient.send(
            baseURL: baseURL,
            apiKey: apiKey,
            providerID: assignment.providerID,
            model: model,
            messages: roleSystem.map { [DirectChatMessage(role: "system", content: $0), message] } ?? [message],
            parameters: assignment.parameters,
            transport: requestTransport,
            quotaGate: context.quotaGate,
            quotaProviders: context.customProviders,
            authorizeDispatch: authorizeDispatch,
            diagnostics: context.requestDomain?.diagnostics ?? .live,
            roleRequestDomain: context.requestDomain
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
                          images: [ClipboardImage],
                          authorizeDispatch: DirectRequestDispatch.Authorization?) async throws -> ModelRoleResult {
        let client = mimoClientFactory?() ?? MimoServeClient(host: "127.0.0.1", port: context.serverPort)
        let session = try await client.createSession(title: String(input.prefix(60)), authorizeDispatch: authorizeDispatch)
        try Task.checkCancellation()
        let parts = MessagePartsBuilder.build(text: input, files: [], images: images)
        let options = MessageSendOptions(
            agent: SessionSendLogic.sendMode(for: context.agentMode),
            modelID: assignment.modelID,
            providerID: assignment.providerID
        )
        // An explicitly captured request domain owns diagnostics as well as
        // credentials and quota. Legacy nil-domain callers retain their prior
        // live metadata trace; the injected sink never reads global defaults.
        let recordRequestTrace: @Sendable (String) -> Void
        if let diagnostics = context.requestDomain?.diagnostics {
            recordRequestTrace = { line in
                if diagnostics.isEnabled() { diagnostics.log(line) }
            }
        } else {
            recordRequestTrace = { StreamDiagnostics.log($0) }
        }
        let responses = try await client.sendMessage(
            sessionID: session.id,
            parts: parts,
            options: options,
            parameters: assignment.parameters,
            authorizeDispatch: authorizeDispatch,
            recordRequestTrace: recordRequestTrace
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
                         images: [ClipboardImage],
                         authorizeDispatch: DirectRequestDispatch.Authorization?) async throws -> ModelRoleResult {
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
            stream: false,
            authorizeDispatch: authorizeDispatch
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
