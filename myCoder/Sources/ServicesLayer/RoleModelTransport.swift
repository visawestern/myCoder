import Foundation

import MyCoderCore
import MyCoderStorage
/// Catalog snapshot needed to resolve ANY role assignment (not just the
/// composer's current selection) into a concrete transport. Values only —
/// credentials stay in their existing secure stores and are read through the
/// same accessors the single-model path uses.
package struct RoleTransportContext: Sendable {
    package let customProviders: [CustomProvider]
    package let localProviders: [LocalProviderConfig]
    package let serverProviders: [MimoProviderResponse]
    package let serverConnected: Bool
    /// Port of the local MiMo Serve used for ephemeral role sessions.
    package let serverPort: Int
    package let agentMode: AgentMode
    /// Гейт квот приложения (книга, п. 3.4); nil — без учёта квот.
    package let quotaGate: QuotaGate?

    package init(
        customProviders: [CustomProvider],
        localProviders: [LocalProviderConfig],
        serverProviders: [MimoProviderResponse],
        serverConnected: Bool,
        webProviderIDs _: [String] = [],
        serverPort: Int,
        agentMode: AgentMode,
        quotaGate: QuotaGate? = nil
    ) {
        self.customProviders = customProviders
        self.localProviders = localProviders
        self.serverProviders = serverProviders
        self.serverConnected = serverConnected
        self.serverPort = serverPort
        self.agentMode = agentMode
        self.quotaGate = quotaGate
    }
}

/// The concrete transport that will carry one role request. Every unsupported
/// shape is an explicit case — the executor fails honestly instead of quietly
/// choosing another provider (M1: hidden cross-provider fallback is banned).
package enum RoleTransportKind: Equatable {
    /// OpenAI-compatible HTTP endpoint (STRATA/custom API providers).
    case openAICompatible(baseURL: String, apiKey: String?, model: String)
    /// Built-in MiMo Serve (ephemeral session per role request).
    case mimoServe(model: String, providerID: String)
    /// ACP-enabled custom provider (ACPClient chat completion).
    case acp(baseURL: String, apiKey: String, model: String)
    /// Nothing usable: the provider is unknown, disabled or disconnected.
    case unresolved
}

/// Pure resolver from a role assignment to its transport kind. Mirrors the
/// route order of `SendRouteResolver.route`, but derives the ACP status from
/// the assignment's own provider (not from the composer's current selection).
package enum RoleTransportResolver {
    /// Determines the transport for one assignment against the catalog.
    ///
    /// Вход: назначение роли (provider/model), снимок каталога провайдеров.
    /// Выход: конкретный `RoleTransportKind`; web и неизвестные провайдеры —
    /// явные неуспешные кейсы, никогда не подмена другим провайдером.
    /// Зависимости: `RetiredProviderSelection`,
    /// `CustomProvider.getSecureAPIKey`.
    /// - Input: `assignment` — ModelAssignment, `context` — RoleTransportContext
    /// - Output: RoleTransportKind
    /// - What: Determines the transport for one assignment against the catalog.
    /// - Dependencies: `ModelAssignment`, `RoleTransportContext`, `RoleTransportKind`, `RetiredProviderSelection.matches`
    package static func kind(for assignment: ModelAssignment, context: RoleTransportContext) -> RoleTransportKind {
        let id = assignment.providerID
        guard !RetiredProviderSelection.matches(id, custom: context.customProviders, local: context.localProviders)
        else { return .unresolved }
        if let local = context.localProviders.first(where: { $0.id == id }) {
            guard local.isEnabled, local.kind.supportsDirectAPI else { return .unresolved }
            return .openAICompatible(baseURL: "\(local.apiBaseURL)/v1", apiKey: nil, model: assignment.modelID)
        }
        // 3) Custom provider: ACP-enabled ones speak the ACP protocol, the
        //    rest are OpenAI-compatible. The key is resolved through the same
        //    secure accessor the single-model route uses (audit ARCH-04).
        if let custom = context.customProviders.first(where: { $0.id == id }) {
            guard custom.isEnabled, custom.type.supportsDirectAPI else { return .unresolved }
            let key = (custom.getSecureAPIKey() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if custom.type == .acp && custom.acpEnabled {
                return .acp(baseURL: custom.baseURL, apiKey: key, model: assignment.modelID)
            }
            return .openAICompatible(baseURL: custom.baseURL,
                                     apiKey: key.isEmpty ? nil : key,
                                     model: assignment.modelID)
        }
        // 4) MiMo Serve — only for providers actually in the serve catalog.
        if context.serverConnected,
           context.serverProviders.contains(where: { $0.id == assignment.providerID }) {
            return .mimoServe(model: assignment.modelID, providerID: assignment.providerID)
        }
        return .unresolved
    }

    /// - Input: the assignment's current provider catalog.
    /// - Output: provider IDs mapped to their selectable model IDs.
    /// - What: removes retired entries even when a connected server advertises a colliding ID.
    /// - Dependencies: RoleTransportContext, RetiredProviderSelection.
    package static func availableModels(context: RoleTransportContext) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for local in context.localProviders where local.isEnabled && local.kind.supportsDirectAPI {
            result[local.id] = local.models
        }
        for custom in context.customProviders where custom.isEnabled && custom.type.supportsDirectAPI {
            result[custom.id] = custom.models.sorted()
        }
        for server in context.serverProviders where !RetiredProviderSelection.matches(
            server.id, custom: context.customProviders, local: context.localProviders) {
            result[server.id] = server.models.keys.sorted()
        }
        return result.filter { !RetiredProviderSelection.matches($0.key, custom: context.customProviders, local: context.localProviders) }
    }
}

