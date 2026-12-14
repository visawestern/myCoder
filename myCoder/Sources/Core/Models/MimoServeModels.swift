import Foundation

// MARK: - Health Response

public struct MimoHealthResponse: Codable, Sendable {
    public let healthy: Bool
    public let version: String
    public init(healthy: Bool, version: String) {
        self.healthy = healthy
        self.version = version
    }
}

// MARK: - Project Response

public struct MimoProjectResponse: Codable, Sendable {
    public let id: String
    public let worktree: String
    public let time: MimoTimeRange
    public let sandboxes: [MimoSandbox]
    public init(id: String, worktree: String, time: MimoTimeRange, sandboxes: [MimoSandbox]) {
        self.id = id
        self.worktree = worktree
        self.time = time
        self.sandboxes = sandboxes
    }
}

public struct MimoTimeRange: Codable, Sendable {
    public let created: Int64
    public let updated: Int64
    public init(created: Int64, updated: Int64) {
        self.created = created
        self.updated = updated
    }
}

public struct MimoSandbox: Codable, Sendable {
    public let id: String?
    public let name: String?
    public init(id: String?, name: String?) {
        self.id = id
        self.name = name
    }
}

// MARK: - Session Response

public struct MimoSessionResponse: Codable, Sendable {
    public let id: String
    public let slug: String
    public let projectID: String
    public let directory: String
    public let title: String
    public let version: String
    public let summary: MimoSessionSummary?
    public let time: MimoTimeRange
    public let project: MimoProjectRef?
    public let parentID: String?
    public init(id: String, slug: String, projectID: String, directory: String, title: String, version: String, summary: MimoSessionSummary?, time: MimoTimeRange, project: MimoProjectRef?, parentID: String?) {
        self.id = id
        self.slug = slug
        self.projectID = projectID
        self.directory = directory
        self.title = title
        self.version = version
        self.summary = summary
        self.time = time
        self.project = project
        self.parentID = parentID
    }
}

public struct MimoSessionSummary: Codable, Sendable {
    public let additions: Int
    public let deletions: Int
    public let files: Int
    public init(additions: Int, deletions: Int, files: Int) {
        self.additions = additions
        self.deletions = deletions
        self.files = files
    }
}

public struct MimoProjectRef: Codable, Sendable {
    public let id: String
    public let worktree: String
    public init(id: String, worktree: String) {
        self.id = id
        self.worktree = worktree
    }
}

// MARK: - Session Status

public struct MimoSessionStatusResponse: Codable, Sendable {
    public let id: String
    public let status: String
    public let title: String?
    public let time: MimoTimeRange?
    public init(id: String, status: String, title: String?, time: MimoTimeRange?) {
        self.id = id
        self.status = status
        self.title = title
        self.time = time
    }
}

// MARK: - Provider Response

public struct MimoProvidersWrapper: Codable, Sendable {
    public let providers: [MimoProviderResponse]
    public init(providers: [MimoProviderResponse]) {
        self.providers = providers
    }
}

public struct MimoProviderResponse: Codable, Sendable {
    public let id: String
    public let name: String
    public let models: [String: MimoProviderModel]
    public init(id: String, name: String, models: [String: MimoProviderModel]) {
        self.id = id
        self.name = name
        self.models = models
    }
}

public struct MimoProviderModel: Codable, Sendable {
    public let id: String
    public let name: String?
    public let status: String?
    public let providerID: String?
    public let capabilities: MimoModelCapabilities?
    public let variants: [String: MimoModelVariant]?
    public let limit: MimoModelLimit?
    public let cost: MimoModelCost?

    public init(
        id: String,
        name: String? = nil,
        status: String? = nil,
        providerID: String? = nil,
        capabilities: MimoModelCapabilities? = nil,
        variants: [String: MimoModelVariant]? = nil,
        limit: MimoModelLimit? = nil,
        cost: MimoModelCost? = nil
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.providerID = providerID
        self.capabilities = capabilities
        self.variants = variants
        self.limit = limit
        self.cost = cost
    }
}

public struct MimoModelLimit: Codable, Sendable {
    public let context: Int?
    public let output: Int?

    public init(context: Int? = nil, output: Int? = nil) {
        self.context = context
        self.output = output
    }
}

