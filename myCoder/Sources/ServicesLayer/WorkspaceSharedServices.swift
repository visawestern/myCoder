import Foundation
import Observation
import MyCoderCore
import MyCoderStorage

/// One instance for the windows attached to one app database. A standalone
/// engine receives its own set. No approval, conversation or UI lives here.
@MainActor
package final class WorkspaceSharedServices {
    package let activity = WorkspaceChatActivity()
    // Passive local library initialization is shared by sibling windows only.
    package let skillLibraryProvisioner = VersionedManualSkillSeedProvisioner()
    let drafts: ChatDraftWriter
    let promptArchive: PromptArchiveService
    let lsp: LSPManager
    let mcp = LiveMCPRuntime()
    let codeGraph = CodeGraphAutoUpdater()

    /// - Input: an optional explicit database and language-server registry owner.
    /// - Output: one workspace service set.
    /// - What: keeps the existing default routes; an injected LSP owner never resolves an ambient home.
    /// - Dependencies: ChatDraftWriter, PromptArchiveService, LSPManager.
    package init(database: DatabaseManager? = nil, lsp: LSPManager? = nil) {
        drafts = ChatDraftWriter(database: database)
        promptArchive = PromptArchiveService(database: database)
        self.lsp = lsp ?? LSPManager()
    }
}

