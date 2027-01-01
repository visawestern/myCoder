import Foundation
import MyCoderCore
import MyCoderStorage

/// Immutable scope of one local invocation, independently of a visible UI root.
@MainActor
struct LegacyPromotedToolProjection: Sendable {
    let wasStandalone: Bool
    private let root: Data
    private let owner: LegacyServeStoredDispatchOwner?

    init(executor: ProjectWebToolExecutor, owner: LegacyServeStoredDispatchOwner?) {
        wasStandalone = executor.isProjectless && owner != nil
        root = Data(executor.projectRoot.utf8)
        self.owner = owner
    }

    /// - Input: whether this is the exact first projectless file writer.
    /// - Output: true for the original scope or its own legitimate promotion completion.
    /// - What: a sibling old-root invocation cannot inherit a new physical owner.
    /// - Dependencies: exact original root and transaction-owned promoted root.
    func current(allowOwnPromotion: Bool = false) -> Bool {
        guard let owner else { return true }
        guard owner.current() else { return false }
        if let promoted = owner.promotedProjectRoot() {
            return wasStandalone ? allowOwnPromotion : Data(promoted.utf8) == root
        }
        return wasStandalone && owner.scope.owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
    }

    var didPromote: Bool { wasStandalone && owner?.promotedProjectRoot() != nil }

    /// - Input: current runtime members and explicitly supplied original legacy owner.
    /// - Output: the same runtime values, or the exact promoted root with retired old-root state.
    /// - What: no old approval, delegation or repeat evidence can authorize tools in the new project.
    /// - Dependencies: one adopted transition and existing tool runtime state.
    static func refresh(owner: LegacyServeStoredDispatchOwner?, physicalOwnerCurrent: (@MainActor @Sendable () -> Bool)?,
        sessionID: String?, executor: inout ProjectWebToolExecutor, projectRoot: inout String,
        delegated: inout [String: OrchestratorToolRisk], state: DirectTurnEngineState, repeatOwnerID: UUID) -> Bool {
        guard let owner else { return true }
        guard physicalOwnerCurrent?() == true, let sessionID, let executorSession = executor.sessionId,
              executorSession.utf8.elementsEqual(sessionID.utf8),
              owner.scope.owner.sessionID.utf8.elementsEqual(sessionID.utf8) else { return false }
        guard let root = owner.promotedProjectRoot() else {
            return executor.isProjectless
                && owner.scope.owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
        }
        guard executor.isProjectless else { return executor.projectRoot.utf8.elementsEqual(root.utf8) }
        guard let promoted = Self.executor(executor, root: root, sessionID: sessionID, owner: owner) else { return false }
        executor = promoted
        projectRoot = root
        delegated.removeAll()
        state.approvedCalls.removeAll()
        state.destructiveApproved.removeAll()
        state.repeatCache = ToolCallRepeatCache()
        state.repeatCache.bind(ownerID: repeatOwnerID)
        return true
    }

    /// - Input: the old projectless executor and exact authorized committed owner.
    /// - Output: equivalent executor operating from its already committed selected project only.
    /// - What: preserve access level, captured browser/mcp and services; no new undo/search manager.
    /// - Dependencies: adopted physical scope, exact session and canonical root.
    static func executor(_ original: ProjectWebToolExecutor, root: String, sessionID: String?,
        owner: LegacyServeStoredDispatchOwner) -> ProjectWebToolExecutor? {
        guard original.isProjectless, let sessionID, let originalSession = original.sessionId,
              sessionID.utf8.elementsEqual(originalSession.utf8),
              sessionID.utf8.elementsEqual(owner.scope.owner.sessionID.utf8),
              owner.promotedProjectRoot()?.utf8.elementsEqual(root.utf8) == true,
              root.hasPrefix("/"), root != "/", !root.utf8.contains(0),
              ChatSession.normalizedPath(root).utf8.elementsEqual(root.utf8) else { return nil }
        var promoted = original
        promoted.projectRoot = root
        promoted.isProjectless = false
        promoted.projectSearchScope = nil
        promoted.projectlessWritePrompt = nil
        promoted.projectlessWriteSelectionCurrent = nil
        promoted.projectlessFirstWriteCompleted = nil
        promoted.creatingFirstProjectFile = false
        return promoted
    }
}
