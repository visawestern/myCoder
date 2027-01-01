import Foundation

import MyCoderCore
import MyCoderStorage
/// When a message sent while a turn is running becomes an expected task
/// instead of a plain queue entry. Only the orchestrator mode triages: in
/// every other mode the existing message queue keeps its behaviour.
package enum ExpectedTaskIntakeLogic {

    /// - Input: whether a turn is running and the effective context mode.
    /// - Output: true when the orchestrator should receive the directive.
    /// - What: busy + orchestrator is the only intake path
    /// - Dependencies: ContextMode
    package static func shouldCreateExpectedTask(isLoading: Bool, mode: ContextMode) -> Bool {
        isLoading && mode == .orchestrator
    }

    /// - Input: original idle composer origin and equivalent current mode/input facts.
    /// - Output: true only for the exact genuine direct imperative requesting independent plan revision.
    /// - What: ordinary chat, why/advice, API/queue/generated and nonplain/attached input do not use the special lane.
    /// - Dependencies: literal explicit intent and typed context/agent modes.
    package static func shouldAdmitIdleOriginalStrategy(source: OriginalStrategyReplanSource, loading: Bool,
        plain: Bool, queuedEdit: Bool, hasAttachments: Bool, mode: ContextMode, agentMode: AgentMode, text: String) -> Bool {
        !loading && isOriginalStrategyRequest(source: source, plain: plain, queuedEdit: queuedEdit,
            hasAttachments: hasAttachments, mode: mode, agentMode: agentMode, text: text)
    }

    /// - Input: immutable direct composer origin/mode and exact original request.
    /// - Output: true only for the explicit review-and-revise request, busy or idle.
    /// - What: both original composer lanes require checked insertion before consuming the draft.
    /// - Dependencies: literal intent, source and mode qualification.
    package static func isOriginalStrategyRequest(source: OriginalStrategyReplanSource, plain: Bool,
        queuedEdit: Bool, hasAttachments: Bool, mode: ContextMode, agentMode: AgentMode, text: String) -> Bool {
        guard case .directComposerHuman = source, plain, !queuedEdit, !hasAttachments,
              mode == .orchestrator, agentMode == .build
        else { return false }
        return StrategyExplicitReplanIntent.matches(text)
    }

    /// - Input: exact stored task owner, selected session, feed and workspace.
    /// - Output: whether selected and persisted ownership agree byte-for-byte.
    /// - What: never borrow a visible project's root or provider for a hidden directive.
    /// - Dependencies: OrdinaryStoredHistoryOwner, ChatSession, Workspace.
    package static func visibleOwnerMatches(taskSessionID: String, selected: ChatSession?,
        feedSessionID: String?, workspace: Workspace?, owner: OrdinaryStoredHistoryOwner) -> Bool {
        guard !taskSessionID.isEmpty, let selected,
              taskSessionID.utf8.elementsEqual(owner.sessionID.utf8),
              selected.id.utf8.elementsEqual(taskSessionID.utf8),
              feedSessionID?.utf8.elementsEqual(taskSessionID.utf8) == true,
              selected.directory.utf8.elementsEqual(owner.storedDirectory.utf8) else { return false }
        let standalone = ChatSession.standaloneProjectKey.utf8
        if owner.storedProjectID.utf8.elementsEqual(standalone) {
            guard owner.storedDirectory.isEmpty || owner.storedDirectory.utf8.elementsEqual(standalone)
            else { return false }
            guard let workspace else { return true }
            return workspace.id.utf8.elementsEqual(standalone) && workspace.path.utf8.elementsEqual(standalone)
        }
        guard let workspace, owner.storedDirectory.hasPrefix("/"), owner.storedDirectory != "/" else { return false }
        return workspace.id.utf8.elementsEqual(owner.storedProjectID.utf8)
            && workspace.path.utf8.elementsEqual(owner.storedDirectory.utf8)
    }

    /// - Input: actual persisted route, selected row and effective visible primary.
    /// - Output: true only for the identical provider and model in all three.
    /// - What: reject the previous chat's asynchronous model restore, including Unicode aliases.
    /// - Dependencies: ExpectedTaskOwnerRoute and ChatSession.
    package static func savedRouteMatches(_ route: ExpectedTaskOwnerRoute, selected: ChatSession,
        providerID: String, modelID: String) -> Bool {
        selected.providerID?.utf8.elementsEqual(route.providerID.utf8) == true
            && selected.modelID?.utf8.elementsEqual(route.modelID.utf8) == true
            && providerID.utf8.elementsEqual(route.providerID.utf8)
            && modelID.utf8.elementsEqual(route.modelID.utf8)
    }

    package static let waitingForVisibleOwner = "Waiting for the original chat and project to be selected."

    /// - Input: an unadmitted task.
    /// - Output: true if held, false for started/terminal tasks.
    /// - What: retain it for selection, never trigger hidden after-main-turn dispatch.
    /// - Dependencies: ExpectedTaskStatusLogic.
    @discardableResult
    package static func deferUntilVisibleOwner(_ task: inout ExpectedTask) -> Bool {
        switch task.status {
        case .pending, .interrupted:
            guard ExpectedTaskStatusLogic.transition(&task, to: .assessing) else { return false }
        case .assessing, .deferred: break
        default: return false
        }
        if task.status == .assessing {
            guard ExpectedTaskStatusLogic.transition(&task, to: .deferred) else { return false }
        }
        task.disposition = .deferToCheckpoint
        task.deferTrigger = nil
        task.reason = waitingForVisibleOwner
        task.targetFiles = []
        task.conflictFiles = []
        return true
    }

    /// - Input: one persisted expected task.
    /// - Output: whether returning to its original owner should retry it.
    /// - What: distinguish the ownership hold from an ordinary checkpoint.
    /// - Dependencies: waitingForVisibleOwner.
    package static func waitsForVisibleOwner(_ task: ExpectedTask) -> Bool {
        task.status == .deferred && task.deferTrigger == nil && task.reason == waitingForVisibleOwner
    }
}

/// Effective limits for the orchestrator intake, clamped from stored
/// settings. Defaults apply when nothing is configured.
package struct ExpectedTaskLimits: Equatable {
    package let maxParallel: Int
    package let maxPerChat: Int
    package let verifyRequired: Bool

    package init(maxParallel: Int, maxPerChat: Int, verifyRequired: Bool) {
        self.maxParallel = maxParallel
        self.maxPerChat = maxPerChat
        self.verifyRequired = verifyRequired
    }

    package static let `default` = ExpectedTaskLimits(maxParallel: 3, maxPerChat: 8, verifyRequired: true)

    /// - Input: raw optional settings.
    /// - Output: clamped limits (1…5 parallel, 1…50 per chat, verify on by default).
    /// - What: clamps stored values into supported ranges
    /// - Dependencies: ExpectedTaskLimits
    package static func resolved(maxParallel: Int?,
                         maxPerChat: Int?,
                         verifyRequired: Bool?) -> ExpectedTaskLimits {
        ExpectedTaskLimits(
            maxParallel: min(max(maxParallel ?? 3, 1), 5),
            maxPerChat: min(max(maxPerChat ?? 8, 1), 50),
            verifyRequired: verifyRequired ?? true
        )
    }
}