/// Work is executed by exactly one window per chat. Sibling windows can
/// observe that the chat is busy, but never receive the turn or its controls.
@MainActor
@Observable
package final class WorkspaceChatActivity {
    private final class Peer {
        weak var phases: TurnPhaseCenter?
        init(_ phases: TurnPhaseCenter) { self.phases = phases }
    }

    private var peers: [Peer] = []
    private var pending: [String: [UUID: Peer]] = [:]

    /// - Input: owner whose last window is closing.
    /// - Output: true while work is still preparing, including before the first phase.
    /// - What: a close during preparation must cancel that task as well.
    /// - Dependencies: weak reservation owners.
    package func hasReservations(for owner: TurnPhaseCenter) -> Bool {
        pending.values.contains { $0.values.contains { $0.phases === owner } }
    }

    /// - Input: the window's own phase center before a force-send.
    /// - Output: exact saved-chat keys with live reservations owned by that center.
    /// - What: identify preparation work even before its first generation phase begins.
    /// - Dependencies: pending reservation tokens and weak peer owners.
    package func reservedSessionIDs(for owner: TurnPhaseCenter) -> [String] {
        pending.compactMap { key, tokens in
            tokens.values.contains { $0.phases === owner } ? key : nil
        }
    }

    /// - Input: exact selected chat and this window's existing phase center.
    /// - Output: true only for a still-held reservation in that chat by this owner.
    /// - What: deny local draft changes during preparation without blocking unrelated chats.
    /// - Dependencies: existing weak pending reservation records.
    package func hasReservation(_ id: String?, for owner: TurnPhaseCenter) -> Bool {
        guard let id, !id.isEmpty else { return false }
        return pending[id]?.values.contains { $0.phases === owner } == true
    }

    /// - Input: original saved-chat reservation UUID and actual owning phase center.
    /// - Output: exact token still held; unrelated nested reservations are not a replacement.
    /// - What: bind immediate composer authorization before its detached launch.
    /// - Dependencies: existing weak reservation records and byte-exact chat ID.
    package func ownsReservation(_ id: String?, token: UUID, for owner: TurnPhaseCenter) -> Bool {
        guard let id, !id.isEmpty,
              let tokens = pending.first(where: { $0.key.utf8.elementsEqual(id.utf8) })?.value
        else { return false }
        return tokens[token]?.phases === owner
    }

    /// - Input: session ID and the local phase center.
    /// - Output: true only for a reservation held by a living sibling.
    /// - What: ignore stale entries when an owner has been released.
    /// - Dependencies: weak Peer references.
    private func reserved(_ id: String, outside owner: TurnPhaseCenter) -> Bool {
        pending[id]?.values.contains { peer in
            guard let phases = peer.phases else { return false }
            return phases !== owner
        } == true
    }

    /// - Input: the new window's own phase center.
    /// - Output: none.
    /// - What: keep observation of sibling turns separate from control and cancellation.
    /// - Dependencies: TurnPhaseCenter.
    func register(_ center: TurnPhaseCenter) {
        peers.removeAll { $0.phases == nil }
        if !pending.isEmpty {
            pending = pending.compactMapValues { tokens in
                let live = tokens.filter { $0.value.phases != nil }
                return live.isEmpty ? nil : live
            }
        }
        peers.append(Peer(center))
        center.workspaceActivity = self
    }

    /// - Input: selected chat and the caller's own center.
    /// - Output: true while another window prepares, runs, retries or awaits approval.
    /// - What: consult only the matching chat. New, unassigned chats never collide.
    /// - Dependencies: TurnPhaseCenter.phase.
    package func isBusy(_ id: String?, outside owner: TurnPhaseCenter) -> Bool {
        guard let id, !id.isEmpty else { return false }
        if reserved(id, outside: owner) { return true }
        return peers.contains { peer in
            guard let center = peer.phases, center !== owner else { return false }
            return center.phase(for: id)?.isActive == true
        }
    }

    /// - Input: the local phase center.
    /// - Output: chats being handled in sibling windows.
    /// - What: notify read-only siblings at turn boundaries, never on each streamed byte.
    /// - Dependencies: TurnPhaseCenter.activeSessionIDs.
    package func activeElsewhere(outside owner: TurnPhaseCenter) -> Set<String> {
        var result = Set(pending.keys.filter { key in
            reserved(key, outside: owner)
        })
        for peer in peers {
            if let center = peer.phases, center !== owner { result.formUnion(center.activeSessionIDs) }
        }
        return result
    }

    /// - Input: one database chat.
    /// - Output: active assistant rows, including those controlled by sibling windows.
    /// - What: reading history must never repair a live row as an interrupted answer.
    /// - Dependencies: TurnPhaseCenter.
    func protectedAssistantIDs(in id: String) -> Set<String> {
        Set(peers.compactMap { peer in
            guard let center = peer.phases, let turn = center.turn(for: id), center.isActive(turn) else { return nil }
            return turn.assistantID
        })
    }

    /// - Input: an existing chat and the window about to prepare its turn.
    /// - Output: a distinct reservation, or nil if another owner has the chat.
    /// - What: cover the async preparation gap before a phase exists. Nested
    ///   continuations in the same window release only their own reservations.
    /// - Dependencies: isBusy.
    package func reserve(_ id: String?, for owner: TurnPhaseCenter) -> UUID? {
        guard !isBusy(id, outside: owner) else { return nil }
        let token = UUID()
        if let id, !id.isEmpty { pending[id, default: [:]][token] = Peer(owner) }
        return token
    }

    /// - Input: the same captured id and reservation returned by reserve.
    /// - Output: none.
    /// - What: finish one exact submission, including cancellation and early failure.
    /// - Dependencies: none.
    package func release(_ id: String?, token: UUID) {
        guard let id, pending[id]?[token] != nil else { return }
        pending[id]?[token] = nil
        if pending[id]?.isEmpty == true { pending[id] = nil }
    }
}

extension AppEnvironment {
    /// - Input: a chat in the shared database.
    /// - Output: whether a sibling window owns a pending or running turn.
    /// - What: expose activity without exposing another window's tools.
    /// - Dependencies: WorkspaceChatActivity.
    package func isBusyInAnotherWindow(_ id: String?) -> Bool {
        workspaceActivity.isBusy(id, outside: turnPhases)
    }

    /// - Input: the chosen goal and current window's fallback chat.
    /// - Output: whether the launch was accepted.
    /// - What: check the actual bound chat before changing the goal. The goal
    ///   notification is delivered only to the environment that launched it.
    /// - Dependencies: GoalLauncher, WorkspaceChatActivity.
    @discardableResult
    package func launchWorkspaceGoal(goalID: UUID, homeDirectory: URL, language: AppLanguage,
                                     fallbackChatID: String?) -> Bool {
        GoalLauncher.launch(goalID: goalID, homeDirectory: homeDirectory, language: language,
                            fallbackChatID: fallbackChatID, owner: self,
                            mayLaunch: { !isBusyInAnotherWindow($0) })
    }
}
