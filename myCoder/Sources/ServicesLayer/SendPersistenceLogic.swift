import Foundation

import MyCoderCore
import MyCoderStorage
package enum SendPersistenceLogic {
    package static func shouldBootstrapSession(
        selectedSessionID: String?,
        workspacePath: String?
    ) -> Bool {
        selectedSessionID == nil && hasProjectPath(workspacePath)
    }

    package static func shouldPersistInitialMessages(
        selectedSessionID: String?,
        workspacePath: String?
    ) -> Bool {
        selectedSessionID != nil || hasProjectPath(workspacePath)
    }

    package static func sessionIDForInitialAppend(
        existingStoreSessionID: String?,
        selectedSessionID: String?,
        bootstrappedSessionID: String?
    ) -> String? {
        existingStoreSessionID ?? selectedSessionID ?? bootstrappedSessionID
    }

    private static func hasProjectPath(_ path: String?) -> Bool {
        guard let path else { return false }
        return !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
