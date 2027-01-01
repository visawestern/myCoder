import Foundation

/// Independent work kinds whose provider/model can be selected separately.
package enum ModelRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case dispatch
    case planning
    case research
    case execution
    case review
    case correction
    case compaction
    case vision
    case finalResponse
    /// Turns an announced action or a broken tool block into one well-formed
    /// call (e.g. OpenRouter `scaledown/toolcall:free`, which only emits calls).
    case toolCall

    package var id: String { rawValue }

    /// Human-readable role name used by the routing picker and execution log.
    package var displayName: String {
        switch self {
        case .dispatch: return "Request routing"
        case .planning: return "Planning"
        case .research: return "Context research"
        case .execution: return "Execution"
        case .review: return "Review"
        case .correction: return "Correction"
        case .compaction: return "Summary / handoff"
        case .vision: return "Vision / OCR"
        case .finalResponse: return "Final response"
        case .toolCall: return "Tool calls"
        }
    }

    /// Short explanation of what this role actually does in the turn graph.
    package var roleDescription: String {
        switch self {
        case .dispatch: return "Classifies the request without doing the work."
        case .planning: return "Builds a plan and acceptance criteria."
        case .research: return "Collects evidence from available tools."
        case .execution: return "Produces edits, tool calls and the working answer."
        case .review: return "Independently checks changes, tests and risks."
        case .correction: return "Fixes concrete findings from review."
        case .compaction: return "Summarizes history for later model calls."
        case .vision: return "Extracts actual image content and OCR."
        case .finalResponse: return "Assembles the user-facing result without inventing work."
        case .toolCall: return "Formats one tool call when the working model announced an action but wrote no valid call."
        }
    }
}

/// Whether all work uses the composer's model or roles have their own targets.
package enum ModelRoutingMode: String, Codable, CaseIterable, Sendable {
    case single
    case perRole
}

/// A concrete provider/model target and its optional request parameters.
package struct ModelAssignment: Codable, Equatable, Hashable, Sendable {
    package var providerID: String
    package var modelID: String
    package var parameters: ModelCallParameters

    /// Trims identifiers on input; credentials never form part of this value.
    package init(providerID: String, modelID: String, parameters: ModelCallParameters = ModelCallParameters()) {
        self.providerID = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.parameters = parameters
    }

    package var isComplete: Bool { !providerID.isEmpty && !modelID.isEmpty }
}

/// Persisted routing settings. Inactive role assignments intentionally survive
/// switching back to single-model mode.
package struct ModelRoutingConfiguration: Codable, Equatable, Sendable {
    package var mode: ModelRoutingMode
    package var assignments: [ModelRole: ModelAssignment]
    /// Roles the owner switched on (nil = every role). Mandatory roles of a
    /// mode (execution, or planning in Plan mode) run regardless.
    package var enabledRoles: Set<ModelRole>?
    /// Planning/research/review read the project through tools and the
    /// executor edits through the normal tool loop (owner 2026-12-13).
    package var rolesUseTools: Bool
    /// Ordered rotation list: when the current model hits a limit or keeps
    /// failing, the turn continues on the next available one (owner 2026-12-13).
    package var rotation: [ModelAssignment]

    package enum CodingKeys: String, CodingKey {
        case mode, assignments, enabledRoles, rolesUseTools, rotation
    }

    package init(mode: ModelRoutingMode = .single,
         assignments: [ModelRole: ModelAssignment] = [:],
         enabledRoles: Set<ModelRole>? = nil,
         rolesUseTools: Bool = true,
         rotation: [ModelAssignment] = []) {
        self.mode = mode
        self.assignments = assignments
        self.enabledRoles = enabledRoles
        self.rolesUseTools = rolesUseTools
        self.rotation = rotation
    }

    /// Number of complete role overrides shown in the compact picker label.
    package var configuredRoleCount: Int {
        assignments.values.filter(\.isComplete).count
    }

    /// Changes mode without discarding the user's role configuration.
    /// - Input: `mode` — ModelRoutingMode
    /// - Output: ModelRoutingConfiguration
    /// - What: Changes mode without discarding the user's role configuration.
    /// - Dependencies: `ModelRoutingMode`, `ModelRoutingConfiguration`
    package func changingMode(to mode: ModelRoutingMode) -> ModelRoutingConfiguration {
        var copy = self
        copy.mode = mode
        return copy
    }

    /// Whether the owner left this role switched on (nil list = all on).
    ///
    /// - Input: роль. - Output: true, если роль включена.
    /// - What: выключенные роли граф пропускает; обязательные решает граф.
    /// - Dependencies: нет.
    package func isRoleEnabled(_ role: ModelRole) -> Bool {
        enabledRoles?.contains(role) ?? true
    }

    /// Roles the graph must skip (complement of `enabledRoles`).
    package var disabledRoles: Set<ModelRole> {
        guard let enabledRoles else { return [] }
        return Set(ModelRole.allCases).subtracting(enabledRoles)
    }
}

