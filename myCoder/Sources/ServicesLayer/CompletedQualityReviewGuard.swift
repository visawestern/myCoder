import Foundation
import MyCoderCore
import MyCoderStorage

/// Non-authorizing guard for the legacy review of an actual finished send.
package enum CompletedQualityReviewGuard {
    /// Denial-only mode witness retained from the actual original saved send.
    package struct ContextModeReceipt: Sendable {
        package let effectiveMode: ContextMode
        private let scope: OrdinaryStoredHistoryScope
        private let savedRaw: String?
        private let capturedSelection: ContextMode

        /// - Input: the actual send mode, exact saved owner, and original inherited default.
        /// - Output: receipt only if authoritative owner mode agrees with the actual send.
        /// - What: freeze inherited legacy selection, never borrow another chat's visible mode.
        /// - Dependencies: DatabaseManager.readOrdinaryHistoryContextMode and ContextModeLogic.
        package static func capture(scope: OrdinaryStoredHistoryScope, database: DatabaseManager,
                                    actualMode: ContextMode, inheritedMode: ContextMode,
                                    hasInternalModel: Bool) -> Self? {
            do {
                let raw = try database.readOrdinaryHistoryContextMode(owner: scope.owner, expectedStorage: scope.storage)
                let selected: ContextMode
                if let raw {
                    guard let parsed = ContextMode(rawValue: raw) else { return nil }
                    selected = parsed
                } else {
                    selected = inheritedMode
                }
                guard ContextModeLogic.effectiveMode(selected: selected, hasInternalModel: hasInternalModel) == actualMode
                else { return nil }
                return .init(effectiveMode: actualMode, scope: scope, savedRaw: raw, capturedSelection: selected)
            } catch { return nil }
        }

        /// - Input: exact completed chat, its database and live internal-model availability.
        /// - Output: true only for unchanged saved scope, raw selection and effective mode.
        /// - What: switching visible chats neither changes nor revokes the original saved owner's mode.
        /// - Dependencies: readOrdinaryHistoryContextMode and captured selection.
        package func remainsCurrent(sessionID: String, database: DatabaseManager,
                                    hasInternalModel: Bool) -> Bool {
            guard scope.owner.sessionID.utf8.elementsEqual(sessionID.utf8) else { return false }
            do {
                let raw = try database.readOrdinaryHistoryContextMode(owner: scope.owner, expectedStorage: scope.storage)
                return raw.map { Data($0.utf8) } == savedRaw.map { Data($0.utf8) }
                    && ContextModeLogic.effectiveMode(selected: capturedSelection,
                                                      hasInternalModel: hasInternalModel) == effectiveMode
            } catch { return false }
        }

        /// - Input: current selected chat and actual visible feed identity.
        /// - Output: whether the selection-dependent legacy direct sender may continue this reviewed chat.
        /// - What: a background review cannot borrow another selected chat's new route.
        /// - Dependencies: byte-exact retained saved scope.
        package func canContinueFromSelectedChat(selectedSessionID: String?, visibleSessionID: String?) -> Bool {
            selectedSessionID?.utf8.elementsEqual(scope.owner.sessionID.utf8) == true
                && visibleSessionID?.utf8.elementsEqual(scope.owner.sessionID.utf8) == true
        }
    }

    /// - Input: a loaded assistant row.
    /// - Output: whether it contains a real finished (not stopped or error) answer.
    /// - What: exclude partial or failed work from the legacy quality evidence.
    /// - Dependencies: Message and GoalCyclePolicy.
    package static func isCompletedAnswer(_ message: Message) -> Bool {
        message.role == .assistant && message.isFinished && !message.isStreaming
            && !message.wasInterrupted && !message.content.isEmpty
            && !message.content.hasPrefix("Error:") && !GoalCyclePolicy.isStoppedTurn(answer: message.content)
    }

    /// - Input: actual completion callback, exact session, its phase center and owner-specific loaded rows.
    /// - Output: only the latest exact assistant row of this still-current successful attempt.
    /// - What: prevent retries, replacement or a failed later row from reviewing an older success.
    /// - Dependencies: nonce-bearing TurnPhaseCenter and exact UTF-8 IDs.
    @MainActor package static func latestAnswer(sessionID: String, completedTurn: TurnPhaseCenter.Turn,
                                   phases: TurnPhaseCenter, messages: [Message]) -> Message? {
        guard !Task.isCancelled, completedTurn.sessionID?.utf8.elementsEqual(sessionID.utf8) == true,
              phases.turn(for: sessionID) == completedTurn, phases.phase(for: sessionID) == .finished,
              let assistant = completedTurn.assistantID,
              let index = messages.lastIndex(where: { $0.role == .assistant }),
              !messages.dropFirst(index + 1).contains(where: { $0.role == .user }),
              messages[index].id.utf8.elementsEqual(assistant.utf8), isCompletedAnswer(messages[index])
        else { return nil }
        return messages[index]
    }
}
