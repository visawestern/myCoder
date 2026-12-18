import Foundation

// MARK: - Health Response

package struct MimoHealthResponse: Codable, Sendable {
    package let healthy: Bool
    package let version: String
    package init(healthy: Bool, version: String) {
        self.healthy = healthy
        self.version = version
    }
}

// MARK: - Project Response

package struct MimoProjectResponse: Codable, Sendable {
    package let id: String
    package let worktree: String
    package let time: MimoTimeRange
    package let sandboxes: [MimoSandbox]
    package init(id: String, worktree: String, time: MimoTimeRange, sandboxes: [MimoSandbox]) {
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

package struct MimoSandbox: Codable, Sendable {
    package let id: String?
    package let name: String?
    package init(id: String? = nil, name: String? = nil) {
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
    public init(id: String, slug: String, projectID: String, directory: String, title: String, version: String, summary: MimoSessionSummary? = nil, time: MimoTimeRange, project: MimoProjectRef? = nil, parentID: String? = nil) {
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

package struct MimoSessionStatusResponse: Codable, Sendable {
    package let id: String
    package let status: String
    package let title: String?
    package let time: MimoTimeRange?
    package init(id: String, status: String, title: String? = nil, time: MimoTimeRange? = nil) {
        self.id = id
        self.status = status
        self.title = title
        self.time = time
    }
}

// MARK: - Provider Response

package struct MimoProvidersWrapper: Codable, Sendable {
    package let providers: [MimoProviderResponse]
    package init(providers: [MimoProviderResponse]) {
        self.providers = providers
    }
}

package struct MimoProviderResponse: Codable, Sendable {
    package let id: String
    package let name: String
    package let models: [String: MimoProviderModel]
    package init(id: String, name: String, models: [String: MimoProviderModel]) {
        self.id = id
        self.name = name
        self.models = models
    }
}

package struct MimoProviderModel: Codable, Sendable {
    package let id: String
    package let name: String?
    package let status: String?
    package let providerID: String?
    package let capabilities: MimoModelCapabilities?
    package let variants: [String: MimoModelVariant]?
    package let limit: MimoModelLimit?
    package let cost: MimoModelCost?

    package init(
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

package struct MimoModelLimit: Codable, Sendable {
    package let context: Int?
    package let output: Int?

    package init(context: Int? = nil, output: Int? = nil) {
        self.context = context
        self.output = output
    }
}

package struct MimoModelCost: Codable, Sendable {
    package let input: Double?
    package let output: Double?

    package init(input: Double? = nil, output: Double? = nil) {
        self.input = input
        self.output = output
    }
}

package struct MimoModelCapabilities: Codable, Sendable, Equatable {
    package let reasoning: Bool?
    package let toolcall: Bool?
    package let plan: Bool?
    package let vision: Bool?
    package let imagegen: Bool?

    package init(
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

package struct MimoModelVariant: Codable, Sendable {
    package let reasoningEffort: String?

    package init(reasoningEffort: String? = nil) {
        self.reasoningEffort = reasoningEffort
    }
}

// MARK: - File Response

package struct MimoFileContentResponse: Codable, Sendable {
    package let path: String
    package let content: String
    package let size: Int64?
    package init(path: String, content: String, size: Int64? = nil) {
        self.path = path
        self.content = content
        self.size = size
    }
}

package struct MimoFileStatusResponse: Codable, Sendable {
    package let path: String
    package let status: String
    package let additions: Int?
    package let deletions: Int?
    package init(path: String, status: String, additions: Int? = nil, deletions: Int? = nil) {
        self.path = path
        self.status = status
        self.additions = additions
        self.deletions = deletions
    }
}

// MARK: - VCS Response

package struct MimoVcsDiffResponse: Codable, Sendable {
    package let files: [MimoVcsFileDiff]

    package init(files: [MimoVcsFileDiff]) {
        self.files = files
    }

    package init(from decoder: Decoder) throws {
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

package struct MimoVcsFileDiff: Codable, Sendable, Equatable {
    package let path: String
    package let status: String
    package let additions: Int
    package let deletions: Int

    package init(path: String, status: String, additions: Int, deletions: Int) {
        self.path = path
        self.status = status
        self.additions = additions
        self.deletions = deletions
    }

    package init(from decoder: Decoder) throws {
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

    /// - Input: `encoder` — целевой энкодер.
    /// - Output: нет.
    /// - What: кодирует path/status/additions/deletions и остальные поля.
    /// - Dependencies: `CodingKeys`.
    package func encode(to encoder: Encoder) throws {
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

package struct MimoSessionCreateResponse: Decodable {
    package let id: String
    package let slug: String
    package let projectID: String
    package let directory: String
    package let title: String
    package init(id: String, slug: String, projectID: String, directory: String, title: String) {
        self.id = id
        self.slug = slug
        self.projectID = projectID
        self.directory = directory
        self.title = title
    }
}

// MARK: - Message

public struct MimoMessageResponse: Decodable, Sendable {
    public let info: MimoMessageInfo?
    public let parts: [MimoMessagePart]?
    
    public var textContent: String {
        parts?.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }.joined(separator: "\n") ?? ""
    }
    public init(info: MimoMessageInfo? = nil, parts: [MimoMessagePart]? = nil) {
        self.info = info
        self.parts = parts
    }
}

public struct MimoMessageInfo: Decodable, Sendable {
    public let id: String?
    public let role: String?
    public let agent: String?
    public let modelID: String?
    public let providerID: String?
    public let variant: String?
    public let model: MimoMessageModelRef?
    public init(id: String? = nil, role: String? = nil, agent: String? = nil, modelID: String? = nil, providerID: String? = nil, variant: String? = nil, model: MimoMessageModelRef? = nil) {
        self.id = id
        self.role = role
        self.agent = agent
        self.modelID = modelID
        self.providerID = providerID
        self.variant = variant
        self.model = model
    }
}

public struct MimoMessageModelRef: Decodable, Sendable {
    public let modelID: String?
    public let providerID: String?
    public let variant: String?
    public init(modelID: String? = nil, providerID: String? = nil, variant: String? = nil) {
        self.modelID = modelID
        self.providerID = providerID
        self.variant = variant
    }
}

public enum MimoMessagePart: Decodable, Equatable, Sendable {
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

    /// - Input: `value` — произвольный аргумент.
    /// - Output: JSON-строка или исходная строка; nil для nil.
    /// - What: сериализует объект, если он валиден, иначе отдаёт строку как есть.
    /// - Dependencies: `JSONSerialization`.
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

        public var foundationValue: Any {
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
