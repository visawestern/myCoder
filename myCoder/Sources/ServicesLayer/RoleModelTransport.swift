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
    package let requestDomain: RoleRequestDomain?

    package init(
        customProviders: [CustomProvider],
        localProviders: [LocalProviderConfig],
        serverProviders: [MimoProviderResponse],
        serverConnected: Bool,
        webProviderIDs _: [String] = [],
        serverPort: Int,
        agentMode: AgentMode,
        quotaGate: QuotaGate? = nil,
        requestDomain: RoleRequestDomain? = nil
    ) {
        self.customProviders = customProviders
        self.localProviders = localProviders
        self.serverProviders = serverProviders
        self.serverConnected = serverConnected
        self.serverPort = serverPort
        self.agentMode = agentMode
        self.quotaGate = quotaGate
        self.requestDomain = requestDomain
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
            let credential: String?
            if let domain = context.requestDomain { credential = domain.credentialLookup(custom) }
            else { credential = custom.getSecureAPIKey() }
            let key = (credential ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