public struct MimoModelCost: Codable, Sendable {
    public let input: Double?
    public let output: Double?

    public init(input: Double? = nil, output: Double? = nil) {
        self.input = input
        self.output = output
    }
}

public struct MimoModelCapabilities: Codable, Sendable, Equatable {
    public let reasoning: Bool?
    public let toolcall: Bool?
    public let plan: Bool?
    public let vision: Bool?
    public let imagegen: Bool?

    public init(
        reasoning: Bool? = nil,
        toolcall: Bool? = nil,
        plan: Bool? = nil,
        vision: Bool? = nil,
        imagegen: Bool? = nil
    ) {
        self.reasoning = reasoning
        self.toolcall = toolcall
        self.plan = plan
        self.vision = vision
        self.imagegen = imagegen
    }
}

public struct MimoModelVariant: Codable, Sendable {
    public let reasoningEffort: String?

    public init(reasoningEffort: String? = nil) {
        self.reasoningEffort = reasoningEffort
    }
}

// MARK: - File Response

public struct MimoFileContentResponse: Codable, Sendable {
    public let path: String
    public let content: String
    public let size: Int64?
    public init(path: String, content: String, size: Int64?) {
        self.path = path
        self.content = content
        self.size = size
    }
}

public struct MimoFileStatusResponse: Codable, Sendable {
    public let path: String
    public let status: String
    public let additions: Int?
    public let deletions: Int?
    public init(path: String, status: String, additions: Int?, deletions: Int?) {
        self.path = path
        self.status = status
        self.additions = additions
        self.deletions = deletions
    }
}

// MARK: - VCS Response

public struct MimoVcsDiffResponse: Codable, Sendable {
    public let files: [MimoVcsFileDiff]

    public init(files: [MimoVcsFileDiff]) {
        self.files = files
    }

    public init(from decoder: Decoder) throws {
        if var unkeyed = try? decoder.unkeyedContainer() {
            var items: [MimoVcsFileDiff] = []
            while !unkeyed.isAtEnd {
                items.append(try unkeyed.decode(MimoVcsFileDiff.self))
            }
            self.files = items
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.files = try container.decode([MimoVcsFileDiff].self, forKey: .files)
    }

    private enum CodingKeys: String, CodingKey {
        case files
    }
}

public struct MimoVcsFileDiff: Codable, Sendable, Equatable {
    public let path: String
    public let status: String
    public let additions: Int
    public let deletions: Int

    public init(path: String, status: String, additions: Int, deletions: Int) {
        self.path = path
        self.status = status
        self.additions = additions
        self.deletions = deletions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let path = try container.decodeIfPresent(String.self, forKey: .path) {
            self.path = path
        } else {
            self.path = try container.decode(String.self, forKey: .file)
        }
        self.status = try container.decodeIfPresent(String.self, forKey: .status) ?? "modified"
        self.additions = try container.decodeIfPresent(Int.self, forKey: .additions) ?? 0
        self.deletions = try container.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        try container.encode(status, forKey: .status)
        try container.encode(additions, forKey: .additions)
        try container.encode(deletions, forKey: .deletions)
    }

    private enum CodingKeys: String, CodingKey {
        case path, file, status, additions, deletions
    }
}

// MARK: - Session

public struct MimoSessionCreateResponse: Decodable {
    public let id: String
    public let slug: String
    public let projectID: String
    public let directory: String
    public let title: String
    public init(id: String, slug: String, projectID: String, directory: String, title: String) {
        self.id = id
        self.slug = slug
        self.projectID = projectID
        self.directory = directory
        self.title = title
    }
}

// MARK: - Message

public struct MimoMessageResponse: Decodable {
    public let info: MimoMessageInfo?
    public let parts: [MimoMessagePart]?
    
    public var textContent: String {
        parts?.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }.joined(separator: "\n") ?? ""
    }
    public init(info: MimoMessageInfo?, parts: [MimoMessagePart]?) {
        self.info = info
        self.parts = parts
    }
}

public struct MimoMessageInfo: Decodable {
    public let id: String?
    public let role: String?
    public let agent: String?
    public let modelID: String?
    public let providerID: String?
    public let variant: String?
    public let model: MimoMessageModelRef?
    public init(id: String?, role: String?, agent: String?, modelID: String?, providerID: String?, variant: String?, model: MimoMessageModelRef?) {
        self.id = id
        self.role = role
        self.agent = agent
        self.modelID = modelID
        self.providerID = providerID
        self.variant = variant
        self.model = model
    }
}

