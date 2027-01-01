import Foundation
import Synchronization
import MyCoderCore

/// One actual invocation's deny-only boundary. It never grants approval or
/// retries a tool; the existing host executor remains in charge.
final class CapturedToolExecutionFence: Sendable {
    enum Resolution: Sendable {
        case builtIn
        case legacyRoute
        case mcp(CapturedTurnToolAdmission.MCPBinding)
        case denied(String)
        case cancelled

        var refusalText: String? {
            switch self {
            case .denied(let reason): return reason
            case .cancelled: return ToolCallSkipReason.cancelled.text
            case .builtIn, .mcp, .legacyRoute: return nil
            }
        }
    }

    private let boundary: CapturedTurnToolAdmission?
    private let mode: AgentMode
    private let isCurrent: @MainActor @Sendable () -> Bool
    private let refusal = Mutex<Resolution?>(nil)

    /// - Input: immutable captured tool contract, mode and exact live attempt check.
    /// - Output: a per-call guard and first typed no-dispatch refusal.
    /// - What: cannot borrow another attempt, approval, or live MCP target.
    /// - Dependencies: CapturedTurnToolAdmission, PlanModeToolPolicy.
    init(boundary: CapturedTurnToolAdmission?, mode: AgentMode,
         isCurrent: @escaping @MainActor @Sendable () -> Bool) {
        self.boundary = boundary
        self.mode = mode
        self.isCurrent = isCurrent
    }

    /// Legacy manual calls have no advertised membership witness, but can
    /// still inherit their existing per-turn physical owner guard.
    var isOwnerOnly: Bool { boundary == nil }

    /// - Input: actual call and current runtime.
    /// - Output: membership and mode match, or denial; never execution approval.
    /// - What: avoid even lookup for excluded names; descriptor-only MCP is never binding proof.
    /// - Dependencies: exact gate and the current registry's raw bound lookup.
    static func resolve(_ call: WebToolCall, boundary: CapturedTurnToolAdmission,
                        mode: AgentMode, runtime: (any MCPToolCalling)?) -> Resolution {
        let baseline = boundary.decision(for: call, liveMCP: .absent)
        switch baseline {
        case .refused(.unverifiedMCPConnection), .matchedBuiltIn:
            break
        case .refused(let reason):
            return .denied(reason.modelText)
        case .matchedMCP:
            // The absent starting observation cannot produce a bound result.
            return .denied(CapturedTurnToolAdmission.Refusal.unverifiedMCPConnection.modelText)
        }
        let live: CapturedTurnToolAdmission.LiveMCP
        if let runtime = runtime as? LiveMCPRuntime,
           let binding = runtime.capturedMCPBinding(forExactName: call.name) {
            live = .bound(binding)
        } else if let descriptor = runtime?.mcpDescriptor(forQualifiedName:
            WebToolProtocolEmulator.canonicalized(call).name) {
            live = .descriptorOnly(descriptor)
        } else {
            live = .absent
        }
        let decision = boundary.decision(for: call, liveMCP: live)
        if case .refused(let reason) = decision { return .denied(reason.modelText) }
        if case .deny(let reason) = PlanModeToolPolicy.decision(for: call, mode: mode) {
            return .denied(reason)
        }
        switch decision {
        case .matchedBuiltIn: return .builtIn
        case .matchedMCP(let binding): return .mcp(binding)
        case .refused(let reason): return .denied(reason.modelText)
        }
    }

    /// - Input: exact actual invocation just before physical dispatch.
    /// - Output: owner/cancellation and immutable membership revalidation.
    /// - What: both explicitly approved and automatic calls must cross the same boundary.
    /// - Dependencies: current attempt check and the unchanged contract.
    func resolveForDispatch(_ call: WebToolCall, runtime: (any MCPToolCalling)?) async -> Resolution {
        guard !Task.isCancelled, await isCurrent(), !Task.isCancelled else { return .cancelled }
        guard let boundary else { return .legacyRoute }
        return Self.resolve(call, boundary: boundary, mode: mode, runtime: runtime)
    }

    /// - Input: the same already-admitted invocation, between its physical substeps.
    /// - Output: first recorded refusal, or nil while its captured owner remains current.
    /// - What: never grant new permission or resend; stop a multi-operation tool on owner loss.
    /// - Dependencies: the immutable attempt's isCurrent, cancellation and first refusal.
    func currentSubstepRefusal() async -> String? {
        if let failure { return failure.refusalText }
        guard !Task.isCancelled, await isCurrent(), !Task.isCancelled else { return refuse(.cancelled) }
        return failure?.refusalText
    }

    /// - Input: typed host refusal from the physical boundary.
    /// - Output: bounded feedback and a separate local receipt for the caller.
    /// - What: never treat no-dispatch denial as tool output, cache entry or external read.
    /// - Dependencies: Resolution.refusalText.
    func refuse(_ resolution: Resolution) -> String {
        let text = resolution.refusalText ?? CapturedTurnToolAdmission.Refusal.ambiguousRoute.modelText
        refusal.withLock { stored in
            if stored == nil { stored = resolution.refusalText == nil ? .denied(text) : resolution }
        }
        return text
    }

    var failure: Resolution? { refusal.withLock { $0 } }
}

/// Deny-only receipt scoped to one captured browser tool invocation. A cast,
/// background operation or sibling bridge does not share this task's owner.
struct CapturedBrowserRESTScope: Sendable {
    @TaskLocal static var current: CapturedBrowserRESTScope? = nil
    let bridgeID: ObjectIdentifier
    let fence: CapturedToolExecutionFence

    /// - Input: the exact client instance about to contact its REST endpoint.
    /// - Output: this invocation's receipt or nil for an unrelated bridge/caller.
    /// - What: never mutate or borrow authority from a shared browser client.
    /// - Dependencies: ObjectIdentifier, task-local inheritance.
    static func active(for bridgeID: ObjectIdentifier) -> Self? {
        guard let current, current.bridgeID == bridgeID else { return nil }
        return current
    }

    /// - Input: this already-admitted tool's original owner.
    /// - Output: cancellation on the first stale observation.
    /// - What: guard each physical HTTP boundary while keeping the typed fence receipt.
    /// - Dependencies: CapturedToolExecutionFence.
    func requireCurrent() async throws {
        if await fence.currentSubstepRefusal() != nil { throw CancellationError() }
    }
}
