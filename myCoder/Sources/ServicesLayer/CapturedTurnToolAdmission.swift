import Foundation
import MyCoderCore

/// Inactive G-A3 name/route boundary for one captured TurnToolContract.
/// Matching is only eligibility for the existing mode, ownership, live
/// access, approval, cancellation and destructive/external-source gates.
/// No provider response, planner recommendation or guide text is authority.
package struct CapturedTurnToolAdmission: Sendable {
    /// A future live registry must mint an incarnation at actual connection
    /// creation and a revision when its descriptor catalog changes/retire.
    /// These opaque local IDs are not provider tokens or connection credentials.
    package struct ConnectionStamp: Equatable, Sendable {
        package let incarnation: UUID
        package let catalogRevision: UUID

        package init(incarnation: UUID, catalogRevision: UUID) {
            self.incarnation = incarnation
            self.catalogRevision = catalogRevision
        }
    }

    /// The same actual registry-owned descriptor and connection at capture or
    /// lookup. The pure comparison never looks up or executes a remote tool.
    package struct MCPBinding: Equatable, Sendable {
        package let descriptor: MCPToolDescriptor
        package let connection: ConnectionStamp

        package init(descriptor: MCPToolDescriptor, connection: ConnectionStamp) {
            self.descriptor = descriptor
            self.connection = connection
        }

        fileprivate var nameBytes: Data { Data(descriptor.qualifiedName.utf8) }

        /// - Input: a candidate actual descriptor returned by the live registry.
        /// - Output: exact byte identity, including original names and schema.
        /// - What: reject a rebind or Unicode-normalization alias before executing a different target.
        /// - Dependencies: MCPToolDescriptor, UTF8View.
        fileprivate func matchesDescriptor(_ candidate: MCPToolDescriptor) -> Bool {
            descriptor.serverID.utf8.elementsEqual(candidate.serverID.utf8)
                && descriptor.name.utf8.elementsEqual(candidate.name.utf8)
                && descriptor.qualifiedName.utf8.elementsEqual(candidate.qualifiedName.utf8)
                && descriptor.description.utf8.elementsEqual(candidate.description.utf8)
                && descriptor.inputSchemaJSON.utf8.elementsEqual(candidate.inputSchemaJSON.utf8)
        }

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.connection == rhs.connection && lhs.matchesDescriptor(rhs.descriptor)
        }
    }

    /// No fabricated connection stamp if the current runtime only exposes a
    /// descriptor. A descriptor-only answer is not proof of a live binding.
    package enum LiveMCP: Sendable {
        case absent
        case descriptorOnly(MCPToolDescriptor)
        case bound(MCPBinding)
    }

    package enum Refusal: Equatable, Sendable {
        case unknownName
        case notAdvertised
        case argumentRepresentationMismatch
        case ambiguousRoute
        case unverifiedMCPConnection
        case staleMCPBinding

        /// Static host feedback; do not include arbitrary model names, raw
        /// command arguments, service URLs, or connection credentials.
        package var modelText: String {
            switch self {
            case .unknownName, .notAdvertised:
                return "Not executed: this tool is not in the captured tool contract for the current turn."
            case .argumentRepresentationMismatch, .ambiguousRoute:
                return "Not executed: the tool identity or argument representation has no unambiguous host route."
            case .unverifiedMCPConnection, .staleMCPBinding:
                return "Not executed: the captured MCP tool connection or descriptor is no longer verified."
            }
        }
    }

    /// Deliberately not an approval verdict. A match cannot execute a call.
    package enum Decision: Equatable, Sendable {
        case matchedBuiltIn(WebEmulatedTool)
        case matchedMCP(MCPBinding)
        case refused(Refusal)
    }

    // Explicit legacy host-owned question spellings covered by the existing
    // transport/parser tests. Do not promote general ask_user substrings to a tool.
    private static let reservedHostQuestionAliases: Set<Data> = [
        Data("mcp__user__ask_user".utf8), Data("mcp__ask_user".utf8)
    ]

    private let builtIns: Set<WebEmulatedTool>
    private let advertisedMCPNames: Set<Data>
    private let verifiedBindings: [Data: MCPBinding]

    /// - Input: actual discovered descriptor list and live bindings from that very publication.
    /// - Output: only descriptors with unique, byte-exact, usable captured routes.
    /// - What: do not advertise ambiguous or unbound MCP names in an activated instruction.
    ///   Keep the immutable registry witness; this filter cannot mint a new connection.
    /// - Dependencies: MCPBinding, the existing built-in and question routing policies.
    static func verifiedMCPDescriptors(_ descriptors: [MCPToolDescriptor],
                                       bindings: [MCPBinding]) -> [MCPToolDescriptor] {
        let candidates = Dictionary(grouping: descriptors, by: { Data($0.qualifiedName.utf8) })
        let offered = Dictionary(grouping: bindings, by: \.nameBytes)
        return descriptors.filter { descriptor in
            let name = descriptor.qualifiedName
            let key = Data(name.utf8)
            guard name.hasPrefix("mcp__"), !name.utf8.contains(0),
                  !PlanQuestionLogic.isQuestionTool(name),
                  WebToolProtocolEmulator.canonicalToolName(name) == nil,
                  candidates[key]?.count == 1, let matches = offered[key],
                  matches.count == 1, let binding = matches.first else { return false }
            return binding.matchesDescriptor(descriptor)
        }
    }

    /// - Input: the actual host contract and exact connection witnesses from the same registry snapshot.
    /// - Output: immutable deny-only boundary for this turn.
    /// - What: honor only actual advertised names; ambiguous/missing MCP witnesses remain ineligible.
    /// - Dependencies: TurnToolContract, MCPBinding.
    package init(contract: TurnToolContract, capturedMCPBindings: [MCPBinding] = []) {
        builtIns = Set(contract.tools)
        advertisedMCPNames = Set(contract.mcp.map { Data($0.qualifiedName.utf8) })
        let offered = Dictionary(grouping: capturedMCPBindings, by: \.nameBytes)
        var bindings: [Data: MCPBinding] = [:]
        for descriptor in contract.mcp {
            let key = Data(descriptor.qualifiedName.utf8)
            guard let candidates = offered[key], candidates.count == 1,
                  let binding = candidates.first, binding.matchesDescriptor(descriptor) else { continue }
            bindings[key] = binding
        }
        verifiedBindings = bindings
    }

    /// - Input: the exact advertised builtin-only reader-role set.
    /// - Output: an immutable name boundary with no MCP binding or approval authority.
    /// - What: a role cannot advertise an arbitrary write, shell, question or MCP capability.
    /// - Dependencies: the existing strictly read-only role allowlist.
    init(routedReaderTools: Set<String>) {
        let allowed = RoleToolAccess.capturedReaderTools(routedReaderTools)
        builtIns = Set(WebEmulatedTool.allCases.filter { allowed.contains($0.rawValue) })
        advertisedMCPNames = []
        verifiedBindings = [:]
    }

    /// - Input: actual proposed call and live lookup for the same canonical dispatch target.
    /// - Output: a name/route match or refusal, never permission to execute.
    /// - What: normalize recognized built-in aliases using the existing dispatcher;
    ///   require byte-exact MCP identity and a currently verified connection.
    ///   Preserve argument bytes and types; do not repair or substitute a call.
    /// - Dependencies: canonicalToolName, PlanQuestionLogic, live registry witness.
    package func decision(for call: WebToolCall, liveMCP: LiveMCP) -> Decision {
        guard !call.name.isEmpty, !call.name.utf8.contains(0) else { return .refused(.unknownName) }
        if let canonical = WebToolProtocolEmulator.canonicalToolName(call.name),
           let tool = WebEmulatedTool(rawValue: canonical) {
            return builtInDecision(tool: tool, call: call, liveMCP: liveMCP)
        }
        let raw = Data(call.name.utf8)
        if Self.reservedHostQuestionAliases.contains(raw) {
            // An exact reserved alias is only the already-advertised ask_user,
            // never permission to invoke a same-named external MCP tool.
            guard !advertisedMCPNames.contains(raw), case .absent = liveMCP else {
                return .refused(.ambiguousRoute)
            }
            return builtInDecision(tool: .askUser, call: call, liveMCP: liveMCP)
        }
        guard call.name.hasPrefix("mcp__") else { return .refused(.unknownName) }
        return mcpDecision(name: call.name, liveMCP: liveMCP)
    }

    /// - Input: recognized canonical local tool, the unmodified call and actual live MCP lookup.
    /// - Output: local name eligibility or a bounded refusal.
    /// - What: a host-local action cannot unexpectedly resolve through the MCP dispatcher or question alias router.
    /// - Dependencies: existing built-in normalization, PlanQuestionLogic.
    private func builtInDecision(tool: WebEmulatedTool, call: WebToolCall, liveMCP: LiveMCP) -> Decision {
        guard builtIns.contains(tool) else { return .refused(.notAdvertised) }
        guard call.nativeMCPArguments == nil else { return .refused(.argumentRepresentationMismatch) }
        guard case .absent = liveMCP else { return .refused(.ambiguousRoute) }
        if tool != .askUser, PlanQuestionLogic.isQuestionTool(call.name) {
            return .refused(.ambiguousRoute)
        }
        return .matchedBuiltIn(tool)
    }

    /// - Input: exact qualified name and the registry-owned live lookup result.
    /// - Output: exact captured MCP binding or refusal.
    /// - What: the live runtime's forgiving name lookup is not the captured name
    ///   boundary; a host question substring is not a valid external dispatcher.
    ///   Later integration must atomically dispatch against the returned binding,
    ///   never resolve the name again after this check.
    /// - Dependencies: MCPBinding, PlanQuestionLogic.
    private func mcpDecision(name: String, liveMCP: LiveMCP) -> Decision {
        let key = Data(name.utf8)
        guard advertisedMCPNames.contains(key) else { return .refused(.notAdvertised) }
        guard !PlanQuestionLogic.isQuestionTool(name) else { return .refused(.ambiguousRoute) }
        guard let captured = verifiedBindings[key], case .bound(let live) = liveMCP else {
            return .refused(.unverifiedMCPConnection)
        }
        guard captured == live, live.nameBytes == key else { return .refused(.staleMCPBinding) }
        return .matchedMCP(captured)
    }
}