extension ModelRoutingConfiguration {
    /// Back-compatible decoding: settings saved before 2026-12-13 have no
    /// role switches, tool flag or rotation list.
    ///
    /// - Input: decoder. - Output: конфигурация.
    /// - What: новые поля читаются через decodeIfPresent со значениями по умолчанию.
    /// - Dependencies: `Codable`.
    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            mode: try container.decodeIfPresent(ModelRoutingMode.self, forKey: .mode) ?? .single,
            assignments: try container.decodeIfPresent([ModelRole: ModelAssignment].self, forKey: .assignments) ?? [:],
            enabledRoles: try container.decodeIfPresent(Set<ModelRole>.self, forKey: .enabledRoles),
            rolesUseTools: try container.decodeIfPresent(Bool.self, forKey: .rolesUseTools) ?? true,
            rotation: try container.decodeIfPresent([ModelAssignment].self, forKey: .rotation) ?? []
        )
    }
}

/// Routing failures are explicit so no request silently goes to another model.
package enum ModelRoutingError: Error, Equatable, LocalizedError {
    case missingAssignment(role: ModelRole)
    case unavailableProvider(providerID: String)
    case unavailableModel(role: ModelRole, modelID: String)
    case visionUnavailable
    case imagesUnsupported(role: ModelRole, modelID: String)

    package var errorDescription: String? {
        switch self {
        case .missingAssignment(let role):
            return "Choose a provider and model for \(role.displayName). No fallback provider will be used."
        case .unavailableProvider(let providerID):
            return "Provider \(providerID) is not available. Reconnect it or choose another route."
        case .unavailableModel(let role, let modelID):
            return "Model \(modelID) assigned to \(role.displayName) is no longer available. Choose another model."
        case .visionUnavailable:
            return "The main model cannot process images. Assign an available Vision / OCR model before sending."
        case .imagesUnsupported(let role, let modelID):
            return "Model \(modelID) assigned to \(role.displayName) is reached through a text-only transport and cannot receive the attached images. Assign a vision-capable direct model to this role."
        }
    }
}

/// Pure resolver shared by the composer, transports, internal planners and UI.
package struct ModelRouteResolver: Sendable {
    package let configuration: ModelRoutingConfiguration
    package let primary: ModelAssignment

    package init(configuration: ModelRoutingConfiguration, primary: ModelAssignment) {
        self.configuration = configuration
        self.primary = primary
    }

    /// Returns the exact target for a role; single mode always uses `primary`.
    /// - Input: `role` — ModelRole
    /// - Output: ModelAssignment?
    /// - What: Returns the exact target for a role; single mode always uses `primary`.
    /// - Dependencies: `ModelRole`, `ModelAssignment`
    package func assignment(for role: ModelRole) -> ModelAssignment? {
        configuration.mode == .single ? primary : (configuration.assignments[role] ?? primary)
    }

    /// All roles resolved for the visible chain preview; no network access.
    package var resolvedAssignments: [ModelRole: ModelAssignment] {
        Dictionary(uniqueKeysWithValues: ModelRole.allCases.compactMap { role in
            assignment(for: role).map { (role, $0) }
        })
    }

    /// Whether the resolved chain will send data to more than one provider.
    package var usesMultipleProviders: Bool {
        Set(resolvedAssignments.values.map(\.providerID)).count > 1
    }

    /// Resolves and validates one target against the current provider catalog.
    /// - Input: `role` — ModelRole, `availableModels` — [String: [String]]?
    /// - Output: ModelAssignment
    /// - What: Resolves and validates one target against the current provider catalog.
    /// - Dependencies: `ModelRole`, `ModelAssignment`, `ModelRoutingError.visionUnavailable`, `ModelRoutingError.missingAssignment`
    package func validatedAssignment(
        for role: ModelRole,
        availableModels: [String: [String]]? = nil
    ) throws -> ModelAssignment {
        guard let target = assignment(for: role), target.isComplete else {
            // A missing vision model gets its own error: the composer must
            // offer a vision-capable choice instead of a generic message.
            if role == .vision { throw ModelRoutingError.visionUnavailable }
            throw ModelRoutingError.missingAssignment(role: role)
        }
        if let availableModels {
            try Self.validate(target, role: role, availableModels: availableModels)
        }
        return target
    }

    /// Validates only known catalog entries; absent metadata is not permission
    /// to substitute another provider or model.
    /// - Input: `assignment` — ModelAssignment, `role` — ModelRole, `availableModels` — [String: [String]]
    /// - Output: нет
    /// - What: Validates only known catalog entries; absent metadata is not permission to substitute another provider or model.
    /// - Dependencies: `ModelAssignment`, `ModelRole`, `ModelRoutingError.missingAssignment`, `ModelRoutingError.unavailableProvider`, `ModelRoutingError.unavailableModel`
    package static func validate(
        _ assignment: ModelAssignment,
        role: ModelRole,
        availableModels: [String: [String]]
    ) throws {
        guard assignment.isComplete else { throw ModelRoutingError.missingAssignment(role: role) }
        guard let models = availableModels[assignment.providerID] else {
            throw ModelRoutingError.unavailableProvider(providerID: assignment.providerID)
        }
        guard models.contains(assignment.modelID) else {
            throw ModelRoutingError.unavailableModel(role: role, modelID: assignment.modelID)
        }
    }
}

