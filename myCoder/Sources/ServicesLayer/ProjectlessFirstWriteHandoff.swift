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
            let result = try bridge.db.bindOwnedProjectlessSessionToProject(owner, projectPath: root, projectName: projectName)
            if result != nil { committed = true }
            else { retired = true }
            return result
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
