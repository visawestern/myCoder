import Foundation
import MyCoderCore
import MyCoderStorage

/// One host-owned standalone first-write attempt, with an explicit project selection
/// and an actual exclusive-write receipt. No presentation or global preferences.
@MainActor
package final class ProjectlessFirstWriteHandoff {
    package let bridge: DatabaseBridge
    package let owner: ProjectlessStoredBindingOwner
    package private(set) var path: String?
    package private(set) var firstWrittenFile: URL?
    package private(set) var committedTransition: ProjectlessStoredBindingTransition?
    private var committed = false
    private var retired = false

    /// - Input: exact originating chat and directory, before asking for a folder.
    /// - Output: bound physical owner or no selection authority.
    /// - What: capture the original row and connection, never a later UI chat.
    /// - Dependencies: DatabaseManager.captureProjectlessBindingOwner.
    package init(bridge: DatabaseBridge, sessionID: String, directory: String) throws {
        self.bridge = bridge
        owner = try bridge.db.captureProjectlessBindingOwner(sessionID: sessionID, directory: directory)
    }

    /// - Input: one explicitly selected existing directory.
    /// - Output: exact canonical root or nil after original owner retirement.
    /// - What: retain one selection only; never select another root inside this attempt.
    /// - Dependencies: original stored owner and normalized project path.
    package func select(_ url: URL) -> String? {
        guard current(), url.isFileURL else { return nil }
        let root = ChatSession.normalizedPath(url.path)
        var directory: ObjCBool = false
        guard root.hasPrefix("/"), root != "/", FileManager.default.fileExists(atPath: root, isDirectory: &directory),
              directory.boolValue else { return nil }
        if let path { return path.utf8.elementsEqual(root.utf8) ? path : nil }
        path = root
        return root
    }

    /// - Input: physical executor's selected root.
    /// - Output: true only for the original still-current owner and exact root.
    /// - What: preserve sticky retirement even if an old selection is returned later.
    /// - Dependencies: storage incarnation and one selected path.
    package func permits(_ root: String) -> Bool {
        current() && path?.utf8.elementsEqual(root.utf8) == true
    }

    /// - Input: actual exclusive file-write receipt from the real executor.
    /// - Output: no value; only the first physical root child is retained.
    /// - What: selection alone is not proof of a successful write.
    /// - Dependencies: exact current selected path.
    package func recordFirstWrite(_ url: URL) {
        guard firstWrittenFile == nil, let path, permits(path),
              url.deletingLastPathComponent().path.utf8.elementsEqual(path.utf8) else { return }
        firstWrittenFile = url
    }

    /// - Input: exact original bridge/session + committed turn's selected root and project name.
    /// - Output: actual persisted project binding or nil.
    /// - What: no premature or duplicate binding; the DB again verifies the same owner in its transaction.
    /// - Dependencies: actual first write, exact captured owner and checked SQLite transaction.
    package func commit(bridge expectedBridge: DatabaseBridge, sessionID: String, root: String,
                        projectName: String) throws -> DatabaseManager.SessionProjectBinding? {
        guard bridge === expectedBridge, owner.scope.owner.sessionID.utf8.elementsEqual(sessionID.utf8),
              firstWrittenFile != nil, permits(root) else { return nil }
        do {
            let result = try bridge.db.bindOwnedProjectlessSessionWithTransition(owner,
                projectPath: root, projectName: projectName)
            if let result {
                committed = true
                committedTransition = result.transition
                return result.binding
            }
            retired = true
            return nil
        } catch {
            retired = true
            throw error
        }
    }

    /// - Input: one captured original owner.
    /// - Output: sticky current storage identity, independent of UI visibility.
    /// - What: refuse stale callbacks, DB reset, cancelled tasks and committed attempts.
    /// - Dependencies: exact same manager and composer storage witness.
    private func current() -> Bool {
        guard !retired, !committed else { return false }
        guard !Task.isCancelled else {
            retired = true
            return false
        }
        do {
            if try bridge.db.isProjectlessBindingOwnerCurrent(owner) { return true }
        } catch {
            retired = true
            return false
        }
        retired = true
        return false
    }
}