public struct MimoMessageModelRef: Decodable {
    public let modelID: String?
    public let providerID: String?
    public let variant: String?
    public init(modelID: String?, providerID: String?, variant: String?) {
        self.modelID = modelID
        self.providerID = providerID
        self.variant = variant
    }
}

public enum MimoMessagePart: Decodable, Equatable {
    case text(String)
    case reasoning(String)
    case stepStart
    case stepFinish
    case toolInvocation(toolName: String, input: String?, result: String?, callID: String?)
    case image(mediaType: String, data: String)
    case other
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        
        switch type {
        case "text":
            let text = try container.decode(String.self, forKey: .text)
            self = .text(text)
        case "reasoning":
            let text = try container.decode(String.self, forKey: .text)
            self = .reasoning(text)
        case "step-start":
            self = .stepStart
        case "step-finish":
            self = .stepFinish
        case "tool-invocation", "tool-call":
            let toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
                ?? container.decodeIfPresent(String.self, forKey: .name)
                ?? container.decodeIfPresent(String.self, forKey: .tool)
                ?? "tool"
            let input = try container.decodeIfPresent(String.self, forKey: .input)
                ?? container.decodeIfPresent(String.self, forKey: .arguments)
            let result = try container.decodeIfPresent(String.self, forKey: .result)
            let callID = try container.decodeIfPresent(String.self, forKey: .callID)
                ?? container.decodeIfPresent(String.self, forKey: .id)
            self = .toolInvocation(toolName: toolName, input: input, result: result, callID: callID)
        case "tool":
            let toolName = try container.decodeIfPresent(String.self, forKey: .tool) ?? "tool"
            let callID = try container.decodeIfPresent(String.self, forKey: .callID)
                ?? container.decodeIfPresent(String.self, forKey: .id)
            if let stateValue = try? container.decode(JSONValue.self, forKey: .state),
               case .object(let stateObject) = stateValue {
                let stateMap = stateObject.mapValues { $0.foundationValue }
                let status = stateMap["status"] as? String
                let inputJSON = Self.inputJSON(from: stateMap["input"]) ?? "{}"
                let output = OpenCodeToolStatusLogic.extractOutput(from: stateMap)
                let pending = OpenCodeToolStatusLogic.isPending(status: status, output: output)
                self = .toolInvocation(
                    toolName: toolName,
                    input: inputJSON,
                    result: pending ? nil : output,
                    callID: callID
                )
            } else {
                let input = try container.decodeIfPresent(String.self, forKey: .input)
                self = .toolInvocation(toolName: toolName, input: input, result: nil, callID: callID)
            }
        case "image":
            let mediaType = try container.decodeIfPresent(String.self, forKey: .mediaType) ?? "image/png"
            let data = try container.decode(String.self, forKey: .data)
            self = .image(mediaType: mediaType, data: data)
        case "file":
            let mime = try container.decodeIfPresent(String.self, forKey: .mime)
                ?? container.decodeIfPresent(String.self, forKey: .mediaType)
                ?? "application/octet-stream"
            if let url = try container.decodeIfPresent(String.self, forKey: .url),
               MessagePartsBuilder.isImageMimeType(mime),
               let decoded = MessagePartsBuilder.base64FromDataURL(url) {
                self = .image(mediaType: decoded.mimeType, data: decoded.base64)
            } else if let data = try container.decodeIfPresent(String.self, forKey: .data),
                      MessagePartsBuilder.isImageMimeType(mime),
                      !data.isEmpty {
                self = .image(mediaType: mime, data: data)
            } else {
                self = .other
            }
        default:
            self = .other
        }
    }
    
    private enum CodingKeys: String, CodingKey {
        case type, text, toolName, name, tool, input, arguments, mediaType, mime, data, url, state, callID, id, result
    }

    private static func inputJSON(from value: Any?) -> String? {
        guard let value else { return nil }
        if let string = value as? String { return string }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return nil
    }

    private enum JSONValue: Decodable {
        case string(String)
        case number(Double)
        case bool(Bool)
        case object([String: JSONValue])
        case array([JSONValue])
        case null

        var foundationValue: Any {
            switch self {
            case .string(let value): return value
            case .number(let value): return value
            case .bool(let value): return value
            case .object(let value): return value.mapValues { $0.foundationValue }
            case .array(let value): return value.map(\.foundationValue)
            case .null: return NSNull()
            }
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Double.self) {
                self = .number(value)
            } else if let value = try? container.decode(String.self) {
                self = .string(value)
            } else if let value = try? container.decode([String: JSONValue].self) {
                self = .object(value)
            } else if let value = try? container.decode([JSONValue].self) {
                self = .array(value)
            } else {
                self = .null
            }
        }
    }
}