/// Codable project defaults plus optional per-chat overrides in UserDefaults.
package struct ModelRoutingStore {
    private let defaults: UserDefaults
    private let projectKey = "com.mycoder.modelRouting.projects"
    private let chatKey = "com.mycoder.modelRouting.chats"

    package init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Resolves chat override first, then normalized project default.
    /// - Input: `projectRoot` — String, `sessionID` — String?
    /// - Output: ModelRoutingConfiguration?
    /// - What: Resolves chat override first, then normalized project default.
    /// - Dependencies: `ModelRoutingConfiguration`, `ChatSession.normalizedPath`
    package func configuration(projectRoot: String, sessionID: String?) -> ModelRoutingConfiguration? {
        if let sessionID, let chat: ModelRoutingConfiguration = read(key: chatKey, id: sessionID) {
            return chat
        }
        let root = ChatSession.normalizedPath(projectRoot)
        guard !root.isEmpty else { return nil }
        return read(key: projectKey, id: root)
    }

    /// - Input: exact addressed saved chat and its project root.
    /// - Output: its saved routing configuration, a normal empty default, or nil on ambiguity/corruption.
    /// - What: a delayed expected task cannot borrow published routing state from a different chat.
    /// - Dependencies: the same injected defaults domain and byte-exact stored keys.
    package func exactOwnedConfiguration(projectRoot: String, sessionID: String) -> ModelRoutingConfiguration? {
        guard let chats = exactOwnedDictionary(chatKey), let projects = exactOwnedDictionary(projectKey) else { return nil }
        return Self.resolveOwnedConfiguration(chats: chats, projects: projects, projectRoot: projectRoot, sessionID: sessionID)
    }

    /// - Input: saved route maps and the addressed identity.
    /// - Output: exact decoded owned route or nil for ambiguous/malformed data.
    /// - What: independent of UI selection or ambient preferences.
    /// - Dependencies: String UTF-8 and JSONDecoder.
    package static func resolveOwnedConfiguration(chats: [String: Data], projects: [String: Data],
        projectRoot: String, sessionID: String) -> ModelRoutingConfiguration? {
        guard !sessionID.isEmpty else { return nil }
        if let key = chats.keys.first(where: { $0 == sessionID }) {
            guard key.utf8.elementsEqual(sessionID.utf8), let data = chats[key] else { return nil }
            return decodeOwnedConfiguration(data)
        }
        guard !projectRoot.isEmpty else { return ModelRoutingConfiguration() }
        let root = ChatSession.normalizedPath(projectRoot)
        guard let key = projects.keys.first(where: { $0 == root }) else { return ModelRoutingConfiguration() }
        guard key.utf8.elementsEqual(root.utf8), let data = projects[key] else { return nil }
        return decodeOwnedConfiguration(data)
    }

    /// - Input: original routing store key.
    /// - Output: persisted map; absent is empty, malformed is unavailable.
    /// - What: distinguish missing data from damaged data instead of choosing another route.
    /// - Dependencies: injected defaults.
    private func exactOwnedDictionary(_ key: String) -> [String: Data]? {
        guard let object = defaults.object(forKey: key) else { return [:] }
        guard let data = object as? Data else { return nil }
        do { return try JSONDecoder().decode([String: Data].self, from: data) }
        catch { return nil }
    }

    /// - Input: exact owned serialized route configuration.
    /// - Output: a decoded value or unavailable.
    /// - What: malformed overrides must not fall through to a project/global route.
    /// - Dependencies: JSONDecoder.
    private static func decodeOwnedConfiguration(_ data: Data) -> ModelRoutingConfiguration? {
        do { return try JSONDecoder().decode(ModelRoutingConfiguration.self, from: data) }
        catch { return nil }
    }

    /// Project default only (scope toggle in the routing menu reads it when
    /// the user switches editing from «Чат» to «Проект»).
    /// - Input: `projectRoot` — String
    /// - Output: ModelRoutingConfiguration?
    /// - What: Project default only (scope toggle in the routing menu reads it when the user switches editing from «Чат» to «Проект»).
    /// - Dependencies: `ModelRoutingConfiguration`, `ChatSession.normalizedPath`
    package func projectConfiguration(projectRoot: String) -> ModelRoutingConfiguration? {
        let root = ChatSession.normalizedPath(projectRoot)
        guard !root.isEmpty else { return nil }
        return read(key: projectKey, id: root)
    }

    /// Chat override only (nil means the chat follows its project default).
    /// - Input: `sessionID` — String
    /// - Output: ModelRoutingConfiguration?
    /// - What: Chat override only (nil means the chat follows its project default).
    /// - Dependencies: `ModelRoutingConfiguration`
    package func chatConfiguration(sessionID: String) -> ModelRoutingConfiguration? {
        guard !sessionID.isEmpty else { return nil }
        return read(key: chatKey, id: sessionID)
    }

    /// Saves the default chain for a normalized project path.
    /// - Input: `configuration` — ModelRoutingConfiguration, `projectRoot` — String
    /// - Output: нет
    /// - What: Saves the default chain for a normalized project path.
    /// - Dependencies: `ModelRoutingConfiguration`, `ChatSession.normalizedPath`
    package func saveProject(_ configuration: ModelRoutingConfiguration, projectRoot: String) {
        let root = ChatSession.normalizedPath(projectRoot)
        guard !root.isEmpty else { return }
        write(configuration, key: projectKey, id: root)
    }

    /// Saves a chat-specific override without changing its project default.
    /// - Input: `configuration` — ModelRoutingConfiguration, `sessionID` — String
    /// - Output: нет
    /// - What: Saves a chat-specific override without changing its project default.
    /// - Dependencies: `ModelRoutingConfiguration`
    package func saveChat(_ configuration: ModelRoutingConfiguration, sessionID: String) {
        guard !sessionID.isEmpty else { return }
        write(configuration, key: chatKey, id: sessionID)
    }

    /// Removes only the chat override, revealing the project default again.
    /// - Input: `sessionID` — String
    /// - Output: нет
    /// - What: Removes only the chat override, revealing the project default again.
    /// - Dependencies: нет
    package func clearChat(sessionID: String) {
        var map = dictionary(for: chatKey)
        map.removeValue(forKey: sessionID)
        save(map, key: chatKey)
    }

    /// - Input: ключ и id.
    /// - Output: декодированное значение или nil.
    /// - What: берёт Data из словаря и декодирует JSON.
    /// - Dependencies: `dictionary`, `JSONDecoder`.
    private func read<T: Decodable>(key: String, id: String) -> T? {
        guard let data = dictionary(for: key)[id] else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// - Input: значение, ключ, id.
    /// - Output: нет.
    /// - What: кодирует и кладёт в словарь, затем сохраняет.
    /// - Dependencies: `dictionary`, `save`, `JSONEncoder`.
    private func write<T: Encodable>(_ value: T, key: String, id: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        var map = dictionary(for: key)
        map[id] = data
        save(map, key: key)
    }

    /// - Input: ключ.
    /// - Output: словарь id → Data; пустой при отсутствии/ошибке.
    /// - What: читает и декодирует из defaults.
    /// - Dependencies: `defaults`, `JSONDecoder`.
    private func dictionary(for key: String) -> [String: Data] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Data].self, from: data)) ?? [:]
    }

    /// - Input: словарь и ключ.
    /// - Output: нет.
    /// - What: кодирует и пишет в defaults.
    /// - Dependencies: `defaults`, `JSONEncoder`.
    private func save(_ map: [String: Data], key: String) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: key)
    }
}