/// Storage owner of one already-admitted legacy Serve turn. Only its own
/// successfully committed, physical first-write transition can replace the witness.
@MainActor
package final class LegacyServeStoredDispatchOwner {
    package let bridge: DatabaseBridge
    package private(set) var scope: OrdinaryStoredHistoryScope
    private var witness: ComposerLaunchStorageWitness
    private var adopted = false
    private var pendingHandoff: ObjectIdentifier?

    /// - Input: exact prepared saved scope and its original bridge.
    /// - Output: original v18 physical owner, with no visible-selection fallback.
    /// - What: capture before model/tool suspensions, even when no first-write is later needed.
    /// - Dependencies: DatabaseManager.captureComposerLaunchStorage.
    package init(bridge: DatabaseBridge, scope: OrdinaryStoredHistoryScope) throws {
        self.bridge = bridge
        self.scope = scope
        witness = try bridge.db.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil,
            expectedGeneration: scope.storage.generation)
    }

    /// - Input: the original or exactly promoted stored owner.
    /// - Output: current physical incarnation and storage stamp, not a fresh path lookup.
    /// - What: no same-ID recreation, rebound route or generation change after admission.
    /// - Dependencies: ComposerLaunchStorageWitness and exact ordinary header check.
    package func current() -> Bool {
        do {
            return try bridge.db.isComposerLaunchStorageCurrent(witness)
                && !bridge.hasUnsettledOrdinaryWireAttempt(owner: scope.owner, expectedStorage: scope.storage)
        } catch { return false }
    }

    /// - Input: this turn's exact retained physical owner, after its own successful promotion.
    /// - Output: the selected committed root only while that transitioned owner remains current.
    /// - What: never adopt a visible selection or another project binding.
    /// - Dependencies: transaction-owned transition and current physical witness.
    package func promotedProjectRoot() -> String? {
        guard adopted, current(), scope.owner.storedProjectID.utf8.elementsEqual(scope.owner.storedDirectory.utf8)
        else { return nil }
        return scope.owner.storedDirectory
    }

    /// - Input: original selected handoff and exact root, before a physical first write.
    /// - Output: true only for one pending selection matching the old turn witness.
    /// - What: a second handoff, even for the same saved ID and directory, cannot acquire this turn.
    /// - Dependencies: immutable original scope, v18 witness and explicit selected root.
    package func bindPendingHandoff(_ handoff: ProjectlessFirstWriteHandoff, root: String) -> Bool {
        guard !adopted, current(), handoff.bridge === bridge,
              handoff.owner.matchesOriginal(scope, witness: witness), handoff.permits(root) else { return false }
        let identity = ObjectIdentifier(handoff)
        if let pendingHandoff { return pendingHandoff == identity }
        pendingHandoff = identity
        return true
    }

    /// - Input: pending selection or absence and the root the actual executor is about to use.
    /// - Output: true only for the same registered physical handoff.
    /// - What: no other pending picker or stale stored owner can authorize the write.
    /// - Dependencies: captured pending handle and exact projectless current check.
    package func permitsPendingHandoff(_ handoff: ProjectlessFirstWriteHandoff?, root: String) -> Bool {
        guard let handoff, pendingHandoff == ObjectIdentifier(handoff) else { return false }
        return !adopted && current() && handoff.permits(root)
    }

    /// - Input: exact completed first-write handoff belonging to this active legacy turn.
    /// - Output: true only after its immutable SQL transition is accepted once.
    /// - What: the same session may promote to its explicit selected project; no arbitrary scope recapture.
    /// - Dependencies: actual exclusive file path, transaction-owned before/after witness, same bridge.
    package func adoptCommittedHandoff(_ handoff: ProjectlessFirstWriteHandoff) -> Bool {
        guard !adopted, pendingHandoff == ObjectIdentifier(handoff), handoff.bridge === bridge, handoff.firstWrittenFile != nil,
              let transition = handoff.committedTransition,
              transition.matchesOriginal(scope, witness: witness),
              transition.scope.owner.sessionID.utf8.elementsEqual(scope.owner.sessionID.utf8),
              transition.scope.owner.storedDirectory.utf8.elementsEqual(handoff.path?.utf8 ?? "".utf8),
              transition.scope.storage.generation == scope.storage.generation else { return false }
        do {
            guard try bridge.db.isComposerLaunchStorageCurrent(transition.witness),
                  try !bridge.hasUnsettledOrdinaryWireAttempt(owner: transition.scope.owner,
                    expectedStorage: transition.scope.storage) else { return false }
        } catch { return false }
        scope = transition.scope
        witness = transition.witness
        adopted = true
        return true
    }
}