// MARK: - Sync Request (legacy)

public struct SyncStartRequest: Codable {
    public let prompt: String
    public var files: [String]? = nil
    public init(prompt: String, files: [String]? = nil) {
        self.prompt = prompt
        self.files = files
    }
}

// MARK: - Sync Response (legacy)

public struct SyncStartResponse: Decodable {
    public let session: MimoSessionResponse?
    public let success: Bool
    
    public init(success: Bool) {
        self.session = nil
        self.success = success
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        if let session = try container.decodeIfPresent(MimoSessionResponse.self, forKey: .session) {
            self.session = session
            self.success = true
        } else if let id = try container.decodeIfPresent(String.self, forKey: .id) {
            let title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
            let slug = try container.decodeIfPresent(String.self, forKey: .slug) ?? ""
            let projectID = try container.decodeIfPresent(String.self, forKey: .projectID) ?? ""
            let directory = try container.decodeIfPresent(String.self, forKey: .directory) ?? ""
            let version = try container.decodeIfPresent(String.self, forKey: .version) ?? "1.0"
            let time = try container.decodeIfPresent(MimoTimeRange.self, forKey: .time) ?? MimoTimeRange(created: 0, updated: 0)
            let summary = try container.decodeIfPresent(MimoSessionSummary.self, forKey: .summary)
            let project = try container.decodeIfPresent(MimoProjectRef.self, forKey: .project)
            let parentID = try container.decodeIfPresent(String.self, forKey: .parentID)
            
            self.session = MimoSessionResponse(
                id: id, slug: slug, projectID: projectID, directory: directory,
                title: title, version: version, summary: summary, time: time,
                project: project, parentID: parentID
            )
            self.success = true
        } else {
            self.session = nil
            self.success = true
        }
    }
    
    private enum CodingKeys: String, CodingKey {
        case session, id, title, slug, projectID, directory, version, time, summary, project, parentID
    }
}

// MARK: - Config Response

public struct MimoConfigResponse: Codable, Sendable {
    public let providers: [MimoProviderResponse]?
    public let model: String?
    public let theme: String?
    public let permission: MimoPermissionConfig?
    public init(providers: [MimoProviderResponse]?, model: String?, theme: String?, permission: MimoPermissionConfig?) {
        self.providers = providers
        self.model = model
        self.theme = theme
        self.permission = permission
    }
}

public struct MimoPermissionConfig: Codable, Sendable, Equatable {
    public let edit: String?
    public let bash: String?
    public let webfetch: String?
    public let external_directory: String?

    public var asDictionary: [String: String] {
        var dict: [String: String] = [:]
        if let edit { dict["edit"] = edit }
        if let bash { dict["bash"] = bash }
        if let webfetch { dict["webfetch"] = webfetch }
        if let external_directory { dict["external_directory"] = external_directory }
        return dict
    }
    public init(edit: String?, bash: String?, webfetch: String?, external_directory: String?) {
        self.edit = edit
        self.bash = bash
        self.webfetch = webfetch
        self.external_directory = external_directory
    }
}

// MARK: - Mapping Extensions

extension MimoSessionResponse {
    public func toChatSession() -> ChatSession {
        ChatSession(
            id: id,
            title: title,
            createdAt: Date(timeIntervalSince1970: TimeInterval(time.created)),
            updatedAt: Date(timeIntervalSince1970: TimeInterval(time.updated)),
            directory: directory,
            branch: nil,
            gitSummary: summary
        )
    }

    public func toProject() -> Project {
        let name = (directory as NSString).lastPathComponent
        return Project(id: id, name: name, path: directory)
    }
}