/// Decides which graph nodes carry the original image attachments.
/// Pure and testable: capability comes from the resolved catalog metadata,
/// never from model-name heuristics (M1 contract).
package enum RoutedImagesPolicy {
    /// Whether a transport kind can physically carry image parts.
    ///
    /// Вход: вид транспорта. Выход: true для openAI/mimo/ACP.
    /// Зависимости: `RoleTransportKind`.
    /// - Input: `kind` — RoleTransportKind
    /// - Output: Bool
    /// - What: Whether a transport kind can physically carry image parts.
    /// - Dependencies: `RoleTransportKind`
    package static func canCarryImages(_ kind: RoleTransportKind) -> Bool {
        switch kind {
        case .openAICompatible, .mimoServe, .acp: return true
        case .unresolved: return false
        }
    }

    /// Roles whose request must include the attached images.
    ///
    /// Вход: роли графа (в порядке исполнения), функция назначений,
    /// catalog-факты vision-поддержки по назначениям (nil = «не сообщается»),
    /// функция вида транспорта, первичное назначение композера.
    /// Выход: множество ролей-получателей изображений.
    /// Правила: (1) узел .vision всегда; (2) роли с явным vision == true на
    /// image-транспорте; (3) если vision-узла нет — роли на первичной модели
    /// (паритет с одиночным режимом, capability не «false»); (4) если никто
    /// не может принять изображения — первая image-способная роль (best-effort,
    /// журнал это фиксирует). Пустое множество возможно только когда ни один
    /// транспорт не переносит изображения.
    /// Зависимости: `RoleTransportKind`, `ModelAssignment`.
    /// - Input: `roles` — [ModelRole], `primary` — ModelAssignment, `assignments` — (ModelRole) -> ModelAssignment?, `visionSupport` — (ModelAssignment) -> Bool?, `transportKind` — (ModelAssignment) -> RoleTransportKind
    /// - Output: Set<ModelRole>
    /// - What: Roles whose request must include the attached images.
    /// - Dependencies: `ModelRole`, `ModelAssignment`, `RoleTransportKind`
    package static func imageCarryingRoles(
        roles: [ModelRole],
        primary: ModelAssignment,
        assignments: (ModelRole) -> ModelAssignment?,
        visionSupport: (ModelAssignment) -> Bool?,
        transportKind: (ModelAssignment) -> RoleTransportKind
    ) -> Set<ModelRole> {
        var carriers: Set<ModelRole> = []
        var primaryCarriers: Set<ModelRole> = []
        var anyCapable: ModelRole?
        let hasVisionNode = roles.contains(.vision)

        for role in roles {
            guard let assignment = assignments(role) else { continue }
            let kind = transportKind(assignment)
            guard canCarryImages(kind) else { continue }
            if anyCapable == nil { anyCapable = role }
            if role == .vision {
                carriers.insert(role)
                continue
            }
            if visionSupport(assignment) == true {
                carriers.insert(role)
                continue
            }
            if !hasVisionNode,
               assignment == primary,
               visionSupport(assignment) != false {
                primaryCarriers.insert(role)
            }
        }
        if carriers.isEmpty {
            carriers.formUnion(primaryCarriers)
        }
        if carriers.isEmpty, let fallback = anyCapable {
            carriers.insert(fallback)
        }
        return carriers
    }
}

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
        let kind = RoleTransportResolver.kind(for: assignment, context: context)
        switch kind {
        case .openAICompatible(let baseURL, let apiKey, let model):
            return try await sendOpenAI(
                baseURL: baseURL, apiKey: apiKey, model: model,
                assignment: assignment, input: input, images: images
            )
        case .mimoServe:
            if let mimoSendOverride {
                return try await mimoSendOverride(assignment, input, images, context.agentMode)
            }
            return try await sendMimo(assignment: assignment, input: input, images: images)
        case .acp(let baseURL, let apiKey, let model):
            if let acpSendOverride {
                return try await acpSendOverride(assignment, input, images)
            }
            return try await sendACP(
                baseURL: baseURL, apiKey: apiKey, model: model,
                assignment: assignment, input: input, images: images
            )
        case .unresolved:
            throw ModelRoutingError.unavailableProvider(providerID: assignment.providerID)
        }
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
        let text = response.choices.first?.message.content ?? ""
        guard ProviderResponseValidationLogic.hasVisibleContent(text) else {
            throw ACPError.emptyResponse
        }
        return ModelRoleResult(
            text: text,
            reasoning: response.choices.first?.message.reasoning,
            usage: response.usage.map {
                ModelRoleUsage(inputTokens: $0.promptTokens, outputTokens: $0.completionTokens)
            }
        )
    }
}
